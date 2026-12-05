defmodule Cybernetic.VSM.Node.WorkerKindsTest do
  @moduledoc """
  Producing-S1 build, step 1: worker-kind dispatch through
  the governance seam. The kind allowance lives in the
  ChildS5 envelope (carried in the grant's `worker_kinds`);
  ChildS3's admission snapshot carries the offered kind and
  ChildS5 authorizes it like any other envelope bound.
  Widening the allowance flows through the existing
  amendment path (`scale_child/2`); narrowing it is a
  `tighten/2`. A grant with no allowance keeps the exact
  legacy behavior — admission is kind-blind.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Recursive.ChildS3
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor

  @moduletag timeout: 120_000

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "worker_kinds_test_#{suffix}")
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
    :ok
  end

  test "a kind in the allowance is admitted; a kind outside it is denied by the envelope" do
    assert {:ok, _pid, "kinds-a"} =
             Supervisor.spawn_child(%{
               purpose: "kinds",
               id: "kinds-a",
               worker_kinds: [:triage]
             })

    s3 = Supervisor.whereis("kinds-a", :s3)

    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :triage)
    assert {:deny, :envelope, :worker_kind} = ChildS3.admit(s3, fn -> :ok end, :coder)
    assert {:deny, :envelope, :worker_kind} = ChildS3.admit(s3, fn -> :ok end, :reviewer)

    # Fail-closed: with an allowance in force, unkinded work
    # is not a bypass around it.
    assert {:deny, :envelope, :worker_kind} = ChildS3.admit(s3, fn -> :ok end)

    assert :ok = Supervisor.kill_child("kinds-a")
  end

  test "the allowance is visible in the child's envelope" do
    assert {:ok, _pid, "kinds-b"} =
             Supervisor.spawn_child(%{
               purpose: "kinds",
               id: "kinds-b",
               worker_kinds: [:triage, :tester]
             })

    s5 = Supervisor.whereis("kinds-b", :s5)
    metrics = ChildS5.metrics(s5)
    assert metrics.envelope.worker_kinds == [:triage, :tester]
    assert metrics.envelope.workers == 10

    assert :ok = Supervisor.kill_child("kinds-b")
  end

  test "widening the allowance flows through the amendment path and takes force" do
    assert {:ok, _pid, "kinds-c"} =
             Supervisor.spawn_child(%{
               purpose: "kinds",
               id: "kinds-c",
               worker_kinds: [:triage]
             })

    s3 = Supervisor.whereis("kinds-c", :s3)
    assert {:deny, :envelope, :worker_kind} = ChildS3.admit(s3, fn -> :ok end, :reviewer)

    assert {:ok, envelope} =
             Supervisor.scale_child("kinds-c", %{worker_kinds: [:triage, :reviewer]})

    assert envelope.worker_kinds == [:triage, :reviewer]
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :reviewer)

    assert :ok = Supervisor.kill_child("kinds-c")
  end

  test "the child may narrow its own allowance by tightening, never widen it" do
    assert {:ok, _pid, "kinds-d"} =
             Supervisor.spawn_child(%{
               purpose: "kinds",
               id: "kinds-d",
               worker_kinds: [:triage, :reviewer]
             })

    s5 = Supervisor.whereis("kinds-d", :s5)

    assert {:error, :amendment_refused, :would_widen} =
             ChildS5.tighten(s5, %{worker_kinds: [:triage, :coder]})

    assert {:ok, envelope} = ChildS5.tighten(s5, %{worker_kinds: [:triage]})
    assert envelope.worker_kinds == [:triage]

    s3 = Supervisor.whereis("kinds-d", :s3)
    assert {:deny, :envelope, :worker_kind} = ChildS3.admit(s3, fn -> :ok end, :reviewer)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :triage)

    assert :ok = Supervisor.kill_child("kinds-d")
  end

  test "an invalid allowance refuses the grant at both layers" do
    assert {:error, :grant_refused, :invalid_worker_kinds} =
             Supervisor.spawn_child(%{purpose: "kinds", worker_kinds: [:bogus]})

    assert {:error, :grant_refused, :invalid_worker_kinds} =
             Supervisor.spawn_child(%{purpose: "kinds", worker_kinds: []})

    assert {:error, :grant_refused, :invalid_worker_kinds} =
             Supervisor.spawn_child(%{purpose: "kinds", worker_kinds: "triage"})
  end

  test "a grant with no allowance keeps legacy kind-blind admission" do
    assert {:ok, _pid, "kinds-e"} = Supervisor.spawn_child(%{purpose: "legacy", id: "kinds-e"})

    s3 = Supervisor.whereis("kinds-e", :s3)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end)
    assert {:ok, _task} = ChildS3.admit(s3, fn -> :ok end, :coder)

    s5 = Supervisor.whereis("kinds-e", :s5)
    refute Map.has_key?(ChildS5.metrics(s5).envelope, :worker_kinds)

    assert :ok = Supervisor.kill_child("kinds-e")
  end

  test "node config carries the allowance and refuses an invalid one" do
    alias Cybernetic.VSM.Node.Config

    base = %{
      node_id: "sdlc/kinds",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:kinds"
    }

    assert {:ok, config} =
             Config.validate(struct!(Config, Map.put(base, :worker_kinds, [:triage])))

    assert Config.to_spec(config).worker_kinds == [:triage]

    assert {:error, {:invalid_config, :invalid_worker_kinds}} =
             Config.validate(struct!(Config, Map.put(base, :worker_kinds, [:deployer])))

    assert {:ok, unset} = Config.validate(struct!(Config, base))
    assert Config.to_spec(unset).worker_kinds == nil
  end
end
