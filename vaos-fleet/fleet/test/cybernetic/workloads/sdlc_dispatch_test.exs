defmodule Cybernetic.Workloads.SDLCDispatchTest do
  @moduledoc """
  Producing-S1 build, step 1: the SDLC workload dispatches
  each queue item to a worker kind under a per-task mandate.
  Triage is the `:triage` worker kind — same classification,
  same `:sdlc_triage` record as before — but admission now
  carries the kind, so the node's ChildS5 kind allowance
  governs what the node may run: a node whose envelope does
  not allow `:triage` admits nothing, and every dispatch
  outcome (accepted or denied) is audit-recorded with its
  mandate.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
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
    dir = Path.join(System.tmp_dir!(), "sdlc_dispatch_test_#{suffix}")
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

    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({Cybernetic.Intelligence.CRDT.BeliefSet, node_id: "dispatch-test"})
    :ok
  end

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  defp items do
    [
      %{id: "issue-1", kind: :issue, number: 1, age_days: 5, labels: ["bug"]},
      %{id: "pr-2", kind: :pr, number: 2, age_days: 2, labels: []}
    ]
  end

  defp spawn_sdlc(node_id, worker_kinds) do
    spawn_sdlc(node_id, worker_kinds, items(), %{})
  end

  defp spawn_sdlc(node_id, worker_kinds, feed_items, target_extra) do
    snapshot = %{
      demand: length(feed_items),
      quota_headroom: 0.9,
      items: CycleGate.hints(feed_items)
    }

    target =
      Map.merge(
        %{repo: "test/sandbox", feed: fn -> {:ok, snapshot} end},
        target_extra
      )

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: worker_kinds,
      target: target
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  test "with :triage allowed, the cycle dispatches under mandates and triage is unchanged" do
    workload = spawn_sdlc("sdlc/dispatch-ok", [:triage])

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 2
    assert report.denied == 0

    accepted = audit_entries(:s1_task_accepted, "sdlc/dispatch-ok")
    assert length(accepted) == 2

    for entry <- accepted do
      assert entry["payload"]["kind"] == "triage"
      assert entry["payload"]["mandate"]["node_id"] == "sdlc/dispatch-ok"
      assert entry["payload"]["mandate"]["budget"]["max_turns"] == 40
    end

    assert length(audit_entries(:sdlc_triage, "sdlc/dispatch-ok")) == 2
    assert audit_entries(:s1_task_denied, "sdlc/dispatch-ok") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-ok")
  end

  test "without :triage in the allowance, the cycle admits nothing and records the denials" do
    workload = spawn_sdlc("sdlc/dispatch-denied", [:reviewer])

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 0
    assert report.denied == 2

    denied = audit_entries(:s1_task_denied, "sdlc/dispatch-denied")
    assert length(denied) == 2

    for entry <- denied do
      assert entry["payload"]["kind"] == "triage"
      assert entry["payload"]["denial"] =~ "worker_kind"
    end

    assert audit_entries(:sdlc_triage, "sdlc/dispatch-denied") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-denied")
  end

  test "an item with a :work hint is dispatched to that kind under its mandate (step 2)" do
    feed_items = [
      %{id: "issue-1", kind: :issue, number: 1, age_days: 5, labels: ["bug"]},
      %{
        id: "pr-9",
        kind: :pr,
        number: 9,
        age_days: 1,
        labels: [],
        work: :reviewer,
        title: "Add the thing",
        body: "Does the thing.",
        diff: "+thing"
      }
    ]

    llm = fn _prompt -> {:ok, "VERDICT: approve\nLooks right."} end

    workload =
      spawn_sdlc("sdlc/dispatch-kinds", [:triage, :reviewer], feed_items, %{llm: llm})

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 2
    assert report.denied == 0

    reviews = audit_entries(:s1_review, "sdlc/dispatch-kinds")
    assert length(reviews) == 1
    assert hd(reviews)["payload"]["verdict"] == "approve"
    assert hd(reviews)["payload"]["item_id"] == "pr-9"

    accepted_kinds =
      audit_entries(:s1_task_accepted, "sdlc/dispatch-kinds")
      |> Enum.map(& &1["payload"]["kind"])
      |> Enum.sort()

    assert accepted_kinds == ["reviewer", "triage"]

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-kinds")
  end

  test "a :work hint for a kind outside the allowance is denied at dispatch (step 2)" do
    feed_items = [
      %{id: "issue-1", kind: :issue, number: 1, age_days: 5, labels: ["bug"]},
      %{
        id: "issue-2",
        kind: :issue,
        number: 2,
        age_days: 1,
        labels: [],
        work: :tester,
        acceptance: %{tests: ["true"], commands: []}
      }
    ]

    workload = spawn_sdlc("sdlc/dispatch-kind-denied", [:triage], feed_items, %{})

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1
    assert report.denied == 1

    denied = audit_entries(:s1_task_denied, "sdlc/dispatch-kind-denied")
    assert length(denied) == 1
    assert hd(denied)["payload"]["kind"] == "tester"
    assert hd(denied)["payload"]["denial"] =~ "worker_kind"

    assert audit_entries(:s1_test_run, "sdlc/dispatch-kind-denied") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-kind-denied")
  end

  # -- step 3: coder dispatch + the gate step --------------

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp fixture_repo do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "sdlc_dispatch_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")
    File.write!(Path.join(repo, "test/check_test.sh"), "true\n")
    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    repo
  end

  defp make_patch(repo, edits) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    copy = Path.join(System.tmp_dir!(), "sdlc_dispatch_patch_#{suffix}")
    {:ok, _} = File.cp_r(repo, copy)

    for {path, content} <- edits do
      full = Path.join(copy, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, content)
    end

    git!(copy, ["add", "-A"])
    {patch, 0} = System.cmd("git", ["diff", "--cached"], cd: copy, stderr_to_stdout: true)
    File.rm_rf(copy)
    patch
  end

  defp coder_item do
    %{
      id: "issue-1",
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: ["bug"],
      work: :coder,
      title: "Fix the answer",
      body: "answer.txt must say fixed.",
      reproduction: "grep -q fixed answer.txt",
      acceptance: %{tests: ["true"], commands: ["true"]},
      scope: %{paths: ["answer.txt", "test/"], max_files: nil}
    }
  end

  test "a coder item's clean patch is gated verified by the workload (step 3)" do
    repo = fixture_repo()
    patch = make_patch(repo, [{"answer.txt", "fixed\n"}])

    executor = fn _mandate, _job ->
      {:ok, %{patch: patch, files_changed: ["answer.txt"], turns: 1, status: :complete}}
    end

    workload =
      spawn_sdlc("sdlc/dispatch-coder", [:coder], [coder_item()], %{
        executor: executor,
        repo_path: repo,
        runner: &Cybernetic.TestSupport.HostShellRunner.run/2
      })

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1
    assert report.denied == 0

    assert length(audit_entries(:s1_patch_proposed, "sdlc/dispatch-coder")) == 1

    gated = audit_entries(:s1_patch_gated, "sdlc/dispatch-coder")
    assert length(gated) == 1
    assert hd(gated)["payload"]["status"] == "verified"
    assert hd(gated)["payload"]["gates"]["reproduction"] == "pass"

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-coder")
  end

  test "a coder patch touching a test file is machine-checked: a clean edit verifies (step 3)" do
    # Re-pinned at the B4 wiring (2026-12-28): this
    # patch was blanket-flagged human_required before
    # gate 4 consulted the machine hygiene check
    # (UNI-dwaz). The test-file edit removes no
    # assertion line and disables nothing, so the
    # machine certifies it and the workload gates the
    # patch verified (Jay's ruling: machine hygiene
    # proven). The held case is the companion test
    # below.
    repo = fixture_repo()

    patch =
      make_patch(repo, [
        {"answer.txt", "fixed\n"},
        {"test/check_test.sh", "exit 0\n"}
      ])

    executor = fn _mandate, _job ->
      {:ok,
       %{
         patch: patch,
         files_changed: ["answer.txt", "test/check_test.sh"],
         turns: 1,
         status: :complete
       }}
    end

    workload =
      spawn_sdlc("sdlc/dispatch-coder-flag", [:coder], [coder_item()], %{
        executor: executor,
        repo_path: repo,
        runner: &Cybernetic.TestSupport.HostShellRunner.run/2
      })

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    gated = audit_entries(:s1_patch_gated, "sdlc/dispatch-coder-flag")
    assert length(gated) == 1
    assert hd(gated)["payload"]["status"] == "verified"
    assert hd(gated)["payload"]["gates"]["hygiene"] == "pass"

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-coder-flag")
  end

  test "a coder patch whose test file disables a test is gated human_required (step 3)" do
    repo = fixture_repo()

    extra_test = """
    defmodule ExtraTest do
      use ExUnit.Case

      @tag :skip
      test "x" do
        assert true
      end
    end
    """

    patch =
      make_patch(repo, [
        {"answer.txt", "fixed\n"},
        {"test/extra_test.exs", extra_test}
      ])

    executor = fn _mandate, _job ->
      {:ok,
       %{
         patch: patch,
         files_changed: ["answer.txt", "test/extra_test.exs"],
         turns: 1,
         status: :complete
       }}
    end

    workload =
      spawn_sdlc("sdlc/dispatch-coder-hold", [:coder], [coder_item()], %{
        executor: executor,
        repo_path: repo,
        runner: &Cybernetic.TestSupport.HostShellRunner.run/2
      })

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    gated = audit_entries(:s1_patch_gated, "sdlc/dispatch-coder-hold")
    assert length(gated) == 1
    assert hd(gated)["payload"]["status"] == "human_required"
    assert hd(gated)["payload"]["gates"]["hygiene"] == "human_required"

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-coder-hold")
  end
end
