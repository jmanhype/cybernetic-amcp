defmodule Cybernetic.Workloads.SDLC.IntakeTest do
  @moduledoc """
  Fleet proactivity (Phase 1, spec §§3–5, §9.3): event
  intake. The proving bar, mapped:

  - **disposition completeness** — every trigger writes
    `:fleet_trigger_received` and exactly one
    `:fleet_trigger_disposition` from the closed set;
  - **dedupe** — a redelivered trigger, and a trigger for
    an item version the SeenSet already holds, are
    `duplicate` and consume nothing;
  - **observe integrity** — in observe mode nothing is
    admitted: a positive assessment is `would_accept`,
    never `accepted`;
  - **the gate** — non-owner senders, off-fleet repos, and
    the fleet's own token are filtered with named reasons;
  - **the global stop** — while a stop stands, intake
    halts every trigger; a recorded lift restores it.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.Rules
  alias Cybernetic.Workloads.SDLC.SeenSet

  @moduletag timeout: 60_000

  @sandbox "example-owner/example-sandbox"
  @recast "example-owner/example-repo"
  @own "example-owner/example-fleet"

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_intake_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!({BeliefSet, node_id: "intake-test"})
    :ok
  end

  # ----------------------------------------------------------------
  # Fixtures
  # ----------------------------------------------------------------

  defp config(repo, kinds) do
    %Config{
      node_id: "sdlc/" <> (repo |> String.split("/") |> List.last()),
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:#{repo}",
      worker_kinds: kinds,
      target: %{repo: repo}
    }
  end

  defp ctx(extra_configs \\ []) do
    {:ok, rules} = Rules.load()

    %{
      configs:
        [
          config(@sandbox, [:triage, :reviewer, :tester, :coder]),
          config(@recast, [:triage, :reviewer, :tester, :coder]),
          config(@own, [:triage])
        ] ++ extra_configs,
      rules: rules,
      modes: %{},
      producing_repos: [@sandbox, @recast]
    }
  end

  defp hinted_issue(repo, number, opts \\ []) do
    sender = Keyword.get(opts, :sender, "example-owner")

    body = """
    Fix the thing.

    <!-- s1-proof
    work: coder
    scope_paths: src/, tests/
    acceptance_commands: python -m pytest tests/ -q
    -->
    """

    %{
      "action" => "opened",
      "sender" => %{"login" => sender, "type" => Keyword.get(opts, :sender_type, "User")},
      "repository" => %{"full_name" => repo},
      "issue" => %{
        "number" => number,
        "title" => "Fix the thing",
        "body" => body,
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => Keyword.get(opts, :updated_at, "2026-12-09T01:00:00Z"),
        "labels" => [],
        "user" => %{"login" => sender}
      }
    }
  end

  defp plain_issue(repo, number, opts \\ []) do
    sender = Keyword.get(opts, :sender, "example-owner")

    %{
      "action" => "opened",
      "sender" => %{"login" => sender, "type" => "User"},
      "repository" => %{"full_name" => repo},
      "issue" => %{
        "number" => number,
        "title" => "An unhinted thought",
        "body" => "No hint block here.",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => sender}
      }
    }
  end

  defp pull_request(repo, number, opts \\ []) do
    sender = Keyword.get(opts, :sender, "example-owner")

    %{
      "action" => "opened",
      "sender" => %{"login" => sender, "type" => "User"},
      "repository" => %{"full_name" => repo},
      "pull_request" => %{
        "number" => number,
        "title" => "A change",
        "body" => "",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => sender}
      }
    }
  end

  defp process(event_name, payload, context \\ nil) do
    {:ok, trigger} = Intake.trigger_from_event(event_name, payload)
    Intake.process_trigger(trigger, context || ctx())
  end

  defp dispositions do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "fleet_trigger_disposition"))
    |> Enum.map(& &1["payload"])
  end

  defp received do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "fleet_trigger_received"))
    |> Enum.map(& &1["payload"])
  end

  # ----------------------------------------------------------------
  # Identity
  # ----------------------------------------------------------------

  test "trigger identity is the fleet:v1 key over repo, kind, number, version" do
    {:ok, trigger} = Intake.trigger_from_event("issues", hinted_issue(@recast, 7))
    assert trigger.identity == "fleet:v1:#{@recast}:issues:7:2026-12-09T01:00:00Z"
    assert trigger.sender == "example-owner"
    assert trigger.item[:work] == :coder
  end

  # ----------------------------------------------------------------
  # Observe-mode intake
  # ----------------------------------------------------------------

  test "a hinted issue from the owner on a producing repo is would_accept in observe mode" do
    assert {:ok, disposition} = process("issues", hinted_issue(@recast, 7))

    AuditWait.await_counts!(%{
      "fleet_trigger_received" => 1,
      "fleet_trigger_disposition" => 1
    })

    assert disposition.disposition == "would_accept"
    assert disposition.matched_rule == "hinted-issue-intake"
    assert disposition.matched_rule_version == 1
    assert disposition.category == {@recast, :coder}
    assert disposition.accept_mode == "observe"
    assert disposition.strength == "explicit"

    assert [%{"trigger_id" => id}] = received()
    assert id == disposition.trigger_id
    assert [%{"disposition" => "would_accept"}] = dispositions()
  end

  test "an owner-opened PR on a producing repo is would_accept for a reviewer" do
    assert {:ok, disposition} = process("pull_request", pull_request(@sandbox, 14))
    assert disposition.disposition == "would_accept"
    assert disposition.matched_rule == "pr-review-request"
    assert disposition.category == {@sandbox, :reviewer}
  end

  test "an owner-opened PR on the triage-only repo matches no rule and defers to the backstop" do
    assert {:ok, disposition} = process("pull_request", pull_request(@own, 150))
    assert disposition.disposition == "deferred_to_backstop"
  end

  test "an unhinted issue defers to the backstop (triage is the backstop's road)" do
    assert {:ok, disposition} = process("issues", plain_issue(@recast, 9))
    assert disposition.disposition == "deferred_to_backstop"
    assert disposition.matched_rule == nil
  end

  # ----------------------------------------------------------------
  # The gate
  # ----------------------------------------------------------------

  test "a non-owner sender is filtered at the gate" do
    payload = hinted_issue(@recast, 7, sender: "someone-else")
    assert {:ok, disposition} = process("issues", payload)
    assert disposition.disposition == "ignored_filtered"
    assert disposition.filter_reason == "sender_not_owner"
  end

  test "a bot sender is filtered at the gate (E5)" do
    payload = hinted_issue(@recast, 7, sender: "dependabot[bot]", sender_type: "Bot")
    assert {:ok, disposition} = process("issues", payload)
    assert disposition.disposition == "ignored_filtered"
    assert disposition.filter_reason == "sender_not_owner"
  end

  test "the fleet's own workflow token is self-originated" do
    payload = hinted_issue(@recast, 7, sender: "github-actions[bot]", sender_type: "Bot")
    assert {:ok, disposition} = process("issues", payload)
    assert disposition.disposition == "ignored_filtered"
    assert disposition.filter_reason == "self_originated"
  end

  test "an event for a repo outside the fleet is filtered" do
    assert {:ok, disposition} = process("issues", hinted_issue("example-owner/other", 1))
    assert disposition.disposition == "ignored_filtered"
    assert disposition.filter_reason == "repo_not_in_fleet"
  end

  # ----------------------------------------------------------------
  # Dedupe
  # ----------------------------------------------------------------

  test "a redelivered trigger is a duplicate and consumes nothing" do
    assert {:ok, first} = process("issues", hinted_issue(@recast, 7))
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1})
    assert {:ok, second} = process("issues", hinted_issue(@recast, 7))
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 2})

    assert first.disposition == "would_accept"
    assert second.disposition == "duplicate"
    assert length(dispositions()) == 2
  end

  test "a trigger for an item version the SeenSet holds terminal is a duplicate" do
    config = config(@recast, [:triage, :reviewer, :tester, :coder])
    {:ok, trigger} = Intake.trigger_from_event("issues", hinted_issue(@recast, 7))

    seen = %{
      SeenSet.key(trigger.item) => %{
        version: SeenSet.version(trigger.item),
        coder_attempts: 1,
        terminal: true,
        dead_lettered: false
      }
    }

    :ok = SeenSet.persist(config, seen)

    assert {:ok, disposition} = Intake.process_trigger(trigger, ctx())
    assert disposition.disposition == "duplicate"
    assert disposition.seen_state == "terminal"
  end

  test "an edited issue is a new version and is assessed fresh" do
    assert {:ok, _} = process("issues", hinted_issue(@recast, 7))
    AuditWait.await_counts!(%{"fleet_trigger_disposition" => 1})

    edited = hinted_issue(@recast, 7, updated_at: "2026-12-09T02:00:00Z")
    assert {:ok, disposition} = process("issues", edited)
    assert disposition.disposition == "would_accept"
  end

  # ----------------------------------------------------------------
  # The global stop
  # ----------------------------------------------------------------

  test "while a global stop stands, every trigger is halted at intake" do
    Log.record(:fleet_global_stop, %{instruction_ref: "test-stop"})
    AuditWait.await_counts!(%{"fleet_global_stop" => 1})

    assert {:ok, disposition} = process("issues", hinted_issue(@recast, 7))
    assert disposition.disposition == "ignored_filtered"
    assert disposition.filter_reason == "global_stop"

    Log.record(:fleet_global_stop_lifted, %{instruction_ref: "test-lift", scope: "fleet"})
    AuditWait.await_counts!(%{"fleet_global_stop_lifted" => 1})

    assert {:ok, after_lift} =
             process("issues", hinted_issue(@recast, 8))

    assert after_lift.disposition == "would_accept"
  end

  test "stop state is derived from the audit record, latest word wins" do
    refute Intake.stopped?()

    Log.record(:fleet_global_stop, %{instruction_ref: "a"})
    AuditWait.await_counts!(%{"fleet_global_stop" => 1})
    assert Intake.stopped?()

    Log.record(:fleet_global_stop_lifted, %{instruction_ref: "b", scope: "fleet"})
    AuditWait.await_counts!(%{"fleet_global_stop_lifted" => 1})
    refute Intake.stopped?()
  end

  # ----------------------------------------------------------------
  # Modes
  # ----------------------------------------------------------------

  test "a category set to off filters rule-matched candidates" do
    context = %{ctx() | modes: %{{@recast, :coder} => :off}}
    assert {:ok, disposition} = process("issues", hinted_issue(@recast, 7), context)
    assert disposition.disposition == "ignored_filtered"
    assert disposition.filter_reason == "category_off"
  end

  test "Phase 1 clamps an auto category to observe: nothing is ever accepted" do
    context = %{ctx() | modes: %{{@recast, :coder} => :auto}}
    assert {:ok, disposition} = process("issues", hinted_issue(@recast, 7), context)
    assert disposition.disposition == "would_accept"
    assert disposition.accept_mode == "auto"
    assert disposition.effective_mode == "observe"
  end
end
