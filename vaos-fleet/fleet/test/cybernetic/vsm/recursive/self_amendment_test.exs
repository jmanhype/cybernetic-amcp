defmodule Cybernetic.VSM.Recursive.SelfAmendmentTest do
  @moduledoc """
  Pedram-route redesign, step 1: self-amendment inside the
  cohesion ceiling (`docs/PEDRAM-ROUTE-SPEC.md` §3.1, §4.2).

  The founding grant may carry a `cohesion_ceiling`: the
  frame inside which a child's own S5 may widen its own
  envelope on its own authority, through the same amendment
  machinery the parent path uses (`self_scale_child/2` →
  ChildS5 self-amendment → bounds pushed to ChildS3, acked,
  in force). The level above sets the ceiling at founding
  and only the level above can change it. A grant WITHOUT
  the field defaults to zero self-widening room: the child's
  envelope at founding IS its ceiling, so every legacy child
  behaves bit-for-bit as before — its amendment asks stay on
  the bargain path (`scale_child/2`), which never consults
  the cohesion ceiling.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Recursive.ChildS5
  alias Cybernetic.VSM.Recursive.Supervisor

  @moduletag timeout: 120_000

  setup do
    # The suffix must be unique across VM invocations, not
    # just within one: :erlang.unique_integer restarts per
    # VM, and a leftover audit dir from an earlier run would
    # be recovered by the fresh log, poisoning its entries.
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "self_amendment_test_#{suffix}")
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

  defp entries_for(type, child_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["child_id"] == child_id
    end)
  end

  defp envelope_of(child_id) do
    child_id |> Supervisor.whereis(:s5) |> ChildS5.metrics() |> Map.fetch!(:envelope)
  end

  test "(a) a legacy grant without a cohesion ceiling refuses self-widening" do
    assert {:ok, _pid, "self-a"} =
             Supervisor.spawn_child(%{purpose: "self", id: "self-a"}, %{workers: 3})

    assert {:error, :amendment_refused, :exceeds_cohesion_ceiling} =
             Supervisor.self_scale_child("self-a", %{workers: 5})

    # The envelope is unchanged, in S5 and in force in S3.
    assert envelope_of("self-a").workers == 3
    assert Supervisor.get_child_metrics("self-a").worker_bound == 3

    # The refusal is recorded with the ceiling it was
    # checked against — for a legacy grant, the founding
    # envelope itself.
    assert [refusal] = entries_for(:amendment_refused, "self-a")
    assert refusal["payload"]["reason"] == "exceeds_cohesion_ceiling"
    assert refusal["payload"]["cohesion_ceiling"]["workers"] == 3

    assert :ok = Supervisor.kill_child("self-a")
  end

  test "(b) a ceiling-carrying child widens itself within the ceiling, in force, recorded" do
    assert {:ok, _pid, "self-b"} =
             Supervisor.spawn_child(
               %{purpose: "self", id: "self-b", cohesion_ceiling: %{workers: 8}},
               %{workers: 3}
             )

    # No parent, no settler: the child's own S5 decides
    # through the self-amendment seam.
    assert {:ok, envelope} =
             Supervisor.self_scale_child("self-b", %{workers: 6}, %{cycle: 4})

    assert envelope.workers == 6

    # The amendment landed in ChildS3 and is in force.
    assert envelope_of("self-b").workers == 6
    assert Supervisor.get_child_metrics("self-b").worker_bound == 6

    # The audit record carries before/after and the ceiling.
    assert [adopted] = entries_for(:self_amendment_adopted, "self-b")
    assert adopted["payload"]["envelope"]["workers"] == 6
    assert adopted["payload"]["previous_envelope"]["workers"] == 3
    assert adopted["payload"]["cohesion_ceiling"]["workers"] == 8
    assert adopted["payload"]["cycle"] == 4

    assert :ok = Supervisor.kill_child("self-b")
  end

  test "(c) widening beyond the ceiling is refused, recorded, and changes nothing" do
    assert {:ok, _pid, "self-c"} =
             Supervisor.spawn_child(
               %{purpose: "self", id: "self-c", cohesion_ceiling: %{workers: 8}},
               %{workers: 3}
             )

    # 9 is inside the constitutional ceiling (100) — only
    # the cohesion ceiling refuses this ask.
    assert {:error, :amendment_refused, :exceeds_cohesion_ceiling} =
             Supervisor.self_scale_child("self-c", %{workers: 9})

    assert envelope_of("self-c").workers == 3
    assert Supervisor.get_child_metrics("self-c").worker_bound == 3

    assert [refusal] = entries_for(:amendment_refused, "self-c")
    assert refusal["payload"]["reason"] == "exceeds_cohesion_ceiling"
    assert refusal["payload"]["cohesion_ceiling"]["workers"] == 8
    assert entries_for(:self_amendment_adopted, "self-c") == []

    assert :ok = Supervisor.kill_child("self-c")
  end

  test "(e) purpose and bound policies are not self-amendable" do
    assert {:ok, _pid, "self-e"} =
             Supervisor.spawn_child(
               %{
                 purpose: "self",
                 id: "self-e",
                 policies: ["bound-policy"],
                 cohesion_ceiling: %{workers: 8}
               },
               %{workers: 3}
             )

    assert {:error, :amendment_refused, :invalid_bounds} =
             Supervisor.self_scale_child("self-e", %{purpose: "another purpose"})

    assert {:error, :amendment_refused, :invalid_bounds} =
             Supervisor.self_scale_child("self-e", %{policies: ["other-policy"]})

    # A mixed ask is refused whole — the widening half does
    # not slip through beside the forbidden half.
    assert {:error, :amendment_refused, :invalid_bounds} =
             Supervisor.self_scale_child("self-e", %{workers: 6, purpose: "another purpose"})

    s5 = Supervisor.whereis("self-e", :s5)
    metrics = ChildS5.metrics(s5)
    assert metrics.purpose == "self"
    assert metrics.policies == ["bound-policy"]
    assert metrics.envelope.workers == 3

    assert :ok = Supervisor.kill_child("self-e")
  end

  test "the ceiling binds self-amendment only: the parent path still widens past it" do
    assert {:ok, _pid, "self-f"} =
             Supervisor.spawn_child(
               %{purpose: "self", id: "self-f", cohesion_ceiling: %{workers: 8}},
               %{workers: 3}
             )

    # The level above is not framed by the ceiling it set:
    # scale_child/2 never consults it.
    assert {:ok, envelope} = Supervisor.scale_child("self-f", %{workers: 9})
    assert envelope.workers == 9
    assert Supervisor.get_child_metrics("self-f").worker_bound == 9

    assert :ok = Supervisor.kill_child("self-f")
  end

  test "kind widening is self-amendable only inside the grant's cohesion kinds" do
    assert {:ok, _pid, "self-g"} =
             Supervisor.spawn_child(%{
               purpose: "self",
               id: "self-g",
               worker_kinds: [:triage],
               cohesion_kinds: [:triage, :reviewer]
             })

    assert {:ok, envelope} =
             Supervisor.self_scale_child("self-g", %{worker_kinds: [:triage, :reviewer]})

    assert envelope.worker_kinds == [:triage, :reviewer]

    assert {:error, :amendment_refused, :exceeds_cohesion_ceiling} =
             Supervisor.self_scale_child("self-g", %{worker_kinds: [:triage, :coder]})

    assert envelope_of("self-g").worker_kinds == [:triage, :reviewer]

    assert :ok = Supervisor.kill_child("self-g")
  end

  test "without cohesion kinds in the grant, the kind allowance is fixed for self-amendment" do
    assert {:ok, _pid, "self-h"} =
             Supervisor.spawn_child(%{
               purpose: "self",
               id: "self-h",
               worker_kinds: [:triage]
             })

    assert {:error, :amendment_refused, :exceeds_cohesion_ceiling} =
             Supervisor.self_scale_child("self-h", %{worker_kinds: [:triage, :reviewer]})

    assert envelope_of("self-h").worker_kinds == [:triage]

    assert :ok = Supervisor.kill_child("self-h")
  end

  test "the self path keeps the amendment discipline: below current usage is refused" do
    assert {:ok, _pid, "self-i"} =
             Supervisor.spawn_child(
               %{
                 purpose: "self",
                 id: "self-i",
                 # Parked: a real sample would overwrite the
                 # planted 500 MB usage below, so no cadence
                 # may fire inside this test, however long
                 # it is scheduled out.
                 governor_check_interval_ms: 3_600_000,
                 cohesion_ceiling: %{memory_mb: 1024}
               },
               %{memory_mb: 512}
             )

    s5 = Supervisor.whereis("self-i", :s5)
    ChildS5.usage_sample(s5, 500.0)
    # Flush the cast with a synchronous read.
    _ = ChildS5.metrics(s5)

    assert {:error, :amendment_refused, :below_current_usage} =
             Supervisor.self_scale_child("self-i", %{memory_mb: 100})

    assert envelope_of("self-i").memory_mb == 512

    assert :ok = Supervisor.kill_child("self-i")
  end

  test "grant validation refuses a malformed cohesion ceiling" do
    base = %{purpose: "self", limits: %{workers: 3, rate_limit: 100, memory_mb: 256}}

    assert :ok = ChildS5.validate_grant(base)
    assert :ok = ChildS5.validate_grant(Map.put(base, :cohesion_ceiling, %{workers: 8}))

    # A ceiling below the founding grant is incoherent.
    assert {:error, :invalid_cohesion_ceiling} =
             ChildS5.validate_grant(Map.put(base, :cohesion_ceiling, %{workers: 2}))

    # The ceiling may not exceed the constitution either.
    assert {:error, :invalid_cohesion_ceiling} =
             ChildS5.validate_grant(Map.put(base, :cohesion_ceiling, %{workers: 101}))

    assert {:error, :invalid_cohesion_ceiling} =
             ChildS5.validate_grant(Map.put(base, :cohesion_ceiling, %{bogus: 5}))

    assert {:error, :invalid_cohesion_ceiling} =
             ChildS5.validate_grant(Map.put(base, :cohesion_ceiling, %{workers: "8"}))

    assert {:error, :invalid_cohesion_ceiling} =
             ChildS5.validate_grant(Map.put(base, :cohesion_ceiling, "wide"))

    # The refusal surfaces at spawn, through the grant path.
    assert {:error, :grant_refused, :invalid_cohesion_ceiling} =
             Supervisor.spawn_child(%{
               purpose: "self",
               cohesion_ceiling: %{workers: 2}
             })
  end

  test "grant validation refuses cohesion kinds that do not cover the founding allowance" do
    base = %{
      purpose: "self",
      limits: %{workers: 3, rate_limit: 100, memory_mb: 256},
      worker_kinds: [:triage]
    }

    assert :ok =
             ChildS5.validate_grant(Map.put(base, :cohesion_kinds, [:triage, :reviewer]))

    assert {:error, :invalid_cohesion_kinds} =
             ChildS5.validate_grant(Map.put(base, :cohesion_kinds, [:reviewer]))

    assert {:error, :invalid_cohesion_kinds} =
             ChildS5.validate_grant(Map.put(base, :cohesion_kinds, [:triage, :bogus]))
  end

  test "node config carries the cohesion frame through to the spec" do
    alias Cybernetic.VSM.Node.Config

    base = %{
      node_id: "sdlc/self",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:self"
    }

    assert {:ok, config} =
             Config.validate(
               struct!(
                 Config,
                 base
                 |> Map.put(:cohesion_ceiling, %{workers: 8})
                 |> Map.put(:cohesion_kinds, [:triage, :reviewer])
               )
             )

    spec = Config.to_spec(config)
    assert spec.cohesion_ceiling == %{workers: 8}
    assert spec.cohesion_kinds == [:triage, :reviewer]

    assert {:error, {:invalid_config, :invalid_cohesion_kinds}} =
             Config.validate(struct!(Config, Map.put(base, :cohesion_kinds, [:deployer])))

    assert {:ok, unset} = Config.validate(struct!(Config, base))
    assert Config.to_spec(unset).cohesion_ceiling == nil
    assert Config.to_spec(unset).cohesion_kinds == nil
  end
end
