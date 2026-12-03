# Verification probe P5+P6 — closing-audit charges 5 and 6 at 2c1610b.
#
# Charge 5: Cybernetic.VSM.Recursive.Supervisor was NOT a child of
# Cybernetic.Application at 07d0c17 (on-demand only). After-state,
# Phase 1 below: the full tree boots with the Recursive Supervisor +
# its Registry ALIVE, and a spawn smoke runs through the booted
# supervisor's public API.
#
# Charge 6: algedonic copies addressed to S5 landed in generic dispatch
# at 07d0c17 (no algedonic clause in System5.MessageHandler).
# After-state: Phase 1 dispatches both delivery shapes (consumer-shaped:
# operation "default" + type-carrying payload; Policy-shaped: operation
# "unknown") against the BOOTED witness and the app's own audit log,
# asserting on this probe's unique signal ids (exactly one
# :algedonic_signal entry per id, S3's payload keys, duplicate returns
# {:ok, :duplicate} with no second signal entry). Phase 2 stops the
# application and re-runs the exact-count legs standalone (fresh log
# dir): witness-down fails closed, three witnessed signals cross
# ReviewCycle's storm threshold at count exactly 3, a duplicate does
# not inflate it, and non-algedonic fall-through is unchanged.
# (Phase 2's arrangement is the branch test's discipline; Phase 1 is
# the boot-tree integration the test tree cannot show. The supervised
# Log/Witness cannot be swapped mid-boot — a stopped child is restarted
# by its supervisor — which is why the phases are split.)
# Run: MIX_ENV=test mix run --no-start <this file>  (built tree @2c1610b)
Application.put_env(:cybernetic, :minimal_test_mode, false)

checks = Agent.start_link(fn -> [] end) |> elem(1)

check = fn name, cond, detail ->
  Agent.update(checks, &[{name, cond} | &1])
  IO.puts("CHECK #{name}: #{if cond, do: "PASS", else: "FAIL"} — #{detail}")
end

alias Cybernetic.Audit.Log
alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor
alias Cybernetic.VSM.System5.{AlgedonicWitness, MessageHandler, PolicyIntelligence, ReviewCycle, SOPEngine}

payload = fn id, type ->
  %{"type" => type, "intensity" => 0.9, "source_system" => "s1", "signal_id" => id}
end

## ================= Phase 1: the booted tree =================
IO.puts("== Phase 1: booted tree ==")

case Application.ensure_all_started(:cybernetic) do
  {:ok, _} -> IO.puts("BOOT_OK")
  {:error, reason} -> IO.puts("BOOT_FAILED #{inspect(reason)}")
end

Process.sleep(5_000)

for name <- [RecursiveSupervisor, Cybernetic.VSM.Recursive.Registry, AlgedonicWitness] do
  pid = Process.whereis(name)
  check.("charge5: #{inspect(name)} ALIVE as boot child", is_pid(pid) and Process.alive?(pid), "whereis: #{inspect(pid)}")
end

case RecursiveSupervisor.spawn_child(%{purpose: "verify_boot_smoke"}) do
  {:ok, child_pid, child_id} ->
    listed = RecursiveSupervisor.list_children()
    reflected = Enum.any?(listed, &(&1.id == child_id and &1.alive))
    check.("charge5: boot-mode spawn smoke spawn -> alive -> listed", Process.alive?(child_pid) and reflected, "child #{child_id}")
    :ok = RecursiveSupervisor.kill_child(child_id)
    gone = RecursiveSupervisor.list_children() |> Enum.all?(&(&1.id != child_id))
    check.("charge5: boot-mode spawn smoke kill -> gone", gone, "list after kill")

  other ->
    check.("charge5: boot-mode spawn smoke spawn -> alive -> listed", false, inspect(other))
end

# Charge 6 integration legs against the booted witness + app log.
r_consumer = MessageHandler.handle_message("default", payload.("sig-boot-1", "algedonic.pain"), %{})
r_policy = MessageHandler.handle_message("unknown", payload.("sig-boot-2", "algedonic.pleasure"), %{})

check.(
  "charge6 (booted): both delivery shapes witnessed",
  r_consumer == {:ok, :recorded} and r_policy == {:ok, :recorded},
  "consumer=#{inspect(r_consumer)} policy=#{inspect(r_policy)}"
)

mine =
  Log.entries_between()
  |> Enum.filter(&(&1["payload"]["signal_id"] in ["sig-boot-1", "sig-boot-2"]))

signal_mine = Enum.filter(mine, &(&1["type"] == "algedonic_signal"))

keys_ok =
  Enum.all?(signal_mine, fn e ->
    Enum.sort(Map.keys(e["payload"])) == ["intensity", "signal_id", "signal_type", "source"]
  end)

