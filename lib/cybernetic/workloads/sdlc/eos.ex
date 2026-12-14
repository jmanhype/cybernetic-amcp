defmodule Cybernetic.Workloads.SDLC.EOS do
  @moduledoc """
  The EOS adapter client: cybernetic-amcp's only doorway
  to an EOS board (Epic Operating System,
  https://github.com/novaspivack/eos, AGPL-3.0).

  EOS stays on the environment side of the line (Jay's
  fidelity ruling, post-build directive 2, ratified
  2026-12-05): EOS is installed into the *target* repo as
  that repo's own board (`eos/epic.py` inside the repo),
  and this module drives it strictly as an external CLI —
  no EOS source is copied, embedded, or modified here.
  The board is environment state the node reads and works
  against; it is never an authority channel. Admission is
  still ChildS3's, authorization still ChildS5's, and an
  EOS claim refusal is a mechanical fact the node records,
  not a gate it may route around (this module never
  acknowledges Owner Inbox directives and never passes
  EOS's `--ack-precedence` or `--force` escape hatches).

  Every command is built as an argv list — no shell is
  ever involved, so card ids, notes, and paths cannot
  become shell syntax. But argv discipline is not a
  sandbox: `eos/epic.py` is target-repo code, and
  running it with the fleet's own privileges and
  environment would execute customer code on the host,
  outside the `Cybernetic.Sandbox` fence the gate stack
  runs behind. The sandbox contract cannot carry this
  client either — a check receipt carries an output
  hash, not the JSON this module parses, and the fence's
  workspace is read-only while board mutations must
  persist in the repo. So there is **no default runner**
  (2026-12-13): execution happens only through an
  operator-injected runner (`:runner` opt or
  `config :cybernetic, Cybernetic.Workloads.SDLC.EOS,
  runner: fun`, a
  `fun.(executable, argv, cd) :: {output, exit_code}`),
  whose owner owns how — and where — `epic.py` runs.
  With no runner configured every board command refuses
  `{:error, :eos_host_execution_disabled}` and nothing
  executes; `bind_evidence/4` refuses before writing in
  that disabled case (a configured runner failing at
  render still leaves the written evidence/claims in
  place, reported as the error it is — pre-existing
  behavior, no silent rollback). The
  injected runner is also the test seam: the suite
  scripts EOS's answers instead of requiring a live
  install.

  Board mutations (`claim/6`, `release/7`,
  `bind_evidence/4`) finish with `epic.py render`, the
  step EOS's own workflow requires to keep the epic's
  generated state (STATE.md, LEDGER, DAG) fresh; a render
  failure is reported as an error, never silently
  dropped.
  """

  @card_id_pattern ~r/^[A-Za-z0-9][A-Za-z0-9_-]*$/
  @release_statuses ~w(todo done blocked deferred)

  @typedoc "An EOS card as `epic.py ready --json` reports it."
  @type card :: %{
          id: String.t(),
          title: String.t(),
          lane: String.t() | nil,
          stream: String.t() | nil,
          priority: integer() | nil
        }

  @typedoc "One stale entry from `epic.py stale --json`."
  @type stale_item :: %{
          uid: String.t() | nil,
          kind: String.t() | nil,
          epic_id: String.t() | nil,
          title: String.t() | nil,
          reasons: [String.t()]
        }

  @typedoc "The hash-bound evidence binding written by `bind_evidence/4`."
  @type binding :: %{
          required(:card_id) => String.t(),
          required(:claim_id) => String.t(),
          required(:title) => String.t(),
          required(:summary) => String.t(),
          required(:reuse) => String.t(),
          required(:remaining) => String.t(),
          required(:verdict) => String.t(),
          required(:resolution) => String.t(),
          required(:heading) => String.t(),
          required(:section_body) => String.t()
        }

  # ----------------------------------------------------------------
  # Availability and reads
  # ----------------------------------------------------------------

  @doc """
  Does `repo_path` carry an EOS board? The one honest
  test: the repo's own `eos/epic.py` exists. Every
  consumer degrades on `false` — no board, no board
  behavior, no fabricated state.
  """
  @spec available?(Path.t()) :: boolean()
  def available?(repo_path) when is_binary(repo_path) do
    File.regular?(epic_py(repo_path))
  end

  def available?(_other), do: false

  @doc """
  The board's ready queue for `epic` (a repo-relative
  epic folder such as `specs/EPIC_001_SDL`): todo cards
  whose dependencies are all done, as `epic.py ready
  --json` reports them.
  """
  @spec ready(Path.t(), String.t(), keyword()) :: {:ok, [card()]} | {:error, term()}
  def ready(repo_path, epic, opts \\ []) do
    with :ok <- check_epic(epic),
         {:ok, output} <- run(repo_path, ["ready", "--epic", epic, "--json"], opts),
         {:ok, decoded} <- decode_json(output) do
      cards =
        Enum.map(decoded["cards"] || [], fn card ->
          %{
            id: card["id"],
            title: card["title"],
            lane: card["lane"],
            stream: card["stream"],
            priority: card["priority"]
          }
        end)

      {:ok, cards}
    end
  end

  @doc """
  The repo-wide stale scan: missing/moved evidence paths
  and drifted claim bindings, as `epic.py stale --json`
  reports them. This is a read — it never refreshes a
  hash or repairs a binding; a stale verdict stands
  until a human re-verifies.
  """
  @spec stale(Path.t(), keyword()) ::
          {:ok, %{count: non_neg_integer(), items: [stale_item()]}} | {:error, term()}
  def stale(repo_path, opts \\ []) do
    with {:ok, output} <- run(repo_path, ["stale", "--repo", ".", "--json"], opts),
         {:ok, decoded} <- decode_json(output) do
      items =
        Enum.map(decoded["items"] || [], fn item ->
          %{
            uid: item["uid"],
            kind: item["kind"],
            epic_id: item["epic_id"],
            title: item["title"],
            reasons: item["reasons"] || []
          }
        end)

      {:ok, %{count: decoded["count"] || length(items), items: items}}
    end
  end

  @doc """
  The epic's Owner Inbox (`<epic>/_eos/OWNER_INBOX.md`)
  read directly as environment state: whether the inbox
  exists, how many directives are still pending, and the
  entries' ids/kinds/statuses. Reading is all this
  module does with the inbox — acknowledging a directive
  is the owner's act, performed with EOS's own CLI or
  dashboard, never by the node.
  """
  @spec inbox(Path.t(), String.t()) ::
          {:ok,
           %{
             present: boolean(),
             pending: non_neg_integer(),
             entries: [%{id: String.t(), kind: String.t(), status: String.t()}]
           }}
  def inbox(repo_path, epic) do
    with :ok <- check_epic(epic) do
      path = Path.join([repo_path, epic, "_eos", "OWNER_INBOX.md"])

      case File.read(path) do
        {:ok, text} ->
          entries = parse_inbox(text)
          pending = Enum.count(entries, &(&1.status == "pending"))
          {:ok, %{present: true, pending: pending, entries: entries}}

        {:error, :enoent} ->
          {:ok, %{present: false, pending: 0, entries: []}}

        {:error, reason} ->
          {:error, {:inbox_unreadable, reason}}
      end
    end
  end

  # ----------------------------------------------------------------
  # Board mutations
  # ----------------------------------------------------------------

  @doc """
  Atomically claim `card_id` for `agent`, with
  `owns_paths` (repo-relative files/dirs/globs) unioned
  onto the card's declared paths, exactly as EOS's claim
  semantics define. A refusal — card already claimed,
  overlapping active claim, an unacknowledged Owner
  Inbox directive gating new claims — is
  `{:error, {:claim_refused, output}}`: a mechanical
  fact for the caller to record, never retried with an
  override from here.
  """
  @spec claim(Path.t(), String.t(), String.t(), String.t(), [String.t()], keyword()) ::
          :ok | {:error, term()}
  def claim(repo_path, epic, card_id, agent, owns_paths, opts \\ []) do
    with :ok <- check_epic(epic),
         :ok <- check_card_id(card_id),
         :ok <- check_agent(agent) do
      argv =
        ["claim", card_id, "--epic", epic, "--agent", agent] ++
          owns_paths_argv(owns_paths)

      case run(repo_path, argv, opts) do
        {:ok, _output} -> render(repo_path, epic, opts)
        {:error, {:epic_exit, _code, output}} -> {:error, {:claim_refused, output}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Release a claimed card: set its status (one of
  `todo`, `done`, `blocked`, `deferred` — EOS's own
  vocabulary) and clear the active agent, with a short
  history note. The ownership guard stays on: the
  releasing agent must be the claim holder.
  """
  @spec release(Path.t(), String.t(), String.t(), String.t(), String.t(), String.t(), keyword()) ::
          :ok | {:error, term()}
  def release(repo_path, epic, card_id, agent, status, note, opts \\ []) do
    with :ok <- check_epic(epic),
         :ok <- check_card_id(card_id),
         :ok <- check_agent(agent),
         :ok <- check_status(status) do
      argv =
        ["release", card_id, "--epic", epic, "--agent", agent, "--status", status] ++
          note_argv(note)

      case run(repo_path, argv, opts) do
        {:ok, _output} -> render(repo_path, epic, opts)
        {:error, {:epic_exit, _code, output}} -> {:error, {:release_failed, output}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Atomically reserve the next card id in `epic` for a
  card of `stage` (EOS stages: `S1`…`S7`, `BUG`, …) on
  behalf of `agent`. Returns the reserved id.
  Reservations live in EOS's local board state
  (`.eos-board/`, gitignored); they coordinate live
  sessions and are not repo content.
  """
  @spec reserve(Path.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def reserve(repo_path, epic, stage, agent, opts \\ []) do
    with :ok <- check_epic(epic),
         :ok <- check_agent(agent) do
      argv = ["board", "reserve", "card", "--epic", epic, "--stage", stage, "--agent", agent]

      case run(repo_path, argv, opts) do
        {:ok, output} ->
          case output |> String.split("\n", trim: true) |> List.last() do
            id when is_binary(id) and id != "" -> {:ok, id}
            _ -> {:error, {:unexpected_reserve_output, String.slice(output, 0, 200)}}
          end

        {:error, {:epic_exit, _code, output}} ->
          {:error, {:reserve_failed, output}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Bind a verification record into the epic, hash-bound
  the way EOS binds evidence:

  1. the evidence section (the binding's `:heading`
     over its `:section_body`) is written into
     `<epic>/evidence/<card_id>-evidence.md` — created,
     or the same-heading section replaced on a re-bind;
  2. a claim in `<epic>/_eos/audit/claims.yaml` records
     the section's SHA-256 (computed by
     `section_sha256/2`, byte-identical to EOS's own
     audit overlay), owned by the card;
  3. the card's `evidence:` front matter gains the
     evidence path;
  4. the epic is rendered.

  From then on, any edit to the bound section — or a
  re-verification that rewrites it — drifts the claim
  binding, and `epic.py stale --strict` flags it until
  a human re-verifies and re-binds. Nothing here ever
  refreshes a hash quietly: a re-bind is a new,
  dated claim state, written in the open.
  """
  @spec bind_evidence(Path.t(), String.t(), binding(), keyword()) ::
          {:ok, %{claim_id: String.t(), evidence_path: String.t(), sha256: String.t()}}
          | {:error, term()}
  def bind_evidence(repo_path, epic, binding, opts \\ []) do
    with :ok <- check_epic(epic),
         :ok <- check_card_id(binding.card_id),
         :ok <- check_claim(binding),
         # Render is part of the bind; refuse before any
         # file write when no runner may execute it, so a
         # disabled board is never left half-bound.
         {:ok, _runner} <- fetch_runner(opts) do
      evidence_rel = "evidence/#{binding.card_id}-evidence.md"
      evidence_abs = Path.join([repo_path, epic, evidence_rel])

      with :ok <- File.mkdir_p(Path.dirname(evidence_abs)),
           {:ok, text} <- upsert_section(evidence_abs, binding),
           {:ok, sha256} <- section_sha256(text, binding.heading),
           :ok <- write_claims(repo_path, epic, binding, evidence_rel, sha256),
           :ok <- add_card_evidence(repo_path, epic, binding.card_id, evidence_rel),
           :ok <- render(repo_path, epic, opts) do
        {:ok, %{claim_id: binding.claim_id, evidence_path: evidence_rel, sha256: sha256}}
      end
    end
  end

  @doc """
  Complete a claimed card's board lifecycle after the
  node's own gates have judged the work: bind the
  evidence (when a binding is given), release the card
  at `release_status`, then take the stale scan the
  completion must answer to. The scan result rides the
  return value so the caller can surface it into the
  gate/evidence record — a stale verdict is never
  bypassed here. A bind failure still releases the
  card (at `blocked`, so no claim is stranded) and is
  reported as the error it is.
  """
  @spec complete_card(Path.t(), String.t(), map(), map(), keyword()) ::
          {:ok, %{stale: %{count: non_neg_integer(), items: [stale_item()]}}}
          | {:error, term()}
  def complete_card(repo_path, epic, claim, completion, opts \\ []) do
    %{card_id: card_id, agent: agent} = claim
    %{release_status: status, note: note} = completion

    bind_result =
      case completion[:binding] do
        nil -> {:ok, nil}
        binding -> bind_evidence(repo_path, epic, binding, opts)
      end

    case bind_result do
      {:ok, _bound} ->
        with :ok <- release(repo_path, epic, card_id, agent, status, note, opts),
             {:ok, stale} <- stale(repo_path, opts) do
          {:ok, %{stale: stale}}
        end

      {:error, reason} ->
        _ = release(repo_path, epic, card_id, agent, "blocked", "evidence bind failed", opts)
        {:error, {:bind_failed, reason}}
    end
  end

  # ----------------------------------------------------------------
  # Hash-bound sections (EOS audit-overlay semantics)
  # ----------------------------------------------------------------

  @doc """
  The SHA-256 of one markdown section, byte-identical
  to EOS's audit overlay (`framework/audit_state.py`):
  the section runs from its ATX heading line (outside
  fenced code blocks) to just before the next heading
  of the same or higher level, or to end of text. The
  heading must occur exactly once. Line endings are
  LF; EOS preserves CRLF in the bound bytes, so a CRLF
  document is out of this function's contract (the
  boards this node writes are LF).
  """
  @spec section_sha256(String.t(), String.t()) ::
          {:ok, String.t()} | {:error, :heading_not_found | :ambiguous_heading}
  def section_sha256(text, heading) when is_binary(text) and is_binary(heading) do
    headings = scan_headings(text)

    case Enum.filter(headings, &(&1.title == heading)) do
      [%{start: start, level: level, index: index}] ->
        stop =
          headings
          |> Enum.drop(index + 1)
          |> Enum.find(&(&1.level <= level))
          |> case do
            nil -> byte_size(text)
            next -> next.start
          end

        section = binary_part(text, start, stop - start)
        {:ok, :crypto.hash(:sha256, section) |> Base.encode16(case: :lower)}

      [] ->
        {:error, :heading_not_found}

      _multiple ->
        {:error, :ambiguous_heading}
    end
  end

  # Scan ATX headings with byte offsets, skipping
  # fenced code blocks (``` / ~~~), mirroring EOS's
  # extract_section scan.
  defp scan_headings(text) do
    {headings, _fence, _offset} =
      text
      |> String.split("\n")
      |> Enum.reduce({[], nil, 0}, fn line, state ->
        scan_line(line, state)
      end)

    headings
  end

  defp scan_line(line, {headings, fence, offset}) do
    next_offset = offset + byte_size(line) + 1

    case fence_marker(line) do
      {:fence, char, len} ->
        {headings, next_fence(fence, char, len, line), next_offset}

      nil ->
        {maybe_heading(headings, fence, line, offset), fence, next_offset}
    end
  end

  # A fence line opens a fence when none is open; it
  # closes the open fence only when it is the same
  # marker char, at least as long, with nothing after
  # the marker (EOS's close rule).
  defp next_fence(nil, char, len, _line), do: {char, len}

  defp next_fence({open_char, open_len} = fence, char, len, line) do
    if char == open_char and len >= open_len and
         line |> String.trim_leading() |> fence_rest() |> String.trim() == "" do
      nil
    else
      fence
    end
  end

  defp maybe_heading(headings, nil, line, offset) do
    case parse_heading(line) do
      {level, title} ->
        headings ++ [%{start: offset, level: level, title: title, index: length(headings)}]

      nil ->
        headings
    end
  end

  defp maybe_heading(headings, _fence, _line, _offset), do: headings

  defp fence_marker(line) do
    case Regex.run(~r/^ {0,3}(`{3,}|~{3,})/, line) do
      [_, marker] -> {:fence, String.first(marker), String.length(marker)}
      _ -> nil
    end
  end

  defp fence_rest(line) do
    line |> String.trim_leading() |> String.replace(~r/^(`{3,}|~{3,})/, "")
  end

  defp parse_heading(line) do
    case Regex.run(~r/^ {0,3}(\#{1,6})[ \t]+(.+?)[ \t]*$/, line) do
      [_, marks, title] ->
        title = Regex.replace(~r/[ \t]+#+[ \t]*$/, title, "")
        {String.length(marks), title}

      _ ->
        nil
    end
  end

  # ----------------------------------------------------------------
  # Patched-tree file hashes
  # ----------------------------------------------------------------

  @doc """
  SHA-256 of each of `files` in the tree produced by
  applying `patch` to a fresh copy of `repo_path` —
  the post-patch state an evidence record binds. The
  copy is throwaway; the source tree is never written.
  """
  @spec patched_file_hashes(Path.t(), String.t(), [String.t()]) ::
          {:ok, %{String.t() => String.t()}} | {:error, term()}
  # Credo waiver: Patched-file hashing sequences temp-dir setup, patch application and per-file hashing with
  # cleanup; branches are distinct failure exits.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def patched_file_hashes(repo_path, patch, files) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    workdir = Path.join(System.tmp_dir!(), "eos_patched_#{suffix}")

    with {:ok, _} <- File.cp_r(repo_path, workdir),
         # Strip the target's .git before `git apply`: its
         # config/attributes can name filter drivers git
         # would execute on the host. The patch applies to
         # a plain tree; no repository is needed.
         {:ok, _} <- File.rm_rf(Path.join(workdir, ".git")),
         # Verify the strip took: a surviving .git would
         # hand git the target's filter config (Opus
         # M-B, 2026-12-13).
         {:error, :enoent} <- File.lstat(Path.join(workdir, ".git")),
         :ok <- apply_patch(workdir, patch) do
      try do
        hashes =
          Map.new(files, fn file ->
            # Only plain repo-relative paths are hashed; an
            # absolute or `..` entry must not turn the hash
            # read into a host-file oracle.
            path =
              if is_binary(file) and file != "" and Path.type(file) == :relative and
                   ".." not in Path.split(file) do
                Path.join(workdir, file)
              end

            # Component-wise lstat walk: a symlink planted
            # by the patch — as the file itself or as any
            # intermediate directory — must not redirect
            # the read outside the copy. (A single lstat of
            # the full path follows intermediate symlinks.)
            regular? = path && regular_under?(workdir, file)

            case regular? && File.read(path) do
              {:ok, content} ->
                {file, :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)}

              {:error, _} ->
                {file, nil}

              _refused_path ->
                {file, nil}
            end
          end)

        {:ok, Map.reject(hashes, fn {_file, hash} -> is_nil(hash) end)}
      after
        File.rm_rf(workdir)
      end
    else
      {:error, reason, _file} -> {:error, {:copy_failed, reason}}
      {:ok, _stat} -> {:error, :git_dir_strip_failed}
      {:error, reason} -> {:error, reason}
    end
  end

  # Every component of `file` under `workdir` is lstat'd:
  # intermediates must be real directories, the last a
  # real regular file. Any symlink refuses.
  defp regular_under?(workdir, file) do
    parts = Path.split(file)

    {intermediates, [last]} = Enum.split(parts, -1)

    intermediates_ok? =
      intermediates
      |> Enum.scan(workdir, &Path.join(&2, &1))
      |> Enum.all?(fn dir ->
        match?({:ok, %File.Stat{type: :directory}}, File.lstat(dir))
      end)

    intermediates_ok? and
      match?(
        {:ok, %File.Stat{type: :regular}},
        File.lstat(Path.join([workdir] ++ parts))
      ) and last not in [".", ".."]
  end

  defp apply_patch(workdir, patch) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    patch_file = Path.join(System.tmp_dir!(), "eos_candidate_#{suffix}.patch")
    File.write!(patch_file, patch)

    try do
      # The copy's .git was stripped by the caller, so no
      # target config/attributes (filter drivers) are
      # read; HostGit also neutralizes host git config
      # and inherited GIT_* redirection.
      case Cybernetic.Workloads.SDLC.HostGit.run(["apply", patch_file], workdir) do
        {_, 0} -> :ok
        {output, _} -> {:error, {:patch_does_not_apply, String.slice(output, 0, 200)}}
      end
    after
      File.rm(patch_file)
    end
  end

  # ----------------------------------------------------------------
  # Evidence file / claims / card writes (inside the epic)
  # ----------------------------------------------------------------

  # Create the evidence file, or replace the section
  # carrying the binding's heading. Returns the final
  # text so the caller hashes exactly what landed.
  defp upsert_section(evidence_abs, binding) do
    section = "## #{binding.heading}\n\n#{String.trim_trailing(binding.section_body)}\n"

    text =
      case File.read(evidence_abs) do
        {:ok, existing} -> replace_section(existing, binding.heading, section)
        {:error, :enoent} -> "# #{binding.card_id} evidence\n\n" <> section
        {:error, reason} -> {:error, {:evidence_unreadable, reason}}
      end

    case text do
      {:error, _} = error ->
        error

      text when is_binary(text) ->
        case File.write(evidence_abs, text) do
          :ok -> {:ok, text}
          {:error, reason} -> {:error, {:evidence_write_failed, reason}}
        end
    end
  end

  defp replace_section(text, heading, section) do
    headings = scan_headings(text)

    case Enum.filter(headings, &(&1.title == heading)) do
      [%{start: start, level: level, index: index}] ->
        stop =
          headings
          |> Enum.drop(index + 1)
          |> Enum.find(&(&1.level <= level))
          |> case do
            nil -> byte_size(text)
            next -> next.start
          end

        binary_part(text, 0, start) <> section <> binary_part(text, stop, byte_size(text) - stop)

      [] ->
        String.trim_trailing(text) <> "\n\n" <> section

      _multiple ->
        {:error, :ambiguous_heading}
    end
  end

  # claims.yaml: hand-emitted in the exact shape EOS's
  # audit overlay reads (proven against the real tool).
  # A claim id already present is updated in place —
  # the dated re-bind of a re-verification.
  defp write_claims(repo_path, epic, binding, evidence_rel, sha256) do
    audit_dir = Path.join([repo_path, epic, "_eos", "audit"])
    claims_path = Path.join(audit_dir, "claims.yaml")
    today = Date.utc_today() |> Date.to_iso8601()

    block = claim_block(binding, evidence_rel, sha256)

    with :ok <- File.mkdir_p(audit_dir) do
      text =
        case File.read(claims_path) do
          {:ok, existing} -> update_claims(existing, binding.claim_id, block, today)
          {:error, :enoent} -> "schema_version: 1\nupdated: '#{today}'\nclaims:\n" <> block
          {:error, reason} -> {:error, {:claims_unreadable, reason}}
        end

      case text do
        {:error, _} = error ->
          error

        text when is_binary(text) ->
          case File.write(claims_path, text) do
            :ok -> :ok
            {:error, reason} -> {:error, {:claims_write_failed, reason}}
          end
      end
    end
  end

  defp update_claims(text, claim_id, block, today) do
    lines = String.split(text, "\n")

    lines =
      Enum.map(lines, fn line ->
        if String.starts_with?(line, "updated:") do
          "updated: '#{today}'"
        else
          line
        end
      end)

    start = Enum.find_index(lines, &(&1 == "- id: #{claim_id}"))

    lines =
      if start do
        stop =
          lines
          |> Enum.with_index()
          |> Enum.drop(start + 1)
          |> Enum.find(fn {line, _idx} -> String.starts_with?(line, "- id: ") end)
          |> case do
            nil -> length(lines)
            {_line, idx} -> idx
          end

        Enum.take(lines, start) ++ Enum.drop(lines, stop)
      else
        lines
      end

    text = lines |> Enum.join("\n") |> String.trim_trailing()
    text <> "\n" <> block
  end

  defp claim_block(binding, evidence_rel, sha256) do
    """
    - id: #{binding.claim_id}
      title: #{yaml_dq(binding.title)}
      aliases:
      - #{yaml_dq("amcp-" <> String.downcase(binding.card_id))}
      verdict: #{binding.verdict}
      resolution: #{binding.resolution}
      summary: #{yaml_dq(binding.summary)}
      reuse: #{yaml_dq(binding.reuse)}
      remaining: #{yaml_dq(binding.remaining)}
      owners:
      - #{binding.card_id}
      papers: []
      depends_on: []
      refs:
      - path: #{evidence_rel}
        heading: #{yaml_dq(binding.heading)}
        sha256: #{sha256}
    """
  end

  # YAML double-quoted scalar: escape backslashes,
  # quotes, and control characters.
  defp yaml_dq(value) do
    escaped =
      value
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")
      |> String.replace("\n", "\\n")

    "\"" <> escaped <> "\""
  end

  # The card's front-matter `evidence:` list gains the
  # evidence path (flow style, the shape EOS writes).
  defp add_card_evidence(repo_path, epic, card_id, evidence_rel) do
    card_path = Path.join([repo_path, epic, "_eos", "work", "#{card_id}.md"])

    with {:ok, text} <- read_card(card_path),
         {:ok, updated} <- update_card_evidence(text, evidence_rel) do
      write_card(card_path, updated)
    end
  end

  defp read_card(card_path) do
    case File.read(card_path) do
      {:ok, text} -> {:ok, text}
      {:error, reason} -> {:error, {:card_unreadable, reason}}
    end
  end

  defp write_card(card_path, updated) do
    case File.write(card_path, updated) do
      :ok -> :ok
      {:error, reason} -> {:error, {:card_write_failed, reason}}
    end
  end

  defp update_card_evidence(text, evidence_rel) do
    lines = String.split(text, "\n")

    case Enum.find_index(lines, &String.starts_with?(&1, "evidence:")) do
      nil ->
        {:error, :card_has_no_evidence_field}

      index ->
        line = Enum.at(lines, index)

        existing =
          ~r/"([^"]+)"/
          |> Regex.scan(line)
          |> Enum.map(fn [_, path] -> path end)

        if evidence_rel in existing do
          {:ok, text}
        else
          entries =
            (existing ++ [evidence_rel])
            |> Enum.map_join(", ", &"\"#{&1}\"")

          {:ok, List.replace_at(lines, index, "evidence: [#{entries}]") |> Enum.join("\n")}
        end
    end
  end

  # ----------------------------------------------------------------
  # Subprocess plumbing (argv only — never a shell)
  # ----------------------------------------------------------------

  defp render(repo_path, epic, opts) do
    case run(repo_path, ["render", "--epic", epic], opts) do
      {:ok, _output} -> :ok
      {:error, {:epic_exit, _code, output}} -> {:error, {:render_failed, output}}
      {:error, reason} -> {:error, reason}
    end
  end

  # Fail-closed (2026-12-13): `epic.py` is target-repo
  # code. There is deliberately no default runner — the
  # previous one handed it to `System.cmd/3` on the host
  # with the fleet's environment, outside the sandbox
  # fence. Only an operator-injected runner executes,
  # and its owner owns the execution boundary. Anything
  # else — unset, or configured to a non-function —
  # refuses before any process exists.
  defp run(repo_path, argv, opts) do
    with {:ok, runner} <- fetch_runner(opts) do
      python = Keyword.get(opts, :python, "python3")
      script = epic_py(repo_path)

      case runner.(python, [script | argv], repo_path) do
        {output, 0} -> {:ok, output}
        {output, code} -> {:error, {:epic_exit, code, String.trim(output)}}
      end
    end
  rescue
    e -> {:error, {:epic_raised, Exception.message(e)}}
  catch
    :exit, _ -> {:error, :epic_exit_signal}
  end

  defp fetch_runner(opts) do
    case Keyword.get(opts, :runner) || runner_from_env() do
      runner when is_function(runner, 3) -> {:ok, runner}
      _unset_or_invalid -> {:error, :eos_host_execution_disabled}
    end
  end

  defp runner_from_env do
    case Application.get_env(:cybernetic, __MODULE__, []) do
      opts when is_list(opts) -> Keyword.get(opts, :runner)
      _ -> nil
    end
  end

  defp epic_py(repo_path), do: Path.join([repo_path, "eos", "epic.py"])

  defp decode_json(output) do
    case Jason.decode(output) do
      {:ok, decoded} when is_map(decoded) -> {:ok, decoded}
      _ -> {:error, {:malformed_eos_output, String.slice(output, 0, 200)}}
    end
  end

  # ----------------------------------------------------------------
  # Input discipline
  # ----------------------------------------------------------------

  # The epic is a repo-relative folder. Anything else —
  # absolute paths, `..` escapes — is refused before it
  # can reach an argv or a file path.
  defp check_epic(epic) when is_binary(epic) do
    cond do
      epic == "" -> {:error, :invalid_epic}
      Path.type(epic) == :absolute -> {:error, :invalid_epic}
      ".." in Path.split(epic) -> {:error, :invalid_epic}
      true -> :ok
    end
  end

  defp check_epic(_other), do: {:error, :invalid_epic}

  defp check_card_id(card_id) when is_binary(card_id) do
    if Regex.match?(@card_id_pattern, card_id) do
      :ok
    else
      {:error, {:invalid_card_id, card_id}}
    end
  end

  defp check_card_id(other), do: {:error, {:invalid_card_id, other}}

  defp check_agent(agent) when is_binary(agent) and agent != "" do
    if String.contains?(agent, [" ", "\n", ";", "|", "&"]) do
      {:error, :invalid_agent}
    else
      :ok
    end
  end

  defp check_agent(_other), do: {:error, :invalid_agent}

  defp check_status(status) when status in @release_statuses, do: :ok
  defp check_status(other), do: {:error, {:invalid_release_status, other}}

  defp check_claim(binding) do
    cond do
      binding.verdict not in ~w(established refuted conditional open superseded) ->
        {:error, {:invalid_verdict, binding.verdict}}

      binding.resolution not in ~w(answered partial open) ->
        {:error, {:invalid_resolution, binding.resolution}}

      not Regex.match?(@card_id_pattern, binding.claim_id) ->
        {:error, {:invalid_claim_id, binding.claim_id}}

      true ->
        :ok
    end
  end

  defp owns_paths_argv([]), do: []
  defp owns_paths_argv(nil), do: []
  defp owns_paths_argv(paths) when is_list(paths), do: ["--owns-paths" | paths]

  defp note_argv(note) when is_binary(note) and note != "", do: ["--note", note]
  defp note_argv(_other), do: []

  # Owner Inbox entries: `## OI-<id> — <kind>` sections,
  # each carrying a `- **Status:** <status>` line.
  defp parse_inbox(text) do
    {entries, current} =
      text
      |> String.split("\n")
      |> Enum.reduce({[], nil}, fn line, state -> inbox_line(line, state) end)

    if current, do: entries ++ [current], else: entries
  end

  defp inbox_line(line, {entries, current}) do
    case Regex.run(~r/^##\s+(OI-\S+)\s+—\s+(\S+)\s*$/, line) do
      [_, id, kind] ->
        entries = if current, do: entries ++ [current], else: entries
        {entries, %{id: id, kind: kind, status: "unknown"}}

      _ ->
        {entries, inbox_status(line, current)}
    end
  end

  defp inbox_status(_line, nil), do: nil

  defp inbox_status(line, current) do
    case Regex.run(~r/^-\s+\*\*Status:\*\*\s+(\S+)\s*$/, line) do
      [_, status] -> %{current | status: status}
      _ -> current
    end
  end
end
