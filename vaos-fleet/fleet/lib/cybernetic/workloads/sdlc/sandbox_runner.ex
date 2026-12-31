defmodule Cybernetic.Workloads.SDLC.SandboxRunner do
  @moduledoc """
  The default command runner for the gate stack and the
  tester kind (Slice 9): mandate commands run **only**
  through `Cybernetic.Sandbox`, never on the host.

  It fills the runner seam,
  `fun.(command, cwd) :: {output, exit_code, outcome}`,
  where `outcome` is the tri-state `:ran` |
  `:not_executed` | `:infra_error` (see "Fail-closed
  outcomes"). An injected runner may still return the
  legacy `{output, exit_code}` pair; consumers normalize
  that as `:ran` via `normalize_result/1`, because an
  injected runner's caller owns its execution. What
  changed is what stands behind the seam by default: the
  previous default handed the mandate's command string
  to a host shell inside the working copy. A mandate
  command is target-repo code execution, and a throwaway
  copy is not a sandbox — so that path is gone, and
  nothing in this module can reach a host process.

  ## Mapping: exact operator allowlist

  The sandbox contract takes a check **name**, never a
  command line. The bridge from a mandate command string
  to a check name is an operator-configured allowlist:

      config :cybernetic, :sandbox_command_checks, %{
        "mix test" => :mix_test
      }

  The lookup is an exact string match on the whole
  command — no trimming, normalization, prefix, or
  substring matching. `"mix test "` and
  `"mix test && anything"` are different strings and are
  unmapped. The command string is therefore never
  interpreted here: it is only a lookup key, and the
  argv that actually runs is the one the sandbox adapter
  resolves from the check name on its own host
  configuration.

  One prefix is normalized before the lookup: the
  `export …; ` block `Gates.RepoSetup` wraps around a
  prepared Python copy's gate commands. That prefix
  embeds the per-run copy path, so exact matching could
  never map a Python gate command. Only the exact
  RepoSetup shape is stripped — `export NAME="value"; `
  or `export NAME=1; ` segments whose names are the five
  RepoSetup exports (`PATH`, `VIRTUAL_ENV`,
  `PLAYWRIGHT_BROWSERS_PATH`,
  `PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS`,
  `PLAYWRIGHT_NODEJS_PATH`) — and the remainder must
  still match an allowlist key exactly. The exports
  themselves are discarded, never applied: inside the
  sandbox the check's host-configured argv and image
  define the environment, so a forged prefix can only
  ever select the same check the bare command selects.

  ## Fail-closed outcomes (tri-state)

  The third tuple element distinguishes a command that
  provably ran from one that never ran and from an
  infrastructure fault. Overloading all three onto exit
  code 1 laundered refusals into gate passes (a refused
  regression command read as an ordinary `:fail_to_fail`
  exit-1 pair, and a refused base run credited a
  `:fail_to_pass` fix that was never observed), so
  consumers must fail closed on anything but `:ran`:

    * `:ran` — the check provably executed. Either a
      receipt whose `check_name` matches the requested
      check, whose `exit_status` is an integer, and
      whose `host_proof` is present and not an
      `unproven_*` label (exit 0 is a pass; a proven
      non-zero receipt reports its own status), or a
      `{:error, {:check_failed, details}}` whose
      `check_name` matches and whose `exit_status` is
      a non-zero integer (reported as that status).
    * `:not_executed` — nothing ran: command not in
      the allowlist, allowlist config not a map, mapped
      value not a valid check name, non-string
      command/cwd, invalid limits, or the sandbox
      reporting itself unavailable/denied (the default
      `Cybernetic.Sandbox.Noop` adapter). Exit 1.
    * `:infra_error` — a run was attempted but is not
      proven: container start failure, unverified run,
      snapshot/timeout faults, the adapter raising,
      throwing, or exiting, an unrecognized adapter
      result, a `check_failed` with a 0/missing/
      non-integer status or a mismatched `check_name`,
      and any receipt that fails the identity/proof
      check above (mismatched `check_name`, missing or
      `unproven_*` `host_proof`, non-integer
      `exit_status`) — including an exit-0 receipt.
      Exit 1, never 0.

  With nothing configured (no adapter, empty allowlist)
  every command is `:not_executed`. There is no host
  fallback in any branch.

  ## What the output text is

  A sandbox receipt carries an `output_hash`, not the
  check's output. The output string returned here is
  therefore a statement *about* the run — check name,
  exit status, output hash — and says so. Gate and
  tester output tails under this runner carry that
  statement, not the command's own words.
  """

  alias Cybernetic.Sandbox

  @typedoc "Whether a command provably ran, never ran, or hit an infrastructure fault."
  @type outcome :: :ran | :not_executed | :infra_error

  @type result :: {String.t(), integer(), outcome()}

  # Sandbox error reasons that mean nothing was ever
  # dispatched, as opposed to an attempted-but-unproven
  # run. Everything else an adapter reports is infra.
  @not_executed_reasons [:sandbox_unavailable, :invalid_limits, :invalid_check_name, :denied]

  # Bounds for anything echoed into the output text: the
  # command is mandate data already present in the
  # evidence, but a refusal message must not become an
  # unbounded copy of it (or of an adapter's error term).
  @max_echo 200

  @doc """
  Run a mandate `command` against the working copy at
  `cwd` through the sandbox, per the operator allowlist.

  Returns `{output, exit_code, outcome}`. The exit code
  is 0 only for a proven exit-0 receipt (`:ran`); every
  `:not_executed` and `:infra_error` outcome is exit 1.
  Never raises and never executes anything on the host.
  """
  @spec run(term(), term()) :: result()
  def run(command, cwd) when is_binary(command) and is_binary(cwd) do
    case lookup(strip_repo_setup_prefix(command)) do
      {:ok, check_name} ->
        run_mapped(check_name, cwd)

      :unmapped ->
        refuse(
          "command #{echo(command)} is not in the operator sandbox allowlist " <>
            "(config :cybernetic, :sandbox_command_checks; exact match only)"
        )

      {:invalid, why} ->
        refuse(why)
    end
  end

  def run(command, _cwd) when not is_binary(command),
    do: refuse("command is not a string")

  def run(_command, _cwd),
    do: refuse("working directory is not a string")

  @doc """
  Normalize any runner-seam result to the tri-state
  `{output, exit_code, outcome}` shape.

  The legacy injected-runner pair `{output, exit_code}`
  is `:ran` — the caller that injected that runner owns
  how its commands execute, and the pair has always
  meant "this ran and exited so". A tri-state triple is
  passed through (with a contradictory exit 0 on a
  non-`:ran` outcome corrected to 1, so the exit field
  can never read as a pass the outcome denies).
  Anything else is a malformed runner result and fails
  closed as `:infra_error`, exit 1.
  """
  @spec normalize_result(term()) :: result()
  def normalize_result({output, exit_code, outcome})
      when is_integer(exit_code) and outcome in [:ran, :not_executed, :infra_error] do
    if outcome != :ran and exit_code == 0 do
      {output, 1, outcome}
    else
      {output, exit_code, outcome}
    end
  end

  def normalize_result({output, exit_code}) when is_integer(exit_code) do
    {output, exit_code, :ran}
  end

  def normalize_result(_malformed) do
    {"sandbox runner infra_error (fail-closed, no proven run): " <>
       "runner returned a malformed result", 1, :infra_error}
  end

  # --- RepoSetup export prefix ------------------------
  #
  # `Gates.RepoSetup.wrap_runner/3` prefixes a prepared
  # Python copy's commands with environment exports that
  # embed the per-run copy path. Strip exactly that
  # shape — whitelisted names, quoted values without a
  # quote or semicolon inside, or the literal `=1` — and
  # nothing else. A segment that does not match stops
  # the stripping, so the remainder (prefix included)
  # simply fails the exact lookup and is refused. The
  # stripped exports are discarded: the sandbox check's
  # argv and image define its environment.
  @repo_setup_export ~r/\Aexport (?:PATH|VIRTUAL_ENV|PLAYWRIGHT_BROWSERS_PATH|PLAYWRIGHT_NODEJS_PATH)="[^";]*"; /
  @repo_setup_flag "export PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS=1; "

  defp strip_repo_setup_prefix(command) do
    cond do
      String.starts_with?(command, @repo_setup_flag) ->
        command
        |> binary_part(
          byte_size(@repo_setup_flag),
          byte_size(command) - byte_size(@repo_setup_flag)
        )
        |> strip_repo_setup_prefix()

      true ->
        case Regex.run(@repo_setup_export, command) do
          [segment] ->
            command
            |> binary_part(byte_size(segment), byte_size(command) - byte_size(segment))
            |> strip_repo_setup_prefix()

          nil ->
            command
        end
    end
  end

  # --- Allowlist --------------------------------------

  # `Map.fetch/2` on the raw string is the whole match:
  # nothing about the command is normalized, so a
  # near-miss is simply a different key. The mapped
  # value is validated here (not only by the sandbox
  # front door) so a bad operator config is named as a
  # config fault rather than as a sandbox error.
  defp lookup(command) do
    case Application.get_env(:cybernetic, :sandbox_command_checks, %{}) do
      allowlist when is_map(allowlist) and not is_struct(allowlist) ->
        case Map.fetch(allowlist, command) do
          {:ok, check_name} -> validate_mapped(command, check_name)
          :error -> :unmapped
        end

      _not_a_map ->
        {:invalid, "sandbox allowlist config (:sandbox_command_checks) is not a map"}
    end
  end

  defp validate_mapped(command, check_name) do
    case Sandbox.validate_check_name(check_name) do
      :ok ->
        {:ok, check_name}

      {:error, _invalid} ->
        {:invalid, "sandbox allowlist maps command #{echo(command)} to an invalid check name"}
    end
  end

  # --- Sandbox dispatch -------------------------------

  # The working copy path is the snapshot ref. Limits
  # come from operator config and default to an empty
  # map so the sandbox's own defaults apply; anything
  # invalid is refused by the sandbox's validation and
  # lands in the fail-closed branch below.
  defp run_mapped(check_name, cwd) do
    limits = Application.get_env(:cybernetic, :sandbox_command_limits, %{})

    result =
      try do
        {:returned, Sandbox.run_check(check_name, cwd, limits)}
      rescue
        exception -> {:crashed, "raised #{inspect(exception.__struct__)}"}
      catch
        kind, _value -> {:crashed, "#{kind} in the sandbox adapter"}
      end

    case result do
      {:returned, outcome} -> interpret(check_name, outcome)
      {:crashed, how} -> infra("sandbox check #{name(check_name)} did not run: adapter #{how}")
    end
  end

  # A receipt is `:ran` only when it is bound to the
  # requested check and carries proof: `check_name`
  # must match what was asked for, `exit_status` must
  # be an integer, and `host_proof` must be present and
  # not an `unproven_*` label. An exit-0 receipt that
  # fails any of that is `:infra_error`, never a pass —
  # the gated microVM adapter returns guest-exit
  # receipts stamped `unproven_*`, and an adapter that
  # answers for the wrong check proves nothing about
  # this one. A proven receipt reports its own status
  # (the Podman adapter only receipts exit 0; the
  # contract leaves room for a proven non-zero one).
  defp interpret(check_name, {:ok, receipt}) when is_map(receipt) do
    cond do
      not check_name_matches?(check_name, receipt[:check_name]) ->
        infra(
          "sandbox check #{name(check_name)} returned a receipt for a different check " <>
            "(#{echo(receipt[:check_name])}); identity unproven"
        )

      not is_integer(receipt[:exit_status]) ->
        infra(
          "sandbox check #{name(check_name)} returned a receipt without an integer exit status"
        )

      not proven_host?(receipt[:host_proof]) ->
        infra(
          "sandbox check #{name(check_name)} returned a receipt without proven host_proof " <>
            "(#{echo(receipt[:host_proof])}); run unproven"
        )

      receipt.exit_status == 0 ->
        {"sandbox check #{name(check_name)} exited 0; #{hash_note(receipt)}; " <>
           "#{proof_note(receipt)}. " <>
           "The sandbox receipt carries an output hash only, not the output text.", 0, :ran}

      true ->
        {"sandbox check #{name(check_name)} returned a receipt with exit status " <>
           "#{receipt.exit_status}; #{hash_note(receipt)}; #{proof_note(receipt)}. " <>
           "Not a pass.", receipt.exit_status, :ran}
    end
  end

  defp interpret(check_name, {:ok, _receipt}) do
    infra("sandbox check #{name(check_name)} returned a receipt that is not a map")
  end

  # A check that provably ran and failed: the details
  # must name the requested check and carry its
  # non-zero status. Details carry no `host_proof` by
  # design (H2: proof never rides a failed run), so
  # identity here is the check name alone; a mismatch
  # or a missing name is `:infra_error`, so a failed
  # base run can never credit a fix it did not observe.
  defp interpret(check_name, {:error, {:check_failed, details}}) when is_map(details) do
    status = details[:exit_status]

    cond do
      not check_name_matches?(check_name, details[:check_name]) ->
        infra(
          "sandbox check #{name(check_name)} reported check_failed for a different check " <>
            "(#{echo(details[:check_name])}); identity unproven"
        )

      not (is_integer(status) and status != 0) ->
        infra(
          "sandbox check #{name(check_name)} reported check_failed without a usable " <>
            "non-zero exit status"
        )

      true ->
        {"sandbox check #{name(check_name)} failed with exit status #{status}; " <>
           "#{hash_note(details)}. " <>
           "The sandbox reports an output hash only, not the output text.", status, :ran}
    end
  end

  defp interpret(check_name, {:error, {:check_failed, _details}}) do
    infra(
      "sandbox check #{name(check_name)} reported check_failed without a usable " <>
        "non-zero exit status"
    )
  end

  defp interpret(check_name, {:error, {reason, _details}}) when is_atom(reason) do
    error_outcome(check_name, reason)
  end

  defp interpret(check_name, {:error, reason}) when is_atom(reason) do
    error_outcome(check_name, reason)
  end

  defp interpret(check_name, {:error, reason}) do
    infra("sandbox check #{name(check_name)} did not complete: #{echo(reason)}")
  end

  defp interpret(check_name, _unexpected) do
    infra("sandbox check #{name(check_name)} returned an unrecognized result")
  end

  # Reasons that mean nothing was dispatched are
  # `:not_executed`; every other adapter error (start
  # failure, unverified run, snapshot fault, timeout)
  # is an attempted-but-unproven `:infra_error`.
  defp error_outcome(check_name, reason) when reason in @not_executed_reasons do
    refuse("sandbox check #{name(check_name)} did not complete: #{reason}")
  end

  defp error_outcome(check_name, reason) do
    infra("sandbox check #{name(check_name)} did not complete: #{reason}")
  end

  # Atom and string spellings of the same check name
  # match (the allowlist may map to either); anything
  # else — missing, boolean, another name — does not.
  defp check_name_matches?(requested, reported) do
    case {name_string(requested), name_string(reported)} do
      {same, same} when is_binary(same) -> true
      _different -> false
    end
  end

  defp name_string(value) when is_atom(value) and value not in [nil, true, false],
    do: Atom.to_string(value)

  defp name_string(value) when is_binary(value) and value != "", do: value
  defp name_string(_other), do: nil

  # `host_proof` must be present and must not carry an
  # `unproven` label. Any other atom/string label an
  # adapter stamps as its proof is accepted here; what
  # earns that label is the adapter's own host proof,
  # reviewed where the adapter is configured.
  defp proven_host?(host_proof) do
    case name_string(host_proof) do
      nil -> false
      "unproven" -> false
      "unproven_" <> _rest -> false
      _proven -> true
    end
  end

  # --- Output text ------------------------------------

  defp refuse(why) do
    {"sandbox runner refused (fail-closed, nothing was executed on the host): #{why}", 1,
     :not_executed}
  end

  defp infra(why) do
    {"sandbox runner infra_error (fail-closed, no proven run): #{why}", 1, :infra_error}
  end

  defp hash_note(%{output_hash: hash}) when is_binary(hash) and hash != "",
    do: "output_hash #{bounded(hash)}"

  defp hash_note(_no_hash), do: "no output_hash reported"

  # Gate evidence names the proof label (and dispatch host,
  # when the receipt carries one) so a dispatched run is
  # never read as a local one downstream.
  defp proof_note(receipt) do
    base = "host_proof #{echo(receipt[:host_proof])}"

    case receipt[:dispatch] do
      %{host: host} when is_binary(host) -> base <> " via dispatch host #{bounded(host)}"
      _ -> base
    end
  end

  defp name(check_name) when is_atom(check_name), do: Atom.to_string(check_name)
  defp name(check_name), do: check_name

  defp echo(term) when is_binary(term), do: inspect(bounded(term))
  defp echo(term), do: term |> inspect(limit: 20, printable_limit: @max_echo) |> bounded()

  defp bounded(string) do
    if String.length(string) > @max_echo do
      String.slice(string, 0, @max_echo) <> "…"
    else
      string
    end
  end
end
