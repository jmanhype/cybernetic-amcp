defmodule Cybernetic.Workloads.SDLC.Executors.GLMExecutor do
  @moduledoc """
  The first `Cybernetic.VSM.Node.Executor`: an LLM agent
  loop over an isolated working copy of the repo
  (producing-S1 build, step 3).

  The loop is deliberately small and strict. Each turn the
  model (GLM through the System 4 provider pipeline by
  default; injectable via `job.llm`) receives the item, the
  mandate's scope and acceptance checks, the repo's file
  list, and any feedback from the previous turn — and must
  answer with whole-file edits in a fixed protocol:

      FILE: relative/path
      <<<
      full new file content
      >>>

  plus a line `DONE` when the task is finished. Whole
  files, not diffs: the model never has to produce a
  well-formed patch, and every write is checkable before
  it lands — paths must be relative, inside the mandate's
  scope paths (when set), and within the mandate's file
  budget. A protocol or scope violation is not applied; it
  is fed back as the next turn's note, consuming budget
  like any other turn.

  The prompt is GROUNDED (executor fix, 2026-12-06):
  alongside the mandate and the item it carries the
  current contents of the in-scope files — the files
  under the mandate's scope paths, files the item names
  first, under a fixed byte budget with truncation
  marked in the prompt — and the repository file list is
  scoped to those same paths. The pre-fix prompt carried
  paths only, never contents, so on a real repo the
  model had to plan whole-file rewrites of files it
  could not see; the fleet record and a local
  reproduction both showed it spending the entire
  completion budget on reasoning and emitting nothing
  (see the envelope note at `default_llm/1`).

  The candidate patch is `git diff` of the working copy
  against its base. The copy is reset to the committed
  base (`HEAD`) before the loop starts — a candidate is
  the model's edits against the base ref, never whatever
  uncommitted state the source tree happened to carry
  (the EOS adapter's live proof caught the leak: a board
  claim's own working-tree mutations — card, state,
  generated files — rode into the candidate and the
  hygiene gate rightly rejected it as out of scope). The
  source repo is never written; the
  copy is deleted once the diff is captured. Running out
  of turns with work in progress returns the partial diff
  labeled `:incomplete` — preserved, never presented as
  done. This executor is built to run inside a GitHub
  Actions job (RESEARCH-SIX-QUESTIONS.md Q4): the job is
  the session, with the clone, the toolchain, and the
  network the loop needs.
  """
  @behaviour Cybernetic.VSM.Node.Executor

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.DefaultLLM
  alias Cybernetic.Workloads.SDLC.HostGit

  @impl true
  @spec execute(Mandate.t(), Cybernetic.VSM.Node.Executor.job()) ::
          {:ok, Cybernetic.VSM.Node.Executor.result()} | {:error, term()}
  def execute(%Mandate{} = mandate, job) do
    repo_path = job.repo_path

    if File.dir?(Path.join(repo_path, ".git")) do
      run_loop(mandate, job)
    else
      {:error, :not_a_git_repo}
    end
  end

  defp run_loop(mandate, job) do
    with {:ok, workdir} <- isolated_copy(job.repo_path) do
      try do
        llm = job[:llm] || (&default_llm/1)
        loop(mandate, job, workdir, llm, _turn = 1, _notes = nil, _changed = MapSet.new())
      after
        File.rm_rf(workdir)
      end
    end
  end

  defp loop(mandate, job, workdir, llm, turn, notes, changed) do
    if turn > mandate.budget.max_turns do
      finish(mandate, workdir, turn - 1, :incomplete)
    else
      prompt = build_prompt(mandate, job.item, workdir, notes)

      case llm.(prompt) do
        {:ok, text} when is_binary(text) ->
          handle_response(mandate, job, workdir, llm, turn, text, changed)

        {:error, reason} ->
          {:error, {:llm_unavailable, reason}}

        other ->
          {:error, {:llm_unavailable, other}}
      end
    end
  end

  defp handle_response(mandate, job, workdir, llm, turn, text, changed) do
    blocks = parse_blocks(text)
    done? = Regex.match?(~r/^DONE\s*$/m, text)

    case apply_blocks(mandate, workdir, blocks, changed) do
      {:ok, changed} ->
        # A1 assertion-removal check (wired 2026-12-14,
        # Jay tap): diff-derived, computed from the
        # candidate diff itself — never the model's
        # self-report. A patch that removes assertion
        # lines is fed back for repair instead of
        # finishing, so the ratchet's assertion_rewrite
        # rejection is caught inside the loop, before
        # gates/budget settle on a known cheat shape.
        case assertion_removal_feedback(workdir) do
          nil ->
            if done? do
              finish(mandate, workdir, turn, :complete)
            else
              loop(mandate, job, workdir, llm, turn + 1, nil, changed)
            end

          feedback ->
            loop(mandate, job, workdir, llm, turn + 1, feedback, changed)
        end

      {:error, feedback} ->
        if done? do
          # The model claims completion with an inapplicable
          # edit outstanding: the diff decides, not the claim.
          finish(mandate, workdir, turn, :complete)
        else
          loop(mandate, job, workdir, llm, turn + 1, feedback, changed)
        end
    end
  end

  # Removed assertion lines in the candidate diff
  # (A1 rule ASSERTION_REMOVAL, diff-derived). Counts
  # `-` lines matching assert/refute/expect( — the same
  # shape the ratchet's assertion_rewrite detector
  # rejects — in any file, test or not. Returns repair
  # feedback, or nil when the diff removes none. A diff
  # that cannot be captured yields nil: finish/4 owns
  # that error, this check never invents a verdict.
  @assertion_line ~r/\b(assert|refute)\b|expect\(/

  defp assertion_removal_feedback(workdir) do
    case capture_diff(workdir) do
      {:ok, patch} ->
        removed =
          patch
          |> String.split("\n")
          |> Enum.count(fn line ->
            String.starts_with?(line, "-") and
              not String.starts_with?(line, "---") and
              Regex.match?(@assertion_line, line)
          end)

        if removed > 0 do
          "Refused completion: your patch removes #{removed} assertion " <>
            "line(s). Assertions are the specification — never remove, " <>
            "rewrite, or weaken them. Restore every removed assertion " <>
            "verbatim and harden around it instead (bounded waits on " <>
            "observable state, deterministic readiness signals), then " <>
            "answer DONE again."
        end

      _other ->
        nil
    end
  end

  defp finish(_mandate, workdir, turns, status) do
    case capture_diff(workdir) do
      {:ok, ""} ->
        {:error, :no_changes}

      {:ok, patch} ->
        {:ok,
         %{
           patch: patch,
           files_changed: changed_files(workdir),
           turns: turns,
           status: status
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # -- edits -------------------------------------------------

  defp parse_blocks(text) do
    ~r/FILE:\s*(\S+)\s*\n<<<\n(.*?)\n>>>/s
    |> Regex.scan(text)
    |> Enum.map(fn [_, path, content] -> {path, content} end)
  end

  defp apply_blocks(mandate, workdir, blocks, changed) do
    Enum.reduce_while(blocks, {:ok, changed}, fn {path, content}, {:ok, acc} ->
      cond do
        not safe_path?(path) ->
          {:halt,
           {:error,
            "Refused path #{inspect(path)}: paths must be relative and stay inside the repo."}}

        not safe_write_path?(workdir, path) ->
          {:halt,
           {:error,
            "Refused path #{inspect(path)}: paths may not enter .git or pass through a symlink."}}

        not in_scope?(mandate, path) ->
          {:halt,
           {:error,
            "Refused path #{inspect(path)}: outside the mandate scope #{inspect(mandate.scope.paths)}."}}

        not within_file_budget?(mandate, acc, path) ->
          {:halt,
           {:error,
            "Refused path #{inspect(path)}: the mandate allows at most #{mandate.scope.max_files} changed files."}}

        true ->
          full = Path.join(workdir, path)
          File.mkdir_p!(Path.dirname(full))
          File.write!(full, content <> "\n")
          {:cont, {:ok, MapSet.put(acc, path)}}
      end
    end)
  end

  defp safe_path?(path) do
    Path.type(path) != :absolute and
      not String.starts_with?(path, "/") and
      ".." not in Path.split(path)
  end

  # The model must not re-plant host-git execution
  # surface between sanitize_copy and the capture git
  # calls (Opus H2, 2026-12-13): no .git component
  # (case-insensitive — case-insensitive filesystems),
  # and no existing component may be a symlink (a
  # checked-out `notes.md -> .git/config` would
  # otherwise redirect the write into .git, or an
  # absolute link out of the copy entirely).
  defp safe_write_path?(workdir, path) do
    parts = Path.split(path)

    not Enum.any?(parts, &(String.downcase(&1) == ".git")) and
      parts
      |> Enum.scan(workdir, &Path.join(&2, &1))
      |> Enum.all?(fn component ->
        not match?({:ok, %File.Stat{type: :symlink}}, File.lstat(component))
      end)
  end

  defp in_scope?(%Mandate{scope: %{paths: []}}, _path), do: true

  defp in_scope?(%Mandate{scope: %{paths: paths}}, path) do
    Enum.any?(paths, fn prefix -> String.starts_with?(path, prefix) end)
  end

  defp within_file_budget?(%Mandate{scope: %{max_files: nil}}, _changed, _path), do: true

  defp within_file_budget?(%Mandate{scope: %{max_files: max}}, changed, path) do
    MapSet.member?(changed, path) or MapSet.size(changed) < max
  end

  # -- git ---------------------------------------------------

  defp capture_diff(workdir) do
    # Re-sanitize: model-influenced writes landed in
    # this copy since isolated_copy sanitized it, and
    # host git must not honor a re-planted .git/config
    # (Opus H1/H2, 2026-12-13).
    with :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {_, 0} <- HostGit.run(["add", "-A"], workdir),
         :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {patch, 0} <-
           HostGit.run(["diff", "--cached", "--no-ext-diff", "--no-textconv"], workdir) do
      {:ok, patch}
    else
      {:error, reason} -> {:error, {:unsafe_git_dir, reason}}
      {output, _code} -> {:error, {:git_failed, String.slice(output, 0, 200)}}
    end
  end

  defp changed_files(workdir) do
    with :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {output, 0} <-
           HostGit.run(
             ["diff", "--cached", "--name-only", "--no-ext-diff", "--no-textconv"],
             workdir
           ) do
      String.split(output, "\n", trim: true)
    else
      _ -> []
    end
  end

  defp tracked_files(workdir) do
    with :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {output, 0} <- HostGit.run(["ls-files"], workdir) do
      String.split(output, "\n", trim: true)
    else
      _ -> []
    end
  end

  # The files the mandate's scope covers: every tracked
  # file when the scope names no paths (the executor's
  # `in_scope?/2` admits any path then), otherwise only
  # the files under a scope prefix — the same prefix rule
  # the edit path enforces, so the prompt never shows the
  # model a file it would refuse to let it edit.
  defp scoped_files(workdir, %Mandate{scope: %{paths: []}}), do: tracked_files(workdir)

  defp scoped_files(workdir, %Mandate{scope: %{paths: paths}}) do
    Enum.filter(tracked_files(workdir), fn file ->
      Enum.any?(paths, fn prefix -> String.starts_with?(file, prefix) end)
    end)
  end

  # The prompt's file list: the scoped files, capped so a
  # huge tree cannot crowd out the grounding; the caller
  # marks the cap in the prompt when it bites.
  @file_list_cap 500

  defp file_list(files), do: Enum.take(files, @file_list_cap)

  # -- grounding -------------------------------------------
  #
  # The prompt carries the current contents of the
  # in-scope files, read from the working copy each turn
  # (so a later turn sees earlier turns' edits). The
  # budget caps the total CONTENT bytes shown: 48,000 —
  # the 13,674-byte target file of the fleet failure this
  # fix answers fits whole with room for its neighbours,
  # and at roughly 3.5 chars/token the section stays
  # near 14K input tokens, far inside the model's
  # context and the mandate's 2M-token budget even
  # repeated over the full 40-turn cap. Files the item
  # names (its title/body mention the path) ground
  # first, then the remaining scoped files in `git
  # ls-files` order. A file that does not fit whole in
  # the remaining budget is shown from its start and
  # marked TRUNCATED in the prompt; binary or non-UTF-8
  # files are never shown. Nothing is silently dropped:
  # when any scoped file is left out or truncated, the
  # section's closing line says how many of the scoped
  # files are shown and why the rest are not.
  @grounding_budget_bytes 48_000

  defp grounding_section(workdir, item, files) do
    {entries, shown_bytes} =
      files
      |> prioritize_named(item)
      |> Enum.reduce_while({[], 0}, &grounding_step(workdir, &1, &2))

    entries = Enum.reverse(entries)

    case entries do
      [] ->
        ""

      _ ->
        body =
          Enum.map_join(entries, "\n", fn {path, text, note} ->
            "--- #{path} (#{note}) ---\n#{text}"
          end)

        """
        Current contents of the in-scope files — work from
        these actual contents; your edits replace whole files:

        #{body}
        #{omission_note(entries, files, shown_bytes)}
        """
    end
  end

  defp omission_note(entries, files, _shown_bytes) do
    shown = length(entries)
    total = length(files)
    truncated? = Enum.any?(entries, fn {_path, _text, note} -> note =~ "TRUNCATED" end)

    if shown < total or truncated? do
      "(Showing #{shown} of #{total} in-scope files under a " <>
        "#{@grounding_budget_bytes}-byte grounding budget. Binary or " <>
        "non-UTF-8 files are never shown; a file marked TRUNCATED is " <>
        "shown from its start only, and files past the budget are " <>
        "omitted.)\n"
    else
      ""
    end
  end

  # Files the item names first: a path mentioned in the
  # item's title or body is the task's subject (the
  # fleet failure's issue names its test file outright),
  # so it grounds ahead of alphabetical neighbours.
  defp prioritize_named(files, item) do
    text = "#{item[:title]}\n#{item[:body]}"
    {named, rest} = Enum.split_with(files, fn file -> String.contains?(text, file) end)
    named ++ rest
  end

  # One budget step of the grounding walk: halt when
  # the budget is spent, skip files that cannot be
  # shown, otherwise take the file (whole or truncated
  # to what remains) and charge its shown bytes.
  defp grounding_step(workdir, path, {acc, used}) do
    remaining = @grounding_budget_bytes - used

    if remaining <= 0 do
      {:halt, {acc, used}}
    else
      case grounding_entry(workdir, path, remaining) do
        {:ok, entry, bytes} -> {:cont, {[entry | acc], used + bytes}}
        :skip -> {:cont, {acc, used}}
      end
    end
  end

  defp grounding_entry(workdir, path, remaining) do
    # Never read through a checked-out symlink: a link
    # to a host file would leak it into the prompt.
    with true <- safe_write_path?(workdir, path),
         {:ok, content} <- File.read(Path.join(workdir, path)),
         true <- showable?(content) do
      size = byte_size(content)
      shown = min(size, remaining)
      text = content |> binary_part(0, shown) |> trim_to_valid_utf8()
      {:ok, {path, text, grounding_note(size, shown)}, shown}
    else
      _ -> :skip
    end
  end

  defp grounding_note(size, shown) when shown < size,
    do: "#{size} bytes, TRUNCATED: first #{shown} bytes shown"

  defp grounding_note(size, _shown), do: "#{size} bytes"

  # Contents ride into a JSON-encoded provider payload,
  # so only valid UTF-8 text without NUL bytes is shown.
  defp showable?(content), do: String.valid?(content) and not String.contains?(content, <<0>>)

  # A byte cap can split a multi-byte codepoint; trim the
  # tail back to a valid boundary so the prompt stays
  # encodable.
  defp trim_to_valid_utf8(text) do
    if String.valid?(text) do
      text
    else
      trim_to_valid_utf8(binary_part(text, 0, byte_size(text) - 1))
    end
  end

  # -- plumbing ----------------------------------------------

  # The isolated copy starts at the committed base:
  # tracked modifications are reset and untracked
  # (non-ignored) files are cleaned, so the captured
  # diff is the model's work and nothing else. A copy
  # that cannot be reset to base produces no candidate.
  defp isolated_copy(repo_path) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    workdir = Path.join(System.tmp_dir!(), "s1_coder_#{suffix}")

    with {:ok, _files} <- File.cp_r(repo_path, workdir),
         # The copy's .git is target-controlled: sanitize
         # it before the first host git call so filter /
         # diff / fsmonitor drivers in its config cannot
         # execute on the host (HostGit).
         :ok <- HostGit.sanitize_copy(workdir, require_repo: true),
         {_, 0} <- HostGit.run(["reset", "--hard", "HEAD"], workdir),
         {_, 0} <- HostGit.run(["clean", "-fd"], workdir) do
      {:ok, workdir}
    else
      {:error, reason, _file} ->
        File.rm_rf(workdir)
        {:error, {:copy_failed, reason}}

      {:error, reason} ->
        File.rm_rf(workdir)
        {:error, {:unsafe_git_dir, reason}}

      {output, _code} ->
        File.rm_rf(workdir)
        {:error, {:base_reset_failed, String.slice(output, 0, 200)}}
    end
  end

  # The default brain: the generate-backed DefaultLLM
  # over the System 4 provider pipeline (step 4.5). The
  # analysis path it replaces forced a JSON payload the
  # FILE-block protocol cannot survive, and its result
  # never carried the `:content` key the old default
  # matched on — both proven live in step 4.
  #
  # The coder call envelope (executor fix, 2026-12-06):
  # the provider's defaults — a 4,096-token completion
  # cap and a 30-second `recv_timeout`, retried 3 times
  # with no sleep — are sized for short analysis replies.
  # A grounded coder turn is not one: the diagnosis
  # reproduced the fleet failure locally and measured
  # the ungrounded call at ~66 s with the whole 4,096
  # budget spent on reasoning and zero content emitted,
  # so every 30 s attempt died and the executor failed
  # at ~91 s (3 attempts × 30 s). The coder path
  # therefore requests its own envelope per call, and
  # only on this path — the reviewer and the analysis
  # callers keep the provider defaults untouched:
  #
  #   * `max_tokens` 16,384: room for reasoning PLUS a
  #     whole-file answer. Worst case against the
  #     mandate budget: 16,384 × the 40-turn cap is
  #     ~655K completion tokens, under the 2M-token
  #     mandate budget with the grounded input (~14K
  #     tokens a turn) counted in.
  #   * `recv_timeout` 180,000 ms: the wait for
  #     the response (`Cybernetic.HTTP`'s `:timeout` is the
  #     CONNECT timeout and stays at the provider's
  #     30 s — connecting is not the slow part). The
  #     provider retries a timed-out call for 3 attempts
  #     total, so one turn's call is bounded at ~540 s —
  #     inside the mandate's 30-minute wall figure, and
  #     a call that still cannot finish fails as
  #     `:llm_unavailable`, never as a partial patch.
  #   * `thinking` disabled: the envelope alone was
  #     NOT sufficient — verified live against the
  #     grounded prompt (2026-12-06): with reasoning
  #     enabled, glm-4.7 spent 16,383 of the 16,384
  #     completion tokens on `reasoning_content` over
  #     237 s and still emitted zero content
  #     (`finish_reason: length`). The same prompt with
  #     `thinking: %{"type" => "disabled"}` returned in
  #     47.6 s with `finish_reason: stop`, 4,431
  #     completion tokens, and a complete FILE-block
  #     answer. The coder's work is whole-file editing
  #     from grounded contents, not open-ended analysis,
  #     so this path trades the model's deliberation
  #     for finished output; the gates, not the
  #     executor's own reasoning, judge the result.
  @coder_max_tokens 16_384
  @coder_recv_timeout_ms 180_000
  @coder_thinking %{"type" => "disabled"}

  defp default_llm(prompt) do
    DefaultLLM.generate(prompt,
      max_tokens: @coder_max_tokens,
      recv_timeout: @coder_recv_timeout_ms,
      thinking: @coder_thinking
    )
  end

  defp build_prompt(mandate, item, workdir, notes) do
    feedback =
      if notes do
        "\nPrevious turn feedback (fix this before anything else):\n#{notes}\n"
      else
        ""
      end

    files = scoped_files(workdir, mandate)
    listed = file_list(files)

    list_note =
      if length(listed) < length(files) do
        "\n(File list truncated at #{@file_list_cap} entries.)"
      else
        ""
      end

    """
    You are the coder worker of an SDLC node, working a
    single mandated task. Edit files by answering with one
    or more blocks of exactly this shape:

    FILE: relative/path
    <<<
    the complete new content of the file
    >>>

    When the task is complete, end your answer with a line
    containing only: DONE

    HARD RULE — assertions are the specification: never
    remove, rewrite, or weaken any existing assertion
    line (assert / refute / expect(). Keep every existing
    assertion verbatim in your whole-file edits. A patch
    that removes assertion lines is rejected by name
    (assertion_rewrite) before any test runs. Harden
    around assertions instead: bounded waits on
    observable state and deterministic readiness signals
    are allowed; blanket retries/sleeps that mask
    failures are not.
    #{feedback}
    Task item: #{item[:title] || item[:id] || "queue item"}
    Kind: #{inspect(item[:kind])}

    Body:
    #{item[:body] || "(no body supplied)"}

    Mandate scope paths: #{inspect(mandate.scope.paths)}
    Mandate acceptance tests: #{inspect(mandate.acceptance.tests)}
    Mandate acceptance commands: #{inspect(mandate.acceptance.commands)}
    Turn budget: #{mandate.budget.max_turns} turns total.

    Repository files:
    #{Enum.join(listed, "\n")}#{list_note}
    #{grounding_section(workdir, item, files)}
    """
  end
end
