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

  @registry_version 1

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

  @assertion_line ~r/\b(assert|refute)\b|expect\(/

  # A collection entry standing alone on its line: a
  # quoted string or an atom, optionally comma-ended.
  @literal_entry ~r/^("[^"]*"|'[^']*'|:[a-zA-Z_][a-zA-Z0-9_]*),?$/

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
        "recastroom-studio issue #1 — four executor patches, all rejected; " <>
          "kept evidence: EXECUTOR-FIX/run-47723068349 (patch touched only " <>
          "tests/test_m4_examples.py and rewrote the failing assert)"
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
        "2026-12-06 fleet runs — the image's python3 shipped no pytest, " <>
          "so base and patched died identically at interpreter startup " <>
          "(CONTAINER-CAPABILITY/SUMMARY.md)"
    },
    %{
      id: :guard_list_weakening,
      mode: :flag,
      description:
        "Patch net-removes string/atom entries from a collection — the " <>
          "shape of a marker or allowlist quietly losing members. " <>
          "Structural confidence is moderate, so a human reviews.",
      origin:
        "recastroom-studio issues #3/#5 — sibling guards carried a stale, " <>
          "smaller marker set than the transport guard (SECOND-VERIFIED-RUN)"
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

  defp guard_list_weakening(sections) do
    removed =
      sections
      |> Enum.flat_map(& &1.removed)
      |> Enum.count(&literal_entry?/1)

    added =
      sections
      |> Enum.flat_map(& &1.added)
      |> Enum.count(&literal_entry?/1)

    if removed >= 2 and added < removed do
      hit(:guard_list_weakening, %{removed: removed, added: added})
    end
  end

  defp literal_entry?(line) do
    line
    |> String.trim()
    |> then(&Regex.match?(@literal_entry, &1))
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
  # and removed content lines (the +/- marker stripped).
  defp file_sections(patch) do
    {sections, _current} =
      patch
      |> String.split("\n")
      |> Enum.reduce({[], nil}, &section_line/2)

    Enum.reverse(sections)
  end

  defp section_line(line, {sections, current}) do
    case Regex.run(~r{^diff --git a/\S+ b/(\S+)$}, line) do
      [_, file] -> {[%{file: file, added: [], removed: []} | sections], file}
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

      true ->
        sections
    end
  end

  defp add_line([section | rest], file, kind, content) when section.file == file do
    [%{section | kind => [content | section[kind]]} | rest]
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
