defmodule Cybernetic.Workloads.SDLCSelfAmendmentTest do
  @moduledoc """
  Pedram-route redesign, step 1: the dead seam wired
  (`docs/PEDRAM-ROUTE-SPEC.md` §4.2).

  When ChildS3's settlement concludes `:request_amendment`,
  the workload routes the ask by the child's cohesion
  frame: a child whose grant carries self-widening room
  for the concluded amendment executes it through the
  self-amendment seam — its own S5 decides, the bounds land
  in ChildS3, in force — and a child without room keeps the
  exact legacy behavior (the `:s4_amendment_proposal`
  record and the algedonic signal on the parent path).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 120_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_self_amendment_test_#{suffix}")

    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    :ok
  end

  defp scripted_feed(snapshots) do
    {:ok, agent} = Agent.start_link(fn -> snapshots end)

    fn ->
      Agent.get_and_update(agent, fn
        [last] -> {{:ok, last}, [last]}
        [head | tail] -> {{:ok, head}, tail}
      end)
    end
  end

  # Rising demand: the workload's own snapshot and ChildS4's
  # scan each draw one entry per cycle, so each cycle's
  # demand appears twice. Cycle 1 observes demand 1 (hold);
  # cycle 2 observes demand 5, and ChildS4's trend over
  # [1, 5] predicts 9 — beyond the founding workers bound
  # of 3, so the forecast asks for %{workers: 9}.
  defp rising_feed do
    snap = fn demand ->
      %{
        demand: demand,
        quota_headroom: 0.9,
        items: [
          CycleGate.hint(%{id: "issue-#{demand}", kind: :issue, number: demand, labels: []})
        ]
      }
    end

    scripted_feed([snap.(1), snap.(1), snap.(5), snap.(5)])
  end

  defp child_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["child_id"] == node_id
    end)
  end

  defp envelope_of(node_id) do
    node_id |> Supervisor.whereis(:s5) |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  test "(d) a ceiling-carrying node's settled amendment need executes through its own S5" do
    config = %Config{
      node_id: "sdlc/self-amend",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:self-amend",
      s3_budgets: %{workers: 3},
      cohesion_ceiling: %{workers: 12},
      target: %{repo: "test/sandbox", feed: rising_feed()}
    }

    assert {:ok, _pid, "sdlc/self-amend"} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    workload = NodeSupervisor.whereis("sdlc/self-amend", :workload)

    assert {:ok, first} = SDLC.run_cycle(workload)
    assert first.settlement == {:settled, :hold}
    assert envelope_of("sdlc/self-amend").workers == 3

    assert {:ok, second} = SDLC.run_cycle(workload)
    assert second.settlement == {:settled, :amendment_proposed}

    # The dead seam is alive: the ask was decided inside the
    # unit and the widened bound is in force in ChildS3.
    assert envelope_of("sdlc/self-amend").workers == 9
    assert Supervisor.get_child_metrics("sdlc/self-amend").worker_bound == 9

    assert [adopted] = child_entries(:self_amendment_adopted, "sdlc/self-amend")
    assert adopted["payload"]["envelope"]["workers"] == 9
    assert adopted["payload"]["previous_envelope"]["workers"] == 3
    assert adopted["payload"]["cohesion_ceiling"]["workers"] == 12
    assert adopted["payload"]["cycle"] == 2

    # Nothing went to the parent path: no proposal record.
    assert child_entries(:s4_amendment_proposal, "sdlc/self-amend") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/self-amend")
  end

  test "(d) a node without self-widening room keeps the legacy proposal path, bit for bit" do
    config = %Config{
      node_id: "sdlc/legacy-amend",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:legacy-amend",
      s3_budgets: %{workers: 3},
      target: %{repo: "test/sandbox", feed: rising_feed()}
    }

    assert {:ok, _pid, "sdlc/legacy-amend"} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    workload = NodeSupervisor.whereis("sdlc/legacy-amend", :workload)

    assert {:ok, first} = SDLC.run_cycle(workload)
    assert first.settlement == {:settled, :hold}

    assert {:ok, second} = SDLC.run_cycle(workload)
    assert second.settlement == {:settled, :amendment_proposed}

    # The ask was recorded on the parent path and nothing
    # executed: the envelope is exactly as founded.
    assert envelope_of("sdlc/legacy-amend").workers == 3
    assert Supervisor.get_child_metrics("sdlc/legacy-amend").worker_bound == 3

    assert [proposal] = child_entries(:s4_amendment_proposal, "sdlc/legacy-amend")
    assert proposal["payload"]["amendment"]["workers"] == 9
    assert child_entries(:self_amendment_adopted, "sdlc/legacy-amend") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/legacy-amend")
  end
end
