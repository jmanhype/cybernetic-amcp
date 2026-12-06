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
        if done? do
          finish(mandate, workdir, turn, :complete)
        else
          loop(mandate, job, workdir, llm, turn + 1, nil, changed)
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
    with {_, 0} <- System.cmd("git", ["add", "-A"], cd: workdir, stderr_to_stdout: true),
         {patch, 0} <-
           System.cmd("git", ["diff", "--cached"], cd: workdir, stderr_to_stdout: true) do
      {:ok, patch}
    else
      {output, _code} -> {:error, {:git_failed, String.slice(output, 0, 200)}}
    end
  end

  defp changed_files(workdir) do
    case System.cmd("git", ["diff", "--cached", "--name-only"],
           cd: workdir,
           stderr_to_stdout: true
         ) do
      {output, 0} -> output |> String.split("\n", trim: true)
      _ -> []
    end
  end

  defp file_list(workdir) do
    case System.cmd("git", ["ls-files"], cd: workdir, stderr_to_stdout: true) do
      {output, 0} -> output |> String.split("\n", trim: true) |> Enum.take(200)
      _ -> []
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
         {_, 0} <-
           System.cmd("git", ["reset", "--hard", "HEAD"], cd: workdir, stderr_to_stdout: true),
         {_, 0} <- System.cmd("git", ["clean", "-fd"], cd: workdir, stderr_to_stdout: true) do
      {:ok, workdir}
    else
      {:error, reason, _file} ->
        File.rm_rf(workdir)
        {:error, {:copy_failed, reason}}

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
  defp default_llm(prompt), do: DefaultLLM.generate(prompt)

  defp build_prompt(mandate, item, workdir, notes) do
    feedback =
      if notes do
        "\nPrevious turn feedback (fix this before anything else):\n#{notes}\n"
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
    #{Enum.join(file_list(workdir), "\n")}
    """
  end
end
