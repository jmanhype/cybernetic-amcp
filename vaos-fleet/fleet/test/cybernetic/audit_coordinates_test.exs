defmodule Cybernetic.AuditCoordinatesTest do
  @moduledoc """
  Audit coordinates: final effective mode, real tool grants
  (never observed tools), stable candidate ids, old-record
  digest compatibility. Hermetic; no network.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Coordinates
  alias Cybernetic.Audit.Log
  alias Cybernetic.FleetDigest
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.{Beliefs, Config, Improvement, ToolAccess}
  alias Cybernetic.Workloads.SDLC.{Intake, Rules}

  @moduletag timeout: 60_000
  @repo "example-owner/example-repo"

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "audit_coords_#{suffix}")
    audit = Path.join(root, "audit")
    File.mkdir_p!(audit)
    start_supervised!({Log, dir: audit, name: Log})
    start_supervised!({BeliefSet, node_id: "coords-test"})
    on_exit(fn -> File.rm_rf(root) end)
    {:ok, root: root, audit: audit}
  end

  test "effective mode: auto only enabled and unstopped; off stays off" do
    assert Coordinates.effective_mode(:auto, true, false) == "auto"
    assert Coordinates.effective_mode(:auto, false, false) == "observe"
    assert Coordinates.effective_mode(:auto, true, true) == "observe"
    assert Coordinates.effective_mode(:observe, true, false) == "observe"
    assert Coordinates.effective_mode(:off, true, false) == "off"
    assert Coordinates.effective_mode(:nonsense, true, false) == "observe"
  end

  test "grants: granted / none / unknown, backend never enumerated" do
    assert Coordinates.tool_grants(%{tool_acquisition: true}).magg_management == "granted"
    assert Coordinates.tool_grants(%{}).magg_management == "none"
    assert Coordinates.tool_grants(%{}).magg_backend == "default_ceiling_unenumerated"
    assert Coordinates.tool_grants(nil) == Coordinates.unknown_tool_grants()
    assert Coordinates.live_tool_grants("no/such-node") == Coordinates.unknown_tool_grants()
  end

  test "candidate id: deterministic, order-free, scoped, full hash, no raw value" do
    a = Coordinates.candidate_id("n1", :efficiency, :envelope, %{workers: 4, rate_limit: 9})

    assert a ==
             Coordinates.candidate_id("n1", :efficiency, :envelope, %{rate_limit: 9, workers: 4})

    assert Regex.match?(~r/\Acand:v1:[0-9a-f]{64}\z/, a)

    refute a ==
             Coordinates.candidate_id("n2", :efficiency, :envelope, %{workers: 4, rate_limit: 9})

    refute a ==
             Coordinates.candidate_id("n1", :efficiency, :envelope, %{workers: 5, rate_limit: 9})

    refute Coordinates.candidate_id("n", :effectiveness, :low_headroom, 1) ==
             Coordinates.candidate_id("n", :effectiveness, :low_headroom, 1.0)

    secret_shaped = "ghp_" <> String.duplicate("A", 30)

    id =
      Coordinates.candidate_id("n", :potentiality, :trial_subnode, %{
        segment: secret_shaped,
        budgets: %{workers: 1},
        trial_cycles: 3
      })

    refute id =~ secret_shaped

    assert Coordinates.candidate("n", :efficiency, :envelope, %{workers: 1}).parent_candidate_id ==
             "unknown"
  end

  test "tool records: observed tool separate from grants; refused and unknown explicit" do
    invoker = fn _n, _p, _c -> {:ok, %{}} end

    assert {:ok, _} =
             ToolAccess.invoke("node/a", "magg_echo_echo", %{}, envelope: %{}, invoker: invoker)

    assert {:error, _} =
             ToolAccess.invoke("node/a", "magg_magg_add_server", %{},
               envelope: %{},
               invoker: invoker
             )

    assert {:error, :envelope_unavailable} = ToolAccess.invoke("node/gone", "magg_echo_echo", %{})
    AuditWait.await_counts!(%{"tool_invocation" => 1, "tool_invocation_refused" => 2})

    by = fn type, node ->
      Log.entries_between()
      |> Enum.filter(&(&1["type"] == type and &1["payload"]["node_id"] == node))
      |> Enum.map(& &1["payload"])
    end

    assert [call] = by.("tool_invocation", "node/a")
    assert call["tool"] == "magg_echo_echo"
    assert call["tool_grants"]["magg_management"] == "none"
    refute inspect(call["tool_grants"]) =~ "magg_echo"
    assert [refused] = by.("tool_invocation_refused", "node/a")
    assert refused["tool_grants"]["magg_management"] == "none"
    assert [gone] = by.("tool_invocation_refused", "node/gone")

    assert gone["tool_grants"] == %{
             "magg_backend" => "unknown",
             "magg_management" => "unknown",
             "non_magg" => "unknown"
           }
  end

  defp hinted(number) do
    %{
      "action" => "opened",
      "sender" => %{"login" => "example-owner", "type" => "User"},
      "repository" => %{"full_name" => @repo},
      "issue" => %{
        "number" => number,
        "title" => "Fix",
        "body" =>
          "Fix.\n<!-- s1-proof\nwork: coder\nscope_paths: src/\nacceptance_commands: true\n-->",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "example-owner"}
      }
    }
  end

  defp disposition(modes, number) do
    {:ok, rules} = Rules.load()

    config = %Config{
      node_id: "sdlc/coords",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:#{@repo}",
      worker_kinds: [:triage, :reviewer, :tester, :coder],
      target: %{repo: @repo}
    }

    {:ok, trigger} = Intake.trigger_from_event("issues", hinted(number))

    {:ok, d} =
      Intake.process_trigger(trigger, %{
        configs: [config],
        rules: rules,
        modes: modes,
        producing_repos: [@repo]
      })

    d
  end

  test "dispositions: observe, clamped auto, and off carry final modes and unknown grants unspawned" do
    d = disposition(%{}, 1)
    assert {d.accept_mode, d.effective_mode} == {"observe", "observe"}
    assert d.tool_grants == Coordinates.unknown_tool_grants()

    d = disposition(%{{@repo, :coder} => :auto}, 2)
    assert {d.accept_mode, d.effective_mode} == {"auto", "observe"}

    d = disposition(%{{@repo, :coder} => :off}, 3)
    assert {d.disposition, d.accept_mode, d.effective_mode} == {"ignored_filtered", "off", "off"}
  end

  test "old persisted window derives its candidate id; lost change is unknown" do
    config = %Config{
      node_id: "imp/coords",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "coords",
      target: %{}
    }

    window = %{
      id: "imp/coords/imp-1",
      type: :effectiveness,
      key: :history_window,
      change: 6,
      before_image: %{},
      after_image: %{},
      applied_cycle: 1,
      applied_seq: 1
    }

    :ok =
      Beliefs.put_ns(Beliefs.namespace(config), "improvement:windows", %{
        windows: [window],
        counter: 1,
        refused: [],
        applied: [],
        cooldowns: %{}
      })

    assert :ok = Improvement.close_persisted_windows(config, "imp/coords")
    AuditWait.await_counts!(%{"improvement_unscored" => 1})

    assert [entry] =
             Enum.filter(Log.entries_between(), &(&1["type"] == "improvement_unscored"))

    assert entry["payload"]["candidate_id"] ==
             Coordinates.candidate_id("imp/coords", :effectiveness, :history_window, 6)

    assert entry["payload"]["parent_candidate_id"] == "unknown"
  end

  test "digest: new coordinates pass by value, old records stay nil, hostile values dropped",
       %{root: root} do
    audit = Path.join(root, "digest-audit")
    File.mkdir_p!(audit)
    cand = Coordinates.candidate_id("n1", :effectiveness, :history_window, 6)
    secret = "ghp_" <> String.duplicate("B", 30)

    grants = %{
      "magg_backend" => "default_ceiling_unenumerated",
      "magg_management" => "none",
      "non_magg" => "outside_tool_access_gate"
    }

    entries = [
      {1, "sdlc_cycle",
       %{
         "node_id" => "n1",
         "cycle" => 1,
         "accept_modes" => %{
           "coder" => %{"configured" => "auto", "effective" => "observe"},
           "evil" => %{"configured" => secret}
         },
         "admission_enabled" => false,
         "tool_grants" => grants
       }},
      {2, "sdlc_cycle", %{"node_id" => "n1", "cycle" => 2}},
      {3, "s1_task_accepted",
       %{
         "node_id" => "n1",
         "item_id" => "i1",
         "kind" => "coder",
         "accept_mode" => "auto",
         "effective_mode" => "auto",
         "tool_grants" => Map.put(grants, "magg_management", secret)
       }},
      {4, "improvement_applied",
       %{
         "child_id" => "n1",
         "improvement_id" => "n1/imp-1",
         "candidate_id" => cand,
         "parent_candidate_id" => "unknown",
         "type" => "effectiveness",
         "key" => "history_window",
         "cycle" => 1,
         "tool_grants" => grants,
         "change" => secret
       }},
      {5, "improvement_scored",
       %{
         "child_id" => "n1",
         "candidate_id" => secret,
         "parent_candidate_id" => "unknown",
         "verdict" => "kept"
       }}
    ]

    lines =
      Enum.map(entries, fn {seq, type, payload} ->
        Jason.encode!(%{
          "seq" => seq,
          "ts" => "2026-12-10T10:00:00Z",
          "type" => type,
          "payload" => payload,
          "prev_hash" => "x",
          "hash" => "y"
        })
      end)

    File.write!(Path.join(audit, "audit-2026-12-10.jsonl"), Enum.join(lines, "\n") <> "\n")

    assert {:ok, %{digest: d, markdown: md, json: json}} =
             FleetDigest.generate(audit_dir: audit, digest_dir: Path.join(root, "out"))

    assert [new, old] = d["activity"]["cycles"]["rows"]

    assert new["accept_modes"] == %{
             "coder" => %{"configured" => "auto", "effective" => "observe"}
           }

    assert new["admission_enabled"] == false
    assert old["accept_modes"] == nil and old["tool_grants"] == nil
    assert [accepted] = d["activity"]["admissions"]["rows"]
    assert accepted["effective_mode"] == "auto"
    assert accepted["tool_grants"]["magg_management"] == "unknown"
    assert [applied, scored] = d["activity"]["improvements"]["rows"]
    assert applied["candidate_id"] == cand and applied["parent_candidate_id"] == "unknown"
    assert scored["candidate_id"] == nil
    refute File.read!(md) =~ secret
    refute File.read!(json) =~ secret
  end
end
