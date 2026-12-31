defmodule Cybernetic.Workloads.SDLCAttemptsTest do
  @moduledoc """
  Fleet-governance build (2026-12-07): the persistent
  seen/attempted set at the workload level. The proving
  bar, mapped:

  - **(i) persistence + redrive** — a coder item whose
    executor keeps failing (the runs C/D shape: accepted,
    no candidate, no gate verdict) is attempted once per
    incarnation across retire/respawn cycles — the set
    survives the kill because it rides the node's
    beliefs — until the per-item cap refuses it; an
    edited issue (a new version) is then admitted fresh.
  - **(ii) the dead-letter** — the refusal past the cap
    records `:s1_item_dead_lettered` and the refusing
    cycle's own record lists the item.
  - **terminal suppression** — a version the gate stack
    judged is not re-offered after a restart.
  - **the boundary** — non-coder work is recorded as
    attempted but never suppressed: triage re-offers
    across restarts exactly as it did before the set
    existed. Suppression is a coder-work protection.
  - **exact-or-refused restore** — a malformed stored
    set restores as empty; nothing is fabricated.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 180_000

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_attempts_test_#{suffix}")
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
    start_supervised!({BeliefSet, node_id: "attempts-test"})
    :ok
  end

  defp entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  defp eventually(fun, timeout \\ 15_000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_eventually(fun, deadline)
  end

  defp do_eventually(fun, deadline) do
    cond do
      fun.() ->
        true

      System.monotonic_time(:millisecond) >= deadline ->
        false

      true ->
        Process.sleep(50)
        do_eventually(fun, deadline)
    end
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp fixture_repo do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "sdlc_attempts_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "test/check_test.sh"), "true\n")
    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    repo
  end

  defp make_patch(repo, edits) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    copy = Path.join(System.tmp_dir!(), "sdlc_attempts_patch_#{suffix}")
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

  defp coder_item(version) do
    %{
      id: "issue-1",
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: ["bug"],
      work: :coder,
      title: "Fix the answer",
      body: "answer.txt must say fixed.",
      version: version,
      reproduction: "grep -q fixed answer.txt",
      acceptance: %{tests: ["true"], commands: ["true"]},
      scope: %{paths: ["answer.txt", "test/"], max_files: nil}
    }
  end

  # Spawn (or respawn) the node over an agent-held feed,
  # so a test can move the item's version between
  # incarnations the way an upstream edit would.
  defp spawn_node(node_id, feed_agent, target_extra) do
    feed = fn ->
      items = Agent.get(feed_agent, & &1)
      {:ok, %{demand: length(items), quota_headroom: 0.9, items: CycleGate.hints(items)}}
    end

    target =
      Map.merge(%{repo: "test/sandbox", feed: feed}, target_extra)

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:coder, :triage],
      target: target
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  defp retire(node_id) do
    assert :ok = NodeSupervisor.retire_node(node_id)
    assert eventually(fn -> NodeSupervisor.whereis(node_id, :root) == nil end)
  end

  defp cycle(node_id, feed_agent, target_extra) do
    workload = spawn_node(node_id, feed_agent, target_extra)
    assert {:ok, report} = SDLC.run_cycle(workload)
    retire(node_id)
    report
  end

  test "a failing coder item is attempted to the cap across restarts, dead-lettered, then redriven by an edit" do
    node_id = "sdlc/attempts"
    repo = fixture_repo()
    failing = fn _mandate, _job -> {:error, :llm_unavailable} end
    target = %{executor: failing, repo_path: repo}

    {:ok, feed_agent} = Agent.start_link(fn -> [coder_item("v1")] end)

    # Attempts 1–3, one per incarnation: the set rides
    # the beliefs, so each respawn finds the count where
    # the last one left it. Attempts past the first are
    # recorded as duplicates.
    for attempt <- 1..3 do
      report = cycle(node_id, feed_agent, target)
      assert report.admitted == 1, "attempt #{attempt} should be admitted"
      assert length(entries(:s1_task_accepted, node_id)) == attempt
    end

    assert length(entries(:s1_duplicate_acceptance, node_id)) == 2
    assert entries(:s1_patch_gated, node_id) == []
    assert entries(:s1_item_dead_lettered, node_id) == []

    # The fourth offer is refused at the cap: no
    # acceptance, the dead-letter record lands, and the
    # refusing cycle's own record lists the item.
    report = cycle(node_id, feed_agent, target)
    assert report.admitted == 0
    assert report.denied == 1
    assert length(entries(:s1_task_accepted, node_id)) == 3

    assert [dead] = entries(:s1_item_dead_lettered, node_id)
    assert dead["payload"]["item_id"] == "issue-1"
    assert dead["payload"]["item_version"] == "v1"
    assert dead["payload"]["attempts"] == 3

    cycle_records = entries(:sdlc_cycle, node_id)
    assert List.last(cycle_records)["payload"]["dead_lettered"] == ["issue-1"]

    # The redrive: an upstream edit (a new version) is
    # admitted fresh, its count restarted.
    Agent.update(feed_agent, fn _ -> [coder_item("v2")] end)
    report = cycle(node_id, feed_agent, target)
    assert report.admitted == 1
    assert length(entries(:s1_task_accepted, node_id)) == 4
  end

  test "a gated item version is not re-offered after a restart" do
    node_id = "sdlc/attempts-gated"
    repo = fixture_repo()
    patch = make_patch(repo, [{"answer.txt", "fixed\n"}])

    executor = fn _mandate, _job ->
      {:ok, %{patch: patch, files_changed: ["answer.txt"], turns: 1, status: :complete}}
    end

    target = %{
      executor: executor,
      repo_path: repo,
      runner: &Cybernetic.TestSupport.HostShellRunner.run/2
    }
    {:ok, feed_agent} = Agent.start_link(fn -> [coder_item("v1")] end)

    report = cycle(node_id, feed_agent, target)
    assert report.admitted == 1
    assert [gated] = entries(:s1_patch_gated, node_id)
    assert gated["payload"]["status"] == "verified"
    assert gated["payload"]["item_version"] == "v1"

    # Same queue, new incarnation: the judged version is
    # suppressed — nothing new, nothing admitted, no
    # second gate record.
    report = cycle(node_id, feed_agent, target)
    assert report.new_items == 0
    assert report.admitted == 0
    assert length(entries(:s1_task_accepted, node_id)) == 1
    assert length(entries(:s1_patch_gated, node_id)) == 1
  end

  test "triage work is recorded as attempted but never suppressed across restarts" do
    node_id = "sdlc/attempts-triage"
    triage_item = %{id: "issue-9", kind: :issue, number: 9, age_days: 3, labels: []}
    {:ok, feed_agent} = Agent.start_link(fn -> [triage_item] end)

    report = cycle(node_id, feed_agent, %{})
    assert report.admitted == 1

    report = cycle(node_id, feed_agent, %{})
    assert report.admitted == 1
    assert length(entries(:sdlc_triage, node_id)) == 2
  end

  test "a malformed stored set restores as empty — exact-or-refused at the workload" do
    node_id = "sdlc/attempts-corrupt"
    repo = fixture_repo()
    failing = fn _mandate, _job -> {:error, :llm_unavailable} end
    {:ok, feed_agent} = Agent.start_link(fn -> [coder_item("v1")] end)

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:coder],
      target: %{repo: "test/sandbox", feed: fn -> {:ok, %{items: []}} end}
    }

    # A stored value that is not a seen set at all.
    assert :ok = Beliefs.put(config, "sdlc:seen", %{"issue-1" => %{bogus: true}})

    report = cycle(node_id, feed_agent, %{executor: failing, repo_path: repo})
    assert report.admitted == 1
    assert length(entries(:s1_task_accepted, node_id)) == 1
  end
end
