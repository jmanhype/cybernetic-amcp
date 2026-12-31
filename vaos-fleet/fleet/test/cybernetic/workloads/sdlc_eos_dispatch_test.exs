defmodule Cybernetic.Workloads.SDLCEOSDispatchTest do
  @moduledoc """
  EOS adapter, node level (post-build directive 2): a
  board-linked coder item runs the full governed cycle
  — the card is claimed before the executor runs, the
  candidate is gated by the workload, and the gate
  verdict completes the card: the gate record is bound
  into the epic's evidence with the patched-tree file
  hashes, the card is released done, and the
  post-completion stale scan lands in the node's
  evidence JSON. The board CLI is scripted through the
  runner seam; the binding writes are real file writes
  into the fixture repo's epic tree.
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
  @fixtures Path.expand("../../support/fixtures/eos", __DIR__)

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_eos_dispatch_test_#{suffix}")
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
    start_supervised!({Cybernetic.Intelligence.CRDT.BeliefSet, node_id: "eos-test"})
    {:ok, dir: dir}
  end

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  # A git repo carrying an EOS board: the stub epic.py
  # (availability), one epic, and the S1-01 card.
  defp fixture_repo do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "sdlc_eos_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "eos"))
    File.write!(Path.join([repo, "eos", "epic.py"]), "# stub\n")
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")

    work = Path.join([repo, "specs", "EPIC_001_SDL", "_eos", "work"])
    File.mkdir_p!(work)
    File.cp!(Path.join(@fixtures, "card.md"), Path.join(work, "S1-01.md"))

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    repo
  end

  defp make_patch(repo, edits) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    copy = Path.join(System.tmp_dir!(), "sdlc_eos_patch_#{suffix}")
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

  defp board_runner do
    {:ok, calls} = Agent.start_link(fn -> [] end)

    runner = fn _executable, argv, _cd ->
      Agent.update(calls, &(&1 ++ [argv]))

      if "stale" in argv do
        {Jason.encode!(%{"count" => 0, "items" => []}), 0}
      else
        {"ok", 0}
      end
    end

    {runner, calls}
  end

  test "a board-linked coder cycle claims, gates, and completes the card hash-bound", ctx do
    repo = fixture_repo()
    patch = make_patch(repo, [{"answer.txt", "fixed\n"}])
    {runner, calls} = board_runner()

    executor = fn _mandate, _job ->
      {:ok, %{patch: patch, files_changed: ["answer.txt"], turns: 1, status: :complete}}
    end

    item = %{
      id: "issue-1",
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: ["bug"],
      work: :coder,
      title: "Fix the answer [issue-1]",
      body: "answer.txt must say fixed.",
      reproduction: "grep -q fixed answer.txt",
      acceptance: %{tests: ["true"], commands: ["true"]},
      scope: %{paths: ["answer.txt"], max_files: 1},
      eos_card: "S1-01",
      eos_epic: "specs/EPIC_001_SDL"
    }

    evidence_dir = Path.join(ctx.dir, "evidence")
    snapshot = %{demand: 1, quota_headroom: 0.9, items: [CycleGate.hint(item)]}

    config = %Config{
      node_id: "sdlc/dispatch-eos",
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:sdlc/dispatch-eos",
      worker_kinds: [:coder],
      target: %{
        repo: "test/sandbox",
        feed: fn -> {:ok, snapshot} end,
        executor: executor,
        repo_path: repo,
        runner: &Cybernetic.TestSupport.HostShellRunner.run/2,
        evidence_dir: evidence_dir,
        eos: %{epic: "specs/EPIC_001_SDL"},
        eos_runner: runner
      }
    }

    assert {:ok, _pid, "sdlc/dispatch-eos"} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    workload = NodeSupervisor.whereis("sdlc/dispatch-eos", :workload)

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1
    assert report.denied == 0

    # The claim preceded the work and the completion
    # followed the gate.
    assert [claim] = audit_entries(:s1_eos_claim, "sdlc/dispatch-eos")
    assert claim["payload"]["outcome"] == "claimed"
    assert claim["payload"]["card_id"] == "S1-01"

    assert [gated] = audit_entries(:s1_patch_gated, "sdlc/dispatch-eos")
    assert gated["payload"]["status"] == "verified"

    assert [completion] = audit_entries(:s1_eos_completion, "sdlc/dispatch-eos")
    assert completion["payload"]["gate_status"] == "verified"
    assert completion["payload"]["release_status"] == "done"
    assert completion["payload"]["stale_count"] == 0

    # The board saw claim → release(done), in that order.
    argvs = Agent.get(calls, & &1)
    verbs = Enum.map(argvs, fn argv -> Enum.at(argv, 1) end)
    assert "claim" in verbs
    assert "release" in verbs
    assert Enum.find_index(verbs, &(&1 == "claim")) < Enum.find_index(verbs, &(&1 == "release"))
    release_argv = Enum.find(argvs, &("release" in &1))
    assert "done" in release_argv

    # The node's evidence JSON carries the completion,
    # including the stale scan.
    evidence_json =
      Path.join(evidence_dir, "issue-1.evidence.json") |> File.read!() |> Jason.decode!()

    assert evidence_json["status"] == "verified"
    assert evidence_json["eos"]["card_id"] == "S1-01"
    assert evidence_json["eos"]["claim_id"] == "AMCP-S1-01"
    assert evidence_json["eos"]["stale_count"] == 0

    # The binding landed in the epic: the claim binds
    # the gate-record section, whose recorded hash for
    # answer.txt is the PATCHED tree's hash.
    claims =
      File.read!(Path.join([repo, "specs", "EPIC_001_SDL", "_eos", "audit", "claims.yaml"]))

    assert claims =~ "- id: AMCP-S1-01"
    assert claims =~ "verdict: established"

    expected_hash = :crypto.hash(:sha256, "fixed\n") |> Base.encode16(case: :lower)

    evidence_md =
      File.read!(Path.join([repo, "specs", "EPIC_001_SDL", "evidence", "S1-01-evidence.md"]))

    assert evidence_md =~ "answer.txt sha256 (patched tree): #{expected_hash}"
    assert evidence_md =~ "Gate status: verified"

    card = File.read!(Path.join([repo, "specs", "EPIC_001_SDL", "_eos", "work", "S1-01.md"]))
    assert card =~ ~s(evidence: ["evidence/S1-01-evidence.md"])

    assert :ok = NodeSupervisor.retire_node("sdlc/dispatch-eos")
  end
end
