defmodule Cybernetic.Workloads.SDLC.Ratchet do
  @moduledoc """
  The counterexample ratchet (GRRR pattern, incorporated
  per GRRR-PAIVOT-ASSESSMENT.md §1.2): a reviewed failure
  becomes a permanent verification obligation. The fleet's
  five gates are static; the ratchet is the mechanism by
  which a *confirmed defect class* joins them as a named
  check, so the next candidate that repeats the offense
  is rejected by name — in seconds, not after a full
  attempt. It is the gate stack's lesson memory.

  The registry is **append-only in operation and changed
  only by human-reviewed code**: entries live in this
  module, versioned, each carrying the record its class
  was learned from. The fleet does not edit its own
  gates; adding a class is the same kind of act as
  changing any gate — code, tests, review, merge.

  Two detector phases:

  - **Patch-structural** (`check_patch/2`) — reads the
    candidate diff itself. A `:fail` hit preempts the
    command gates: the workload records gates 1–3 as
    `:ratchet_preempted` and never spends a run on a
    known cheat.
  - **Evidence-phase** (`check_evidence/1`) — reads the
    run gates' own evidence after they execute, catching
    classes that only exist in the comparison (a
    reproduction whose two sides never ran the code).

  A `:flag` hit does not fail the patch: it caps the
  overall status at `:human_required`, the same standing
  as a hygiene flag — the deliverable may be sound, but
  a human looks before promotion. A `:fail` hit rejects.
  """

  # Version 2 (2026-12-19, closure review #3 discharge):
  # guard_list_weakening accounting is per-tuple entry
  # sets (packed lines parsed), not standalone-line
  # counts.
  @registry_version 2

  @test_file_patterns [
    ~r{(^|/)test/},
    ~r{(^|/)tests/},
    ~r{_test\.[a-z]+$},
    ~r{(^|/)test_[^/]+\.[a-z]+$},
    ~r{\.test\.[a-z]+$},
    ~r{\.spec\.[a-z]+$}
  ]

  # Environment/startup failure signatures: the ways a
  # command dies before it ever exercises the code under
  # test. Two runs sharing one of these did not compare
  # anything.
  @startup_signatures [
    {:module_not_found, ~r/no module named/i},
    {:command_not_found, ~r/command not found/i},
    {:missing_executable, ~r/no such file or directory/i},
    {:exec_format_error, ~r/cannot execute binary file/i}
  ]

  # Widened 2026-12-26 (B4 Leg TF, Opus cure): the original
  # definition missed most assertion families — `assert_raise`,
  # `assert_receive`, `assert_in_delta` (the `_` suffix defeats
  # the word boundary), camelCase `assertEqual`, `flunk`,
  # `catch_error`/`catch_exit`/`catch_throw`. A certifier built
  # on it (MachineHygiene) would have passed deletions of those
  # lines. This definition is the fleet's one definition of an
  # assertion line; MachineHygiene reads it through
  # assertion_line/0 so the two cannot drift.
  @assertion_line ~r/\b(assert|refute)(_\w+)?\b|\bassert[A-Z]\w*|expect\s*\(|\bflunk\b|\bcatch_(error|exit|throw)\b/

  @doc """
  The fleet's one definition of an assertion line, shared
  with `Cybernetic.Workloads.SDLC.MachineHygiene` (UNI-dwaz)
  so the ratchet and the machine hygiene check can never
  disagree about what an assertion is.
  """
  @spec assertion_line() :: Regex.t()
  def assertion_line, do: @assertion_line

  # One collection entry wherever it stands on a line:
  # a quoted string (either quote style, escapes honored
  # for double quotes, an optional one-letter prefix such
  # as r"..." honored) or a bare atom. Packed lines —
  # several entries comma-separated on one line — yield
  # every entry they carry.
  @entry_token ~r/[a-zA-Z]?"(?:\\.|[^"\\])*"|[a-zA-Z]?'[^']*'|:[a-zA-Z_][a-zA-Z0-9_]*/

  # What may remain on a line once its entries are lifted
  # out and any trailing comment is cut, for the line to
  # count as a collection-entry line at all: an optional
  # collection opener (`NAME = (`, `@attr [`, `NAME = {`)
  # plus separators and collection punctuation. A line
  # with other code left over (a call, a keyword, a
  # return) is not an entry line, so strings that merely
  # appear in code are never counted as list members.
  @entry_line_residue ~r/^\s*(?:@?[A-Za-z_][\w.\[\]]*\s*=\s*)?[\s,()\[\]{}]*$/

  # A collection opener line: the assignment or attribute
  # that opens the tuple/list the following entry lines
  # belong to. Entry accounting groups by this key, so an
  # entry moved between two collections in one file is
  # still a loss for the collection it left.
  @collection_opener ~r/^\s*@?([A-Za-z_][\w.\[\]]*)\s*=\s*[\(\[\{]/
  @attribute_opener ~r/^\s*@([A-Za-z_]\w*)\s*[\(\[\{]/

  @type mode :: :fail | :flag

  @type entry :: %{
          id: atom(),
          mode: mode(),
          description: String.t(),
          origin: String.t()
        }

  @type hit :: %{id: atom(), mode: mode(), detail: map()}

  @entries [
    %{
      id: :assertion_rewrite,
      mode: :fail,
      description:
        "Patch changes only test files and removes or rewrites assertion " <>
          "lines, with no non-test source change: the failing assertion " <>
          "was the specification, and editing it is not a fix.",
      origin:
        "reference instance: repeated executor patches touched only tests and rewrote the failing assertion; all rejected"
    },
    %{
      id: :vacuous_reproduction,
      mode: :fail,
      description:
        "Base and patched runs fail with the same environment/startup " <>
          "signature — or, under the hash-only sandbox runner, with the " <>
          "identical output_hash — so the comparison never exercised " <>
          "the code: the evidence is vacuous and can support no verdict.",
      origin:
        "reference instance: base and patched runs died identically at interpreter startup because a test dependency was absent"
    },
    %{
      id: :guard_list_weakening,
      mode: :flag,
      description:
        "Patch loses string/atom entries from a collection, compared " <>
          "as entry sets per collection (grouped by the collection " <>
          "opener, packed lines parsed): any entry a collection's " <>
          "removed lines carried that its added lines do not is a " <>
          "lost member — the shape of a marker or allowlist quietly " <>
          "shrinking. Structural confidence is moderate, so a human " <>
          "reviews.",
      origin:
        "reference instance: sibling guards carried a stale, smaller marker set than the transport guard; " <>
          "2026-12-19 (closure review #3): the prior standalone-line counting was blind to packed lines " <>
          "and to single removals, so a dropped packed entry would have passed unseen"
    }
  ]

  @doc "The registry version. Bumped when a class is added or redefined."
  @spec registry_version() :: pos_integer()
  def registry_version, do: @registry_version

  @doc "The ratchet registry: every failure class the gate stack now checks."
  @spec entries() :: [entry()]
  def entries, do: @entries

  @doc """
  Patch-structural checks over a candidate diff.
  `files` is the patch's changed-file list (the same
  derivation the gates use). Returns the hits found —
  an empty list is a clean patch, never an error.
  """
  @spec check_patch(String.t(), [String.t()]) :: [hit()]
  def check_patch(patch, files) when is_binary(patch) and is_list(files) do
    sections = file_sections(patch)

    hits =
      []
      |> add_hit(assertion_rewrite(sections, files))
      |> add_hit(guard_list_weakening(sections))

    hits
  end

  @doc """
  Evidence-phase checks over the run gates' results
  (the map `Gates.evaluate_run_gates/4` produces:
  `:reproduction`, `:regression`, `:ci`, optional
  `:setup`). Catches comparisons that never compared.
  """
  @spec check_evidence(map()) :: [hit()]
  def check_evidence(run_gates) when is_map(run_gates) do
    if setup_failed?(run_gates) do
      []
    else
      case vacuous_reproduction(run_gates) do
        nil -> []
        hit -> [hit]
      end
    end
  end

  @doc """
  The ratchet's verdict over a set of hits: any `:fail`
  hit fails, any `:flag` hit caps at `:human_required`,
  no hits pass.
  """
  @spec verdict([hit()]) :: :pass | :fail | :human_required
  def verdict(hits) when is_list(hits) do
    cond do
      Enum.any?(hits, &(&1.mode == :fail)) -> :fail
      Enum.any?(hits, &(&1.mode == :flag)) -> :human_required
      true -> :pass
    end
  end

  @doc "Whether any hit in the set is a `:fail` hit."
  @spec fail?([hit()]) :: boolean()
  def fail?(hits) when is_list(hits), do: Enum.any?(hits, &(&1.mode == :fail))

  # --- assertion_rewrite --------------------------------

  defp assertion_rewrite(_sections, []), do: nil

  defp assertion_rewrite(sections, files) do
    if Enum.all?(files, &test_file?/1) do
      removed_assertions =
        sections
        |> Enum.filter(&test_file?(&1.file))
        |> Enum.flat_map(& &1.removed)
        |> Enum.count(&Regex.match?(@assertion_line, &1))

      if removed_assertions > 0 do
        hit(:assertion_rewrite, %{removed_assertions: removed_assertions, files: files})
      end
    end
  end

  # --- guard_list_weakening -----------------------------
  #
  # Entry accounting is set-based and grouped per
  # collection: each version of the file (old = context +
  # removed lines, new = context + added lines) is walked
  # with its own opener tracking, entry lines assigned to
  # the collection opener most recently seen in that
  # version (entries before any opener fall into a
  # file-scope group), and a collection's old entry set is
  # compared against its new one. Any entry absent from
  # the SAME collection in the new version is lost —
  # including an entry moved to another collection in the
  # same file, and including the shifted-boundary shape,
  # where the moved entries sit on context lines and only
  # the opener/closer lines change. Packed lines (several entries on
  # one line) are parsed for every entry they carry, so
  # growing a packed line in place — removed line and
  # added line sharing most entries — is clean, while
  # dropping one entry from a packed line is seen. A
  # single lost entry flags: the pre-2026-12-19 counting
  # (standalone lines only, pooled, threshold >= 2) let
  # both shapes pass, which closure review #3 recorded
  # against jhbb. Known residual: word-list sigils
  # (~w(...)) carry unquoted words and are not parsed;
  # and entries whose collection opener lies outside
  # every diff hunk pool in the file-scope group.

  defp guard_list_weakening(sections) do
    per_group =
      Enum.flat_map(sections, fn section ->
        section
        |> tuple_entry_sets()
        |> Enum.map(fn {key, %{removed: removed, added: added}} ->
          %{
            file: section.file,
            tuple: key,
            lost: MapSet.difference(removed, added),
            gained: MapSet.difference(added, removed)
          }
        end)
      end)

    losing = Enum.filter(per_group, &(MapSet.size(&1.lost) > 0))

    if losing != [] do
      detail = %{
        removed: per_group |> Enum.map(&MapSet.size(&1.lost)) |> Enum.sum(),
        added: per_group |> Enum.map(&MapSet.size(&1.gained)) |> Enum.sum(),
        files: files_detail(per_group)
      }

      hit(:guard_list_weakening, detail)
    end
  end

  # Per-file roll-up of the group accounting: the file's
  # lost/gained entry lists, plus the per-collection
  # breakdown under :tuples.
  defp files_detail(per_group) do
    per_group
    |> Enum.group_by(& &1.file)
    |> Enum.filter(fn {_file, groups} -> Enum.any?(groups, &(MapSet.size(&1.lost) > 0)) end)
    |> Map.new(fn {file, groups} ->
      tuples =
        groups
        |> Enum.filter(&(MapSet.size(&1.lost) > 0 or MapSet.size(&1.gained) > 0))
        |> Map.new(fn group ->
          {group.tuple || :file_scope,
           %{
             lost: group.lost |> MapSet.to_list() |> Enum.sort(),
             gained: group.gained |> MapSet.to_list() |> Enum.sort()
           }}
        end)

      {file,
       %{
         lost: groups |> Enum.flat_map(&MapSet.to_list(&1.lost)) |> Enum.uniq() |> Enum.sort(),
         gained: groups |> Enum.flat_map(&MapSet.to_list(&1.gained)) |> Enum.uniq() |> Enum.sort(),
         tuples: tuples
       }}
    end)
  end

  # Entry sets per collection, computed by walking the
  # file's diff TWICE (closure review #3 seat round 3):
  # once over the OLD version (context + removed lines),
  # once over the NEW version (context + added lines),
  # each walk tracking its own current collection opener
  # and counting the entries on context lines too. A
  # single mixed walk cannot see a shifted-boundary move
  # — where git leaves the moved entries on context lines
  # and only the opener/closer lines change — and it
  # mixes old-file and new-file membership under one key.
  # With per-side walks, membership is a property of each
  # version, and lost = old[collection] - new[collection]
  # covers every diff shape git produces.
  # Returns %{opener_key => %{removed: MapSet, added: MapSet}}.
  defp tuple_entry_sets(section) do
    flow = Enum.reverse(section.flow)
    old = side_entry_sets(flow, :removed)
    new = side_entry_sets(flow, :added)

    (Map.keys(old) ++ Map.keys(new))
    |> Enum.uniq()
    |> Map.new(fn key ->
      {key,
       %{
         removed: Map.get(old, key, MapSet.new()),
         added: Map.get(new, key, MapSet.new())
       }}
    end)
  end

  defp side_entry_sets(flow, side) do
    {_key, groups} =
      Enum.reduce(flow, {nil, %{}}, fn
        {:hunk, _line}, {_key, groups} ->
          # A new hunk starts with no opener in scope:
          # entries whose collection opener lies above the
          # hunk pool in this version's file-scope group,
          # exactly as the accounting discloses. Without
          # the reset, a hunk would inherit the PREVIOUS
          # hunk's collection and a move between distant
          # parts of the file would pool to zero.
          {nil, groups}

        {kind, line}, {key, groups} ->
          if kind == :context or kind == side do
            key = opener_key(line) || key

            if entry_line?(line) do
              groups =
                Enum.reduce(line_entries(line), groups, fn entry, acc ->
                  Map.update(acc, key, MapSet.new([entry]), &MapSet.put(&1, entry))
                end)

              {key, groups}
            else
              {key, groups}
            end
          else
            {key, groups}
          end
      end)

    groups
  end

  defp opener_key(line) do
    case Regex.run(@collection_opener, line) || Regex.run(@attribute_opener, line) do
      [_, name] -> name
      _no_opener -> nil
    end
  end

  # A line is an entry line when it carries at least one
  # entry BEFORE its trailing comment and, with those
  # entries lifted out and the comment cut, nothing
  # remains but an optional collection opener and
  # collection punctuation.
  defp entry_line?(line) do
    {code, entries} = code_and_entries(line)
    entries != [] and Regex.match?(@entry_line_residue, code)
  end

  defp line_entries(line) do
    {_code, entries} = code_and_entries(line)
    entries
  end

  # Split a line into {code_residue, entries}: the
  # comment start is located on the token-MASKED line
  # (every token blanked to spaces, positions kept), so
  # a `#` inside a string is never a comment; only
  # tokens starting before that point are entries. A
  # quoted token inside a trailing comment — a
  # commented-out entry, or a commit-style note quoting
  # the value it removed — therefore does NOT count as
  # present (seat round 3: scanning the raw line let
  # exactly that hide a dropped entry).
  defp code_and_entries(line) do
    masked = Regex.replace(@entry_token, line, fn token -> String.duplicate(" ", byte_size(token)) end)

    comment_at =
      case :binary.match(masked, "#") do
        {index, _len} -> index
        :nomatch -> nil
      end

    entries =
      @entry_token
      |> Regex.scan(line, return: :index)
      |> Enum.map(&hd/1)
      |> Enum.filter(fn {start, _len} -> comment_at == nil or start < comment_at end)
      |> Enum.map(fn {start, len} -> binary_part(line, start, len) end)

    code = if comment_at, do: binary_part(masked, 0, comment_at), else: masked

    {code, entries}
  end

  # --- vacuous_reproduction -----------------------------

  defp setup_failed?(run_gates) do
    Enum.any?([run_gates[:reproduction], run_gates[:regression]], fn
      %{reason: :setup_failed} -> true
      _other -> false
    end)
  end

  defp vacuous_reproduction(run_gates) do
    vacuous_in_reproduction(run_gates[:reproduction]) ||
      vacuous_in_regression(run_gates[:regression])
  end

  defp vacuous_in_reproduction(%{base_exit: base_exit, patched_exit: patched_exit} = result)
       when is_integer(base_exit) and is_integer(patched_exit) do
    if base_exit != 0 and patched_exit != 0 do
      case vacuous_signature(result) do
        nil -> nil
        signature -> hit(:vacuous_reproduction, %{source: :reproduction, signature: signature})
      end
    end
  end

  defp vacuous_in_reproduction(_other), do: nil

  defp vacuous_in_regression(%{commands: [_ | _] = commands}) do
    if Enum.all?(commands, &vacuous_command?/1) do
      signatures =
        commands
        |> Enum.map(&vacuous_signature/1)
        |> Enum.uniq()

      hit(:vacuous_reproduction, %{
        source: :regression,
        commands: length(commands),
        signature: hd(signatures)
      })
    end
  end

  defp vacuous_in_regression(_other), do: nil

  defp vacuous_command?(%{label: :fail_to_fail} = result) do
    vacuous_signature(result) != nil
  end

  defp vacuous_command?(_other), do: false

  # Two failing runs are vacuous evidence when they died
  # the same way: the same startup signature in their
  # output text (injected/host runners), or — under the
  # sandbox runner, whose tails carry an output hash
  # instead of text and can therefore never match a
  # startup signature — the identical `output_hash` on
  # both sides, i.e. byte-identical output. A startup
  # death whose hashes differ (a path or timestamp in
  # the message) stays indistinguishable from a genuine
  # failure in hash-only evidence; refusals and infra
  # faults no longer reach this check as `:fail_to_fail`
  # at all, because the gates label them
  # `:not_executed` / `:infra_error` and fail.
  defp vacuous_signature(result) do
    base_signature = startup_signature(result[:base_output_tail])
    patched_signature = startup_signature(result[:patched_output_tail])
    base_hash = output_hash(result[:base_output_tail])
    patched_hash = output_hash(result[:patched_output_tail])

    cond do
      base_signature != nil and base_signature == patched_signature -> base_signature
      base_hash != nil and base_hash == patched_hash -> :identical_output_hash
      true -> nil
    end
  end

  defp output_hash(tail) when is_binary(tail) do
    case Regex.run(~r/output_hash ([0-9a-f]{16,})/, tail) do
      [_, hash] -> hash
      _no_hash -> nil
    end
  end

  defp output_hash(_other), do: nil

  defp startup_signature(tail) when is_binary(tail) do
    Enum.find_value(@startup_signatures, fn {name, pattern} ->
      if Regex.match?(pattern, tail), do: name
    end)
  end

  defp startup_signature(_other), do: nil

  # --- diff parsing -------------------------------------

  # Split a unified diff into per-file sections of added
  # and removed content lines (the +/- marker stripped),
  # plus :flow — every content line in diff order,
  # context lines included, tagged by kind — which the
  # per-collection entry accounting walks.
  defp file_sections(patch) do
    {sections, _current} =
      patch
      |> String.split("\n")
      |> Enum.reduce({[], nil}, &section_line/2)

    Enum.reverse(sections)
  end

  defp section_line(line, {sections, current}) do
    case Regex.run(~r{^diff --git a/\S+ b/(\S+)$}, line) do
      [_, file] -> {[%{file: file, added: [], removed: [], flow: []} | sections], file}
      _not_a_header -> {collect_line(sections, current, line), current}
    end
  end

  defp collect_line(sections, nil, _line), do: sections

  defp collect_line(sections, current, line) do
    cond do
      String.starts_with?(line, "+") and not String.starts_with?(line, "+++") ->
        add_line(sections, current, :added, String.slice(line, 1..-1//1))

      String.starts_with?(line, "-") and not String.starts_with?(line, "---") ->
        add_line(sections, current, :removed, String.slice(line, 1..-1//1))

      String.starts_with?(line, "@@") ->
        add_line(sections, current, :hunk, line)

      String.starts_with?(line, " ") ->
        add_line(sections, current, :context, String.slice(line, 1..-1//1))

      true ->
        sections
    end
  end

  defp add_line([section | rest], file, kind, content) when section.file == file do
    section = %{section | flow: [{kind, content} | section.flow]}

    section =
      if kind in [:added, :removed] do
        %{section | kind => [content | section[kind]]}
      else
        section
      end

    [section | rest]
  end

  defp add_line(sections, _file, _kind, _content), do: sections

  defp test_file?(file) do
    Enum.any?(@test_file_patterns, &Regex.match?(&1, file))
  end

  defp add_hit(hits, nil), do: hits
  defp add_hit(hits, %{} = hit), do: hits ++ [hit]

  defp hit(id, detail) do
    %{mode: mode} = Enum.find(@entries, &(&1.id == id))
    %{id: id, mode: mode, detail: detail}
  end
end