check.(
  "charge6 (booted): exactly one :algedonic_signal per id, S3's payload keys",
  length(signal_mine) == 2 and keys_ok,
  inspect(Enum.map(signal_mine, & &1["payload"]))
)

r_dup = MessageHandler.handle_message("default", payload.("sig-boot-1", "algedonic.pain"), %{})

mine_after =
  Log.entries_between()
  |> Enum.filter(&(&1["payload"]["signal_id"] == "sig-boot-1"))

check.(
  "charge6 (booted): duplicate returns {:ok, :duplicate}, no second signal entry",
  r_dup == {:ok, :duplicate} and
    Enum.count(mine_after, &(&1["type"] == "algedonic_signal")) == 1 and
    Enum.count(mine_after, &(&1["type"] == "algedonic_duplicate")) == 1,
  "dup=#{inspect(r_dup)} entries for sig-boot-1: #{inspect(Enum.map(mine_after, & &1["type"]))}"
)

## ================= Phase 2: exact counts, standalone =================
IO.puts("\n== Phase 2: application stopped; standalone exact-count legs ==")
Application.stop(:cybernetic)
Process.sleep(1_000)

stop = fn module ->
  case Process.whereis(module) do
    nil -> :ok
    pid -> if Process.alive?(pid), do: GenServer.stop(pid)
  end
end

for m <- [Log, AlgedonicWitness, ReviewCycle, SOPEngine, PolicyIntelligence], do: stop.(m)

dir = Path.join(System.tmp_dir!(), "verify_algedonic_#{System.unique_integer([:positive])}")
File.mkdir_p!(dir)
{:ok, _} = Log.start_link(dir: dir)

entries_of = fn type -> Log.entries_between() |> Enum.filter(&(&1["type"] == type)) end

# Witness down FIRST (never started in this phase yet): fail-closed.
r_down = MessageHandler.handle_message("default", payload.("sig-down-1", "algedonic.pain"), %{})

check.(
  "charge6: witness down fails closed",
  r_down == {:error, :witness_unavailable} and entries_of.("algedonic_signal") == [],
  "return #{inspect(r_down)}"
)

{:ok, _} = AlgedonicWitness.start_link([])

results =
  for {op, id, type} <- [
        {"default", "sig-exact-1", "algedonic.pain"},
        {"unknown", "sig-exact-2", "algedonic.pleasure"},
        {"default", "sig-exact-3", "algedonic.pain"}
      ] do
    MessageHandler.handle_message(op, payload.(id, type), %{})
  end

check.(
  "charge6: three signals across both shapes recorded",
  results == [{:ok, :recorded}, {:ok, :recorded}, {:ok, :recorded}] and
    length(entries_of.("algedonic_signal")) == 3,
  inspect(results)
)

r_dup2 = MessageHandler.handle_message("default", payload.("sig-exact-1", "algedonic.pain"), %{})

check.(
  "charge6: duplicate witnessed once, signal count stays 3",
  r_dup2 == {:ok, :duplicate} and length(entries_of.("algedonic_duplicate")) == 1 and
    length(entries_of.("algedonic_signal")) == 3,
  "dup=#{inspect(r_dup2)}"
)

for m <- [SOPEngine, PolicyIntelligence] do
  if Process.whereis(m) == nil, do: {:ok, _} = m.start_link([])
end

{:ok, _} = ReviewCycle.start_link(schedule: false)

{:ok, report} =
  ReviewCycle.run_cycle(
    from: DateTime.add(DateTime.utc_now(), -3600, :second),
    to: DateTime.add(DateTime.utc_now(), 60, :second),
    storm_threshold: 3
  )

storms = Enum.filter(report.findings, &(&1.evidence.kind == "algedonic_storm"))

check.(
  "charge6: ReviewCycle storm derivation counts exactly the 3 witnessed signals",
  length(storms) == 1 and hd(storms).evidence.count == 3,
  inspect(Enum.map(storms, & &1.evidence))
)

check.(
  "charge6: non-algedonic fall-through unchanged",
  MessageHandler.handle_message("unknown", %{"type" => "something_else"}, %{}) == {:error, :unknown_operation} and
    MessageHandler.handle_message("default", %{"type" => "something_else"}, %{}) == :ok,
  "unknown op errors; default falls through"
)

File.rm_rf!(dir)

results_all = Agent.get(checks, & &1) |> Enum.reverse()
failed = Enum.filter(results_all, fn {_, ok} -> not ok end)
IO.puts("\nPROBE_RESULT: #{length(results_all) - length(failed)}/#{length(results_all)} checks pass")
if failed != [], do: IO.puts("FAILURES: #{inspect(Enum.map(failed, &elem(&1, 0)))}")
IO.puts("DONE")
