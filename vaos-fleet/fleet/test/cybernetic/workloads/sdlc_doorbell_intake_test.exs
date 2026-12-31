defmodule Cybernetic.Workloads.SDLC.DoorbellIntakeTest do
  @moduledoc """
  B3 UNI-zrca: the fleet-side doorbell handoff consumer.
  The proving bar, mapped:

  - **hintless admission** — a signed PR delivery (no hint
    exists on that road) reaches dispatch through the
    admission callback, no poll cycle involved; a hinted
    issue delivery rides the same path;
  - **replay refused** — a re-consumed delivery is refused
    `duplicate`/`replay_delivery` from its persisted claim,
    before policy or intake re-run;
  - **policy gate** — an event for a repo the signed
    envelope does not grant is refused before intake
    records anything, with the policy receipt in the chain;
  - **sender lock** — a candidate whose sender is not the
    owner is refused by intake itself, whatever the
    endpoint claimed;
  - **audit fail-closed** — with the audit log down, a
    consumption decides nothing and admits nothing;
  - **poll parity** — the same event assesses identically
    on the discovery (poll) road;
  - **endpoint-terminal** — a handoff the endpoint already
    terminated is recorded, never assessed.

  All envelope material is fixture-signed with a fixture
  key, shaped like the B1 policy tests; no real key, no
  real delivery, nothing leaves the kit.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.Trust.DoorbellPolicyFeed
  alias Cybernetic.Trust.EnvelopePolicy
  alias Cybernetic.Trust.EnvelopeVerify
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.Workloads.SDLC.DoorbellIntake
  alias Cybernetic.Workloads.SDLC.GitHubFeed
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.Rules
  alias Cybernetic.Workloads.SDLC.SeenSet
  alias Cybernetic.Workloads.SDLC.TriagePolicy

  @moduletag timeout: 60_000

  @owner "example-owner"
  @sandbox "example-owner/example-sandbox"
  @recast "example-owner/example-repo"
  @own "example-owner/example-fleet"

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  setup do
    start_audit!()
    :ok
  end

  defp start_audit! do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_doorbell_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!({BeliefSet, node_id: "doorbell-test"})
    :ok
  end

  # A clean chain + belief slate, for the parity test's
  # second road.
  defp fresh_audit! do
    stop_supervised!(Cybernetic.Audit.Log)
    stop_supervised!(Cybernetic.Intelligence.CRDT.BeliefSet)
    start_audit!()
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

  # Fixture-signed envelope (fixture key only): grants the
  # sandbox and recast repos — under both the full names
  # the keyed seam decides on and the canonical names
  # (owner segment removed) the receipt-feed producers
  # decide under, mirroring the live envelope, whose
  # grants are canonical-form (Leg CP); the fleet repo
  # is deliberately NOT granted in either form, for the
  # policy-refusal test.
  defp envelope do
    env = %{
      "repos" => [
        %{
          "path_glob" => "example-owner/example-sandbox/**",
          "actions" => ["read_only", "branch", "commit_local"]
        },
        %{
          "path_glob" => "example-owner/example-repo/**",
          "actions" => ["read_only", "branch", "commit_local"]
        },
        %{
          "path_glob" => "example-sandbox/**",
          "actions" => ["read_only", "branch", "commit_local"]
        },
        %{
          "path_glob" => "example-repo/**",
          "actions" => ["read_only", "branch", "commit_local"]
        }
      ],
      "spend" => %{"currency" => "USD", "total_cap" => 0, "per_item_cap" => 0},
      "external" => %{"domains" => [], "enabled" => false},
      "denied_actions" => ["push", "merge", "external", "spend"],
      "expiry_review_date" => "2027-01-25",
      "signature_alg" => "hmac-sha256",
      "key_id" => "anchor-2026-12",
      "signer" => "Jay Guthrie",
      "signed_at" => "2026-12-16T04:07:06Z"
    }

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp ctx(opts \\ []) do
    {:ok, rules} = Rules.load()

    base = %{
      configs: [
        config(@sandbox, [:triage, :reviewer, :tester, :coder]),
        config(@recast, [:triage, :reviewer, :tester, :coder]),
        config(@own, [:triage])
      ],
      rules: rules,
      modes: Keyword.get(opts, :modes, %{}),
      producing_repos: [@sandbox, @recast],
      now: @now
    }

    base =
      case Keyword.get(opts, :policy, :fixture) do
        :fixture -> Map.put(base, :policy, %{envelope: envelope(), keys: @keys})
        :absent -> base
        %{} = material -> Map.put(base, :policy, material)
      end

    case Keyword.fetch(opts, :admission) do
      {:ok, callback} -> Map.put(base, :admission, callback)
      :error -> base
    end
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

  defp hintless_issue(repo, number, opts \\ []) do
    sender = Keyword.get(opts, :sender, "example-owner")

    %{
      "action" => "opened",
      "sender" => %{"login" => sender, "type" => Keyword.get(opts, :sender_type, "User")},
      "repository" => %{"full_name" => repo},
      "issue" => %{
        "number" => number,
        "title" => "An unadorned report",
        "body" => "Something is broken; no work hint attached.",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => Keyword.get(opts, :updated_at, "2026-12-09T01:00:00Z"),
        "labels" => [],
        "user" => %{"login" => sender}
      }
    }
  end

  defp pull_request(repo, number, opts \\ []) do
    sender = Keyword.get(opts, :sender, "example-owner")

    %{
      "action" => "opened",
      "sender" => %{"login" => sender, "type" => Keyword.get(opts, :sender_type, "User")},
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

  # The handoff record the Go endpoint writes for a
  # candidate: identity fields derived exactly as the
  # endpoint derives them, the verbatim payload attached.
  defp candidate_handoff(event_name, payload, opts \\ []) do
    {:ok, trigger} = Intake.trigger_from_event(event_name, payload)

    %{
      "schema" => "vaos-fleet.webhook-handoff.v1",
      "trigger_id" => trigger.identity,
      "event_type" => event_name,
      "action" => payload["action"],
      "repo" => trigger.repo,
      "repository_id" => 123,
      "number" => trigger.number,
      "version" => trigger.version,
      "item_id" => SeenSet.key(trigger.item),
      "sender" => trigger.sender,
      "sender_type" => trigger.sender_type,
      "transport" => "github_app_webhook",
      "installation" => %{"id" => 42, "account" => "example-owner", "account_type" => "User"},
      "delivery_id" =>
        Keyword.get(opts, :delivery_id, "dlv-" <> Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)),
      "received_at" => "2026-12-09T01:00:05Z",
      "candidacy" => true,
      "endpoint_disposition" => nil,
      "filter_reason" => nil,
      "accept_mode" => "observe",
      "effective_mode" => "observe",
      "fleet_assessment_required" => true,
      "github_event" => payload
    }
  end

  defp accepting_callback do
    test_pid = self()

    fn _config, trigger, assessment ->
      send(test_pid, {:admission_called, trigger.identity})

      Map.merge(assessment.base, %{
        disposition: "accepted",
        effective_mode: "auto",
        accept_mode: "auto"
      })
    end
  end

  defp entries_of(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
    |> Enum.map(& &1["payload"])
  end

  defp seqs_of(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
    |> Enum.map(& &1["seq"])
  end

  # ----------------------------------------------------------------
  # Triage fixtures (UNI-hlok)
  # ----------------------------------------------------------------

  @triage_version 7

  defp triage_policy(classes, version \\ @triage_version) do
    %{"policy" => "hlok_triage_policy", "version" => version, "classes" => classes}
  end

  defp with_triage(context, policy), do: Map.put(context, :triage_policy, policy)

  defp auto_admit_owner_issues do
    %{
      "name" => "owner-issues-auto",
      "decision" => "auto_admit",
      "event_types" => ["issues"],
      "repos" => [@recast],
      "actor_classes" => ["owner"]
    }
  end

  # ----------------------------------------------------------------
  # Hintless admission
  # ----------------------------------------------------------------

  test "a signed PR delivery is admitted hintlessly through the admission callback" do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 14))

    context =
      ctx(modes: %{{@sandbox, :reviewer} => :auto}, admission: accepting_callback())

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "accepted"
    assert outcome.disposition.category == {@sandbox, :reviewer}
    assert outcome.disposition.matched_rule == "pr-review-request"
    assert_received {:admission_called, identity}
    assert identity == handoff["trigger_id"]

    AuditWait.await_counts!(%{
      "doorbell_handoff_claimed" => 1,
      "doorbell_policy_decision" => 1,
      "fleet_trigger_received" => 1,
      "fleet_trigger_disposition" => 1,
      "doorbell_handoff" => 1
    })

    assert [%{"verdict" => "approved"}] = entries_of("doorbell_policy_decision")
    assert [%{"source" => "fleet_intake", "disposition" => "accepted"}] = entries_of("doorbell_handoff")
  end

  test "a hinted issue delivery is admitted on the same path" do
    handoff = candidate_handoff("issues", hinted_issue(@recast, 7))
    context = ctx(modes: %{{@recast, :coder} => :auto}, admission: accepting_callback())

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "accepted"
    assert outcome.disposition.matched_rule == "hinted-issue-intake"
    assert outcome.disposition.category == {@recast, :coder}
    assert_received {:admission_called, _identity}
  end

  test "a hintless issue defers to the backstop on this path, callback uncalled" do
    handoff = candidate_handoff("issues", hintless_issue(@recast, 8))

    context =
      ctx(modes: %{{@recast, :coder} => :auto}, admission: accepting_callback())

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "deferred_to_backstop"
    refute_received {:admission_called, _identity}

    AuditWait.await_counts!(%{
      "doorbell_handoff_claimed" => 1,
      "doorbell_policy_decision" => 1,
      "fleet_trigger_received" => 1,
      "doorbell_handoff" => 1
    })

    assert [%{"source" => "fleet_intake", "disposition" => "deferred_to_backstop"}] =
             entries_of("doorbell_handoff")
  end

  test "without an admission callback a positive assessment stays would_accept" do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 15))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "would_accept"
    assert outcome.disposition.effective_mode == "observe"
  end

  # ----------------------------------------------------------------
  # Replay
  # ----------------------------------------------------------------

  test "a replayed delivery is refused duplicate from its persisted claim" do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 16))

    assert {:ok, %{outcome: :assessed}} = DoorbellIntake.consume(handoff, ctx())

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :refused
    assert outcome.disposition == "duplicate"
    assert outcome.filter_reason == "replay_delivery"

    AuditWait.await_counts!(%{
      "doorbell_handoff_claimed" => 1,
      "doorbell_handoff_refused" => 1,
      "fleet_trigger_received" => 1,
      "doorbell_policy_decision" => 1
    })

    assert [%{"filter_reason" => "replay_delivery", "stage" => "claim"}] =
             entries_of("doorbell_handoff_refused")
  end

  # ----------------------------------------------------------------
  # Policy gate
  # ----------------------------------------------------------------

  test "an event for a repo the envelope does not grant is refused before intake" do
    handoff = candidate_handoff("pull_request", pull_request(@own, 150))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :refused
    assert outcome.disposition == "ignored_filtered"
    assert outcome.filter_reason == "envelope_policy_refused"

    AuditWait.await_counts!(%{"doorbell_policy_decision" => 1, "doorbell_handoff_refused" => 1})
    assert [%{"verdict" => "refused", "reasons" => ["repo_action_not_granted:read_only"]}] =
             entries_of("doorbell_policy_decision")

    assert entries_of("fleet_trigger_received") == []
  end

  test "content-invalid policy material refuses the candidate before intake" do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 19))
    context = ctx(policy: %{envelope: %{}, keys: %{}})

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.disposition == "ignored_filtered"
    assert outcome.filter_reason == "envelope_policy_refused"
    assert entries_of("fleet_trigger_received") == []
  end

  test "missing policy material refuses the candidate, fail-closed" do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 17))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx(policy: :absent))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("fleet_trigger_received") == []
  end

  # ----------------------------------------------------------------
  # Policy receipt feed (Decision 19): the keyless seam
  # ----------------------------------------------------------------

  # The envelope-side canonical identity of a fixture
  # repo: the full name with the fleet-owner segment
  # removed — the name producers decide under and
  # receipts name (Leg CQ). Feed fixtures decide under
  # the canonical name, exactly as the live producer
  # does (Leg CP seq 18822); the consumer canonicalizes
  # the trigger's full name back to it.
  defp canonical(repo), do: String.replace_prefix(repo, @owner <> "/", "")

  defp decided_receipt(repo, now \\ @now) do
    {_verdict, receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "read_only", "repo" => canonical(repo)},
        @keys,
        now
      )

    receipt
  end

  defp write_feed!(receipt, extra \\ %{}) do
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, Jason.encode!(Map.merge(receipt, extra)))
    path
  end

  # A feed the way the cured producer emits it (Leg CN):
  # the decision is in this test's audit chain and the
  # receipt names its entry, so the consumer's
  # provenance binding can pass. The decision is made
  # under the repo's canonical name (Leg CQ), as the
  # live producer makes it. Returns {path, receipt}.
  defp emit_feed!(repo, now \\ @now) do
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-emitted-#{System.unique_integer([:positive])}.json"
      )

    assert {:ok, receipt} = DoorbellPolicyFeed.emit(envelope(), @keys, canonical(repo), path, now)
    {path, receipt}
  end

  # Append a decision entry for an arbitrary receipt
  # (the payload conversion the producers perform), for
  # tests that need a chain-bound receipt emit/5 does
  # not produce — a decision for another action, or a
  # deliberately mismatched entry. Returns the seq.
  defp record_decision_entry!(receipt) do
    payload =
      receipt
      |> Map.drop(["audit_seq", "ok"])
      |> Map.new(fn {key, value} -> {String.to_atom(key), value} end)

    {:ok, seq} = Log.record_sync(:envelope_policy_decision, payload)
    seq
  end

  defp feed_ctx(path, hash, extra \\ %{}) do
    ctx(policy: Map.merge(%{receipt_path: path, envelope_hash: hash, fleet_owner: @owner}, extra))
  end

  test "a fresh approved receipt feed carries the candidate through the policy stage" do
    # The producer's flavor: audit extras ride along and
    # are dropped before validation, as on the promotion
    # feed; the audit_seq is verified against the chain
    # (Leg CN) and retained in the recorded decision.
    {path, receipt} = emit_feed!(@sandbox)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 60))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "would_accept"

    assert [%{"verdict" => "approved", "receipt" => %{"audit_seq" => seq}}] =
             entries_of("doorbell_policy_decision")

    assert seq == receipt["audit_seq"]
  end

  test "the kit producer's emitted feed carries the candidate, no keys in the context" do
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-emitted-#{System.unique_integer([:positive])}.json"
      )

    assert {:ok, receipt} =
             DoorbellPolicyFeed.emit(envelope(), @keys, canonical(@sandbox), path, @now)

    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 61))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :assessed
    assert [%{"verdict" => "approved"}] = entries_of("doorbell_policy_decision")
  end

  test "an absent receipt feed refuses policy_unavailable, no decision recorded" do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 62))
    context = feed_ctx("/nonexistent/doorbell-policy-feed.json", decided_receipt(@sandbox)["envelope_hash"])

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a stale receipt feed refuses policy_unavailable" do
    {path, receipt} = emit_feed!(@sandbox, @now - 7200)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 63))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a malformed receipt feed refuses policy_unavailable" do
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-bad-#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, "this is not a receipt {")
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 64))
    context = feed_ctx(path, decided_receipt(@sandbox)["envelope_hash"])

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "forgeries that pass every binding but the hash recompute refuse policy_unavailable" do
    # Basis-2 isolation (Leg CN): each forgery below is
    # built so that every consumer check except
    # validate_receipt/1's recompute passes — action,
    # repo, envelope hash, freshness, and (via the
    # genuine audit_seq of the underlying decision) even
    # provenance. If the recompute check did nothing,
    # both would be honored as approved decisions.

    # Variant 1: the refused @own decision, flipped to
    # an approval for the trigger's canonical repo,
    # original hash and audit_seq kept.
    assert {:refused, refused} =
             DoorbellPolicyFeed.emit(
               envelope(),
               @keys,
               canonical(@own),
               Path.join(System.tmp_dir!(), "doorbell-policy-feed-unused-#{System.unique_integer([:positive])}.json"),
               @now
             )

    forged =
      refused
      |> Map.put("repo", canonical(@sandbox))
      |> Map.put("verdict", "approved")
      |> Map.put("reasons", [])

    path = write_feed!(forged)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 70))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, forged["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    # Variant 2: a stale approved receipt with its
    # decided_at rewritten to now, original hash and
    # audit_seq kept — freshness now passes; only the
    # recompute can catch it.
    {_, stale} = emit_feed!(@sandbox, @now - 7200)

    rewritten =
      Map.put(stale, "decided_at", @now |> DateTime.from_unix!() |> DateTime.to_iso8601())

    path2 = write_feed!(rewritten)
    handoff2 = candidate_handoff("pull_request", pull_request(@sandbox, 71))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff2, feed_ctx(path2, rewritten["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a receipt with a valid recompute but no matching chain entry refuses policy_unavailable" do
    # Basis 1 (Leg CN): the receipt below is genuine
    # decide/4 output — its hash recomputes and every
    # binding passes — but no producer ever appended it
    # to the chain. The unkeyed hash authenticates
    # nothing; without the chain binding it is a
    # forgery with correct arithmetic.
    receipt = decided_receipt(@sandbox)
    path = write_feed!(receipt)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 72))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    # A fabricated audit_seq naming no entry refuses
    # the same way.
    path2 = write_feed!(receipt, %{"audit_seq" => 999_999, "ok" => true})
    handoff2 = candidate_handoff("pull_request", pull_request(@sandbox, 73))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff2, feed_ctx(path2, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a receipt whose audit_seq names a different decision refuses policy_unavailable" do
    # Basis 1 (Leg CN): the feed carries one genuine,
    # chain-bound receipt's body but the audit_seq of
    # another genuine decision. The entry at that seq
    # carries a different decision_id/receipt_hash, so
    # the binding fails even though both halves are
    # individually real.
    {_, receipt_a} = emit_feed!(@sandbox)
    {_, receipt_b} = emit_feed!(@recast)

    transplanted = Map.put(receipt_a, "audit_seq", receipt_b["audit_seq"])
    path = write_feed!(transplanted)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 74))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt_a["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "an entry matching on decision_id but not receipt_hash refuses policy_unavailable" do
    # The receipt_hash half of the provenance binding,
    # isolated (Leg CN delta): the feed carries a
    # genuine, fully valid receipt, but its audit_seq
    # names an entry that records the same decision_id
    # with a DIFFERENT receipt_hash. Every other check
    # passes; deleting the receipt_hash comparison from
    # check_feed_provenance/1 would honor this feed.
    {_path, receipt} = emit_feed!(@sandbox)

    forged_seq =
      receipt
      |> Map.put("receipt_hash", "sha256:" <> String.duplicate("0", 64))
      |> record_decision_entry!()

    path = write_feed!(receipt, %{"audit_seq" => forged_seq})
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 77))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a feed decision on a tampered audit chain refuses policy_unavailable" do
    # The verify_chain half of the provenance binding,
    # isolated (Leg CN delta, redesigned in round 2):
    # a genuine chain-bound feed, then the chain file
    # is edited on disk in a field the binding does NOT
    # read — the entry's payload decided_at. The entry
    # lookup and both comparisons still pass on the
    # edited chain (asserted below); the feed file is
    # untouched and genuine. Only the whole-chain
    # verification can refuse: deleting the
    # verify_chain call from check_feed_provenance/1
    # would honor this feed.
    stop_supervised!(Cybernetic.Audit.Log)
    stop_supervised!(Cybernetic.Intelligence.CRDT.BeliefSet)

    dir =
      Path.join(
        System.tmp_dir!(),
        "sdlc_doorbell_tamper_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    start_supervised!({BeliefSet, node_id: "doorbell-test"})

    {path, receipt} = emit_feed!(@sandbox)

    # The fresh chain dir holds exactly one chain file;
    # find it by listing rather than by date, so the
    # test does not depend on the UTC day boundary.
    assert [chain_file] =
             dir |> File.ls!() |> Enum.map(&Path.join(dir, &1))

    decided_at = receipt["decided_at"]
    edited = String.replace(decided_at, ~r/:\d\dZ$/, ":59Z")
    assert edited != decided_at
    File.write!(chain_file, String.replace(File.read!(chain_file), decided_at, edited))

    # The binding's data survives the edit: the entry
    # is still found, with the same decision_id and
    # receipt_hash the consumer compares.
    assert [entry] =
             Log.entries_between()
             |> Enum.filter(&(&1["type"] == "envelope_policy_decision"))

    assert entry["seq"] == receipt["audit_seq"]
    assert entry["payload"]["decision_id"] == receipt["decision_id"]
    assert entry["payload"]["receipt_hash"] == receipt["receipt_hash"]

    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 78))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a receipt feed from the future beyond the skew refuses policy_unavailable" do
    {path, receipt} = emit_feed!(@sandbox, @now + 120)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 79))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a receipt feed holding a non-map JSON value refuses policy_unavailable" do
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-nonmap-#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, "[]")
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 80))
    context = feed_ctx(path, decided_receipt(@sandbox)["envelope_hash"])

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a non-integer max_age_seconds refuses policy_unavailable" do
    # Basis 3 (Leg CN): an unguarded bound fails open —
    # Erlang term order puts every number below atoms
    # and binaries, so age <= "3600" or age <= :infinity
    # is always true and a receipt of any age would
    # pass. The guard refuses the configuration itself.
    {path, receipt} = emit_feed!(@sandbox, @now - 7200)

    for {bad_bound, number} <- [{"3600", 75}, {:infinity, 76}] do
      handoff = candidate_handoff("pull_request", pull_request(@sandbox, number))

      context =
        feed_ctx(path, receipt["envelope_hash"], %{max_age_seconds: bad_bound})

      assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
      assert outcome.outcome == :refused
      assert outcome.filter_reason == "policy_unavailable"
    end

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a fresh refused receipt feed refuses envelope_policy_refused, decision recorded" do
    # The producer does not publish refusals; an
    # operator hand-writes one to the feed. Since Leg CN
    # the hand-write is verifiable: emit appended the
    # refusal to the chain and the receipt names its
    # entry, so the consumer's provenance binding passes
    # and the refusal is honored as a decision.
    unused =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-unused-#{System.unique_integer([:positive])}.json"
      )

    assert {:refused, receipt} =
             DoorbellPolicyFeed.emit(envelope(), @keys, canonical(@own), unused, @now)
    assert receipt["verdict"] == "refused"
    path = write_feed!(receipt)
    handoff = candidate_handoff("pull_request", pull_request(@own, 66))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "envelope_policy_refused"

    assert [%{"verdict" => "refused", "reasons" => ["repo_action_not_granted:read_only"]}] =
             entries_of("doorbell_policy_decision")

    assert entries_of("fleet_trigger_received") == []
  end

  test "a receipt feed for another repo refuses policy_unavailable" do
    {path, receipt} = emit_feed!(@recast)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 67))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
  end

  test "a receipt feed decided for another action refuses policy_unavailable" do
    # A valid, fresh, correctly pinned, chain-bound
    # receipt — for commit_local, the promotion feed's
    # action. The doorbell gate's binding is read_only;
    # a receipt answering a different question is no
    # decision here. The decision is appended to the
    # chain (Leg CN delta) so provenance passes and the
    # ACTION binding is the check that refuses — before
    # the cure this test's unbound receipt refused on
    # provenance instead and isolated nothing.
    {_verdict, receipt} =
      EnvelopePolicy.decide(
        envelope(),
        %{"action" => "commit_local", "repo" => canonical(@sandbox)},
        @keys,
        @now
      )

    assert receipt["verdict"] == "approved"
    seq = record_decision_entry!(receipt)
    path = write_feed!(receipt, %{"audit_seq" => seq, "ok" => true})
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 69))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a receipt feed pinned to another envelope hash refuses policy_unavailable" do
    {path, receipt} = emit_feed!(@sandbox)
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 68))
    context = feed_ctx(path, "sha256:" <> String.duplicate("0", 64))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
  end

  # ----------------------------------------------------------------
  # Canonicalization (Leg CQ): translation at the intake edge
  # ----------------------------------------------------------------

  test "a full-name trigger passes against a canonical-name receipt, decision recorded" do
    # The canonical case (Leg CP's live shape, in
    # fixture names): the trigger carries the GitHub
    # full name example-owner/example-sandbox; the
    # chain-bound receipt names the canonical
    # example-sandbox the envelope grants and the
    # producer decided under. The gate passes and the
    # recorded decision names the canonical repo.
    {path, receipt} = emit_feed!(@sandbox)
    assert receipt["repo"] == "example-sandbox"

    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 81))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "would_accept"

    assert [%{"verdict" => "approved", "receipt" => %{"repo" => "example-sandbox"}}] =
             entries_of("doorbell_policy_decision")
  end

  test "canonicalization refuses wrong-owner, extra-segment, and case-variant triggers" do
    {path, receipt} = emit_feed!(@sandbox)
    context = feed_ctx(path, receipt["envelope_hash"])

    for {repo, number} <- [
          {"someoneelse/example-sandbox", 82},
          {"example-owner/example-sandbox/extra", 83},
          {"Example-Owner/example-sandbox", 84}
        ] do
      handoff = candidate_handoff("pull_request", pull_request(repo, number))

      assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
      assert outcome.outcome == :refused
      assert outcome.filter_reason == "policy_unavailable"
    end

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "no reverse translation: full-name receipts and bare-name triggers refuse" do
    # A chain-bound receipt naming the FULL name (the
    # fixture envelope grants that form too, so the
    # producer can emit it) is not a canonical receipt,
    # and the binding never translates the receipt's
    # name: a full-name trigger canonicalizes AWAY
    # from it, and a bare-name trigger has no owner
    # segment to strip. Both refuse.
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-fullname-#{System.unique_integer([:positive])}.json"
      )

    assert {:ok, receipt} = DoorbellPolicyFeed.emit(envelope(), @keys, @sandbox, path, @now)
    assert receipt["repo"] == @sandbox
    context = feed_ctx(path, receipt["envelope_hash"])

    full = candidate_handoff("pull_request", pull_request(@sandbox, 85))

    assert {:ok, outcome} = DoorbellIntake.consume(full, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    bare = candidate_handoff("pull_request", pull_request("example-sandbox", 86))

    assert {:ok, outcome} = DoorbellIntake.consume(bare, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a bare-name trigger refuses against a canonical receipt" do
    # Opus CQ basis 1: the bare name against the
    # CANONICAL receipt — the case where dropping the
    # starts_with? guard (replace_prefix passing a
    # non-matching name through unchanged) would let
    # the candidate pass. The full-name-receipt bare
    # case above refuses under any implementation;
    # this one isolates the guard.
    {path, receipt} = emit_feed!(@sandbox)
    handoff = candidate_handoff("pull_request", pull_request("example-sandbox", 89))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "an extra-segment trigger refuses even against a receipt naming that path" do
    # Opus CQ basis 2: the envelope's prefix-or-equal
    # globs admit a decision for example-sandbox/extra,
    # so a chain-bound approved receipt naming it can
    # exist. Without the remainder's "/" check the
    # canonicalization would produce exactly that name
    # and the receipt would be honored; the check is
    # the only refusing binding here.
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-extra-#{System.unique_integer([:positive])}.json"
      )

    assert {:ok, receipt} =
             DoorbellPolicyFeed.emit(envelope(), @keys, "example-sandbox/extra", path, @now)

    assert receipt["repo"] == "example-sandbox/extra"
    handoff = candidate_handoff("pull_request", pull_request("example-owner/example-sandbox/extra", 90))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "an empty fleet_owner refuses, even for a slash-leading trigger" do
    # Opus CQ basis 3: with the owner != "" guard
    # dropped, the prefix becomes "/" and the trigger
    # /example-sandbox would canonicalize to
    # example-sandbox and pass against this receipt.
    # The guard is the only refusing check.
    {path, receipt} = emit_feed!(@sandbox)
    handoff = candidate_handoff("pull_request", pull_request("/example-sandbox", 91))
    context = feed_ctx(path, receipt["envelope_hash"], %{fleet_owner: ""})

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "an empty remainder and separator-carrying owners refuse" do
    # Opus CQ add-ons: every claimed refusal edge gets
    # at least a refusal assertion — the trigger that
    # is exactly the owner prefix with nothing after
    # it, and owners that themselves carry a separator
    # (misconfiguration, refused by the owner guard).
    {path, receipt} = emit_feed!(@sandbox)
    hash = receipt["envelope_hash"]

    empty = candidate_handoff("pull_request", pull_request("example-owner/", 92))

    assert {:ok, outcome} = DoorbellIntake.consume(empty, feed_ctx(path, hash))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    for {bad_owner, number} <- [{"example-owner/", 93}, {"example-owner/x", 94}] do
      handoff = candidate_handoff("pull_request", pull_request(@sandbox, number))
      context = feed_ctx(path, hash, %{fleet_owner: bad_owner})

      assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
      assert outcome.outcome == :refused
      assert outcome.filter_reason == "policy_unavailable"
    end

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a separator-carrying owner refuses even a trigger nested under it" do
    # Opus CQ round-2 nit (a), isolating the owner
    # guard's separator half: with fleet_owner
    # "example-owner/x" and a trigger nested under
    # exactly that string, dropping the separator check
    # from valid_fleet_owner?/1 would let the prefix
    # strip produce example-sandbox and the candidate
    # would pass against this receipt. The guard is
    # the only refusing check.
    {path, receipt} = emit_feed!(@sandbox)
    handoff = candidate_handoff("pull_request", pull_request("example-owner/x/example-sandbox", 95))
    context = feed_ctx(path, receipt["envelope_hash"], %{fleet_owner: "example-owner/x"})

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a non-binary trigger repo refuses policy_unavailable" do
    # Opus CQ round-2 nit (c): trigger construction
    # takes repository.full_name verbatim, so a crafted
    # payload can put a non-binary value in the
    # trigger's repo; canonical_repo/2's fallthrough
    # clause refuses it — no raise, no decision.
    {path, receipt} = emit_feed!(@sandbox)
    payload = pull_request(@sandbox, 96) |> Map.put("repository", %{"full_name" => 123})
    handoff = candidate_handoff("pull_request", payload)

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, feed_ctx(path, receipt["envelope_hash"]))
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"
    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "a feed policy without a valid fleet_owner refuses policy_unavailable" do
    {path, receipt} = emit_feed!(@sandbox)

    # The pre-CQ shape — path and hash, no owner: the
    # binding is never silently skipped; the clause
    # does not run at all.
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 87))
    context = ctx(policy: %{receipt_path: path, envelope_hash: receipt["envelope_hash"]})

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    # A non-binary owner is the same misconfiguration.
    handoff2 = candidate_handoff("pull_request", pull_request(@sandbox, 88))
    context2 = feed_ctx(path, receipt["envelope_hash"], %{fleet_owner: :example_owner})

    assert {:ok, outcome} = DoorbellIntake.consume(handoff2, context2)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "policy_unavailable"

    assert entries_of("doorbell_policy_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  # ----------------------------------------------------------------
  # Sender lock + identity
  # ----------------------------------------------------------------

  test "a candidate whose sender is not the owner is refused by intake itself" do
    payload = pull_request(@sandbox, 18, sender: "mallory")
    handoff = candidate_handoff("pull_request", payload)

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "ignored_filtered"
    assert outcome.disposition.filter_reason == "sender_not_owner"
  end

  test "a tampered trigger identity is refused before policy or intake" do
    handoff =
      "pull_request"
      |> candidate_handoff(pull_request(@sandbox, 19))
      |> Map.put("trigger_id", "fleet:v1:example-owner/example-sandbox:pull_request:19:forged")

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "trigger_identity_mismatch"
    assert entries_of("fleet_trigger_received") == []
    assert entries_of("doorbell_policy_decision") == []
  end

  test "a candidate without its verbatim payload is refused" do
    handoff =
      "pull_request"
      |> candidate_handoff(pull_request(@sandbox, 20))
      |> Map.delete("github_event")

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "trigger_rebuild_failed"
    assert entries_of("fleet_trigger_received") == []
  end

  # ----------------------------------------------------------------
  # Audit fail-closed
  # ----------------------------------------------------------------

  test "with the audit log down, a consumption decides nothing" do
    stop_supervised!(Cybernetic.Audit.Log)

    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 21))
    context = ctx(modes: %{{@sandbox, :reviewer} => :auto}, admission: accepting_callback())

    assert {:error, :audit_unavailable} = DoorbellIntake.consume(handoff, context)
    refute_received {:admission_called, _identity}
  end

  # ----------------------------------------------------------------
  # Endpoint-terminal handoffs
  # ----------------------------------------------------------------

  test "an endpoint-terminal handoff is recorded, not assessed" do
    handoff = %{
      "schema" => "vaos-fleet.webhook-handoff.v1",
      "trigger_id" => "fleet:v1:example-owner/example-sandbox:issues:31:2026-12-09T01:00:00Z",
      "event_type" => "issues",
      "action" => "opened",
      "repo" => @sandbox,
      "delivery_id" => "dlv-terminal-1",
      "candidacy" => false,
      "endpoint_disposition" => "ignored_filtered",
      "filter_reason" => "bot_sender",
      "fleet_assessment_required" => false
    }

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, ctx())
    assert outcome.outcome == :endpoint_terminal
    assert outcome.disposition == "ignored_filtered"
    assert outcome.filter_reason == "bot_sender"

    AuditWait.await_counts!(%{"doorbell_handoff_claimed" => 1, "doorbell_handoff" => 1})
    assert [%{"source" => "endpoint", "disposition" => "ignored_filtered"}] = entries_of("doorbell_handoff")
    assert entries_of("fleet_trigger_received") == []
    assert entries_of("doorbell_policy_decision") == []
  end

  test "a record with no claimable delivery identity is malformed" do
    assert {:error, :malformed_handoff} = DoorbellIntake.consume(%{"schema" => "nope"}, ctx())
    assert {:error, :malformed_handoff} = DoorbellIntake.consume("garbage", ctx())
  end

  # ----------------------------------------------------------------
  # Triage (UNI-hlok): the hintless class policy at the seam
  # ----------------------------------------------------------------

  test "a hintless issue in an auto_admit triage class is admitted, decision recorded before intake" do
    handoff = candidate_handoff("issues", hintless_issue(@recast, 41))
    raw_policy = triage_policy([auto_admit_owner_issues()])

    context =
      ctx(modes: %{{@recast, :triage} => :auto}, admission: accepting_callback())
      |> with_triage(raw_policy)

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "accepted"
    assert outcome.disposition.category == {@recast, :triage}
    assert outcome.disposition.matched_rule == "hlok-triage:owner-issues-auto"
    assert outcome.disposition.matched_rule_version == @triage_version
    assert_received {:admission_called, _identity}

    assert [
             %{
               "decision" => "auto_admit",
               "class" => "owner-issues-auto",
               "policy_version" => @triage_version,
               "policy_hash" => hash,
               "actor_class" => "owner",
               "hint_complete" => false
             }
           ] = entries_of("hlok_triage_decision")

    assert hash == TriagePolicy.policy_hash(raw_policy)

    # The triage decision precedes intake's first record
    # in the chain: nothing acted on an unrecorded decision.
    assert hd(seqs_of("hlok_triage_decision")) < hd(seqs_of("fleet_trigger_received"))
  end

  test "an auto_admit triage decision without an admission callback stays would_accept" do
    handoff = candidate_handoff("issues", hintless_issue(@recast, 42))
    context = ctx() |> with_triage(triage_policy([auto_admit_owner_issues()]))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "would_accept"
    assert outcome.disposition.matched_rule == "hlok-triage:owner-issues-auto"
    assert outcome.disposition.effective_mode == "observe"
  end

  test "a triage-admitted disposition revives across a policy change, naming the original decision (T16)" do
    # The poll-road read-back (Intake.prior_auto_positive/1)
    # keys on the configured owner login; set it for this
    # test and restore it after.
    previous_intake = Application.get_env(:cybernetic, Intake, [])
    Application.put_env(:cybernetic, Intake, owner: @owner)
    on_exit(fn -> Application.put_env(:cybernetic, Intake, previous_intake) end)

    handoff = candidate_handoff("issues", hintless_issue(@recast, 47))
    raw_policy = triage_policy([auto_admit_owner_issues()])
    original_hash = TriagePolicy.policy_hash(raw_policy)

    # Category mode auto, NO admission callback: the
    # recorded disposition is the revivable shape
    # (would_accept under accept_mode auto).
    context =
      ctx(modes: %{{@recast, :triage} => :auto})
      |> with_triage(raw_policy)

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "would_accept"
    assert outcome.disposition.matched_rule == "hlok-triage:owner-issues-auto"

    AuditWait.await_counts!(%{
      "hlok_triage_decision" => 1,
      "fleet_trigger_received" => 1,
      "fleet_trigger_disposition" => 1
    })

    assert [triage_seq] = seqs_of("hlok_triage_decision")

    # The recorded disposition carries the linkage at
    # admit: the triage decision's own audit seq and the
    # admitting policy's hash.
    assert outcome.disposition.triage_decision_seq == triage_seq
    assert outcome.disposition.triage_policy_hash == original_hash

    assert [recorded] = entries_of("fleet_trigger_disposition")
    assert recorded["triage_decision_seq"] == triage_seq
    assert recorded["triage_policy_hash"] == original_hash

    # The policy changes: v8 revokes the class outright
    # (no classes at all). The same descriptor that v7
    # auto-admitted is now merely hint-gated, under a
    # different hash — the change is real, not notional.
    descriptor = %{
      source: "github_app_webhook",
      event_type: "issues",
      action: "opened",
      repo: @recast,
      sender: @owner,
      sender_type: "User",
      owner: @owner
    }

    {:ok, original} = TriagePolicy.new(raw_policy)
    assert TriagePolicy.classify(original, descriptor).decision == :auto_admit

    revoked_raw = triage_policy([], @triage_version + 1)
    {:ok, revoked} = TriagePolicy.new(revoked_raw)
    assert TriagePolicy.classify(revoked, descriptor).decision == :hint_gated
    assert TriagePolicy.policy_hash(revoked_raw) != original_hash

    # Revival on the poll road: the same item re-offered
    # through discovery. The read-back consults only the
    # recorded disposition — never the current policy —
    # so the item revives under the ORIGINAL admitting
    # policy, and the revived disposition names the
    # original triage decision: its seq and its hash.
    item = GitHubFeed.item_from_payload(hintless_issue(@recast, 47)["issue"])
    config = config(@recast, [:triage, :reviewer, :tester, :coder])
    result = Intake.discover([item], config)

    key = {SeenSet.key(item), SeenSet.version(item)}
    assert %{disposition: "would_accept", prior: true} = revived = Map.fetch!(result, key)
    assert revived.category == {@recast, :triage}
    assert revived.triage_decision_seq == triage_seq
    assert revived.triage_policy_hash == original_hash
  end

  test "a hintless issue no class names stays hint-gated and defers, callback uncalled" do
    handoff = candidate_handoff("issues", hintless_issue(@recast, 43))

    classes = [%{"name" => "sandbox-only", "decision" => "auto_admit", "repos" => [@sandbox]}]

    context =
      ctx(modes: %{{@recast, :triage} => :auto}, admission: accepting_callback())
      |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "deferred_to_backstop"
    refute_received {:admission_called, _identity}

    assert [%{"decision" => "hint_gated", "class" => nil, "policy_version" => @triage_version}] =
             entries_of("hlok_triage_decision")
  end

  test "a named hint_gated class defers and the record names the class" do
    handoff = candidate_handoff("issues", hintless_issue(@recast, 44))

    classes = [
      %{"name" => "issues-wait", "decision" => "hint_gated", "event_types" => ["issues"]}
    ]

    context =
      ctx(modes: %{{@recast, :triage} => :auto}, admission: accepting_callback())
      |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.disposition.disposition == "deferred_to_backstop"
    refute_received {:admission_called, _identity}

    assert [%{"decision" => "hint_gated", "class" => "issues-wait"}] =
             entries_of("hlok_triage_decision")
  end

  test "a hintless issue in a refuse class is refused at the seam, before intake" do
    handoff = candidate_handoff("issues", hintless_issue(@recast, 45))

    classes = [
      %{
        "name" => "no-issues-here",
        "decision" => "refuse",
        "event_types" => ["issues"],
        "repos" => [@recast]
      }
    ]

    context = ctx() |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.disposition == "ignored_filtered"
    assert outcome.filter_reason == "triage_policy_refused"

    assert [%{"decision" => "refuse", "class" => "no-issues-here"}] =
             entries_of("hlok_triage_decision")

    assert [%{"filter_reason" => "triage_policy_refused", "stage" => "triage"}] =
             entries_of("doorbell_handoff_refused")

    assert entries_of("fleet_trigger_received") == []
  end

  test "the envelope gate refuses before triage is consulted, auto_admit notwithstanding" do
    handoff = candidate_handoff("pull_request", pull_request(@own, 46))

    classes = [
      %{"name" => "own-auto", "decision" => "auto_admit", "repos" => [@own]}
    ]

    context = ctx() |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "envelope_policy_refused"
    assert [%{"verdict" => "refused"}] = entries_of("doorbell_policy_decision")
    assert entries_of("hlok_triage_decision") == []
    assert entries_of("fleet_trigger_received") == []
  end

  test "malformed triage material refuses hintless and hinted candidates alike" do
    bad_policy = %{
      "policy" => "hlok_triage_policy",
      "version" => 1,
      "classes" => [%{"name" => "x", "decision" => "bogus"}]
    }

    hintless = candidate_handoff("issues", hintless_issue(@recast, 47))
    context = ctx() |> with_triage(bad_policy)

    assert {:ok, outcome} = DoorbellIntake.consume(hintless, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "triage_policy_malformed"

    hinted = candidate_handoff("issues", hinted_issue(@recast, 48))

    assert {:ok, outcome} = DoorbellIntake.consume(hinted, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "triage_policy_malformed"

    decisions = entries_of("hlok_triage_decision")
    assert length(decisions) == 2

    assert Enum.all?(decisions, fn decision ->
             decision["decision"] == "malformed_policy" and decision["policy_version"] == nil
           end)

    assert entries_of("fleet_trigger_received") == []
  end

  test "a hinted candidate under a valid policy rides the hint path, recorded not classified" do
    handoff = candidate_handoff("issues", hinted_issue(@recast, 49))

    classes = [%{"name" => "refuse-all", "decision" => "refuse", "repos" => ["*"]}]

    context =
      ctx(modes: %{{@recast, :coder} => :auto}, admission: accepting_callback())
      |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "accepted"
    assert outcome.disposition.matched_rule == "hinted-issue-intake"

    assert [
             %{
               "decision" => "hint_path",
               "policy_version" => @triage_version,
               "hint_complete" => true
             }
           ] = entries_of("hlok_triage_decision")
  end

  test "triage is not a sender lock: an auto_admit for any actor still meets intake's lock" do
    payload = hintless_issue(@recast, 50, sender: "mallory")
    handoff = candidate_handoff("issues", payload)

    classes = [
      %{
        "name" => "any-issues",
        "decision" => "auto_admit",
        "event_types" => ["issues"],
        "actor_classes" => ["any"]
      }
    ]

    context = ctx() |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "ignored_filtered"
    assert outcome.disposition.filter_reason == "sender_not_owner"

    assert [%{"decision" => "auto_admit", "actor_class" => "user"}] =
             entries_of("hlok_triage_decision")
  end

  test "a bot-actor refuse class fires at the seam for bot senders" do
    payload = hintless_issue(@recast, 51, sender: "dependabot[bot]", sender_type: "Bot")
    handoff = candidate_handoff("issues", payload)

    classes = [%{"name" => "no-bots", "decision" => "refuse", "actor_classes" => ["bot"]}]
    context = ctx() |> with_triage(triage_policy(classes))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "triage_policy_refused"

    assert [%{"decision" => "refuse", "actor_class" => "bot"}] =
             entries_of("hlok_triage_decision")

    assert entries_of("fleet_trigger_received") == []
  end

  # ----------------------------------------------------------------
  # Triage wiring (UNI-hlok closure cure): a configured
  # policy file that cannot be read as one JSON object
  # puts sentinel material in the context, so every
  # candidate refuses triage_policy_malformed ON THE
  # CHAIN — never a silent degradation to the pre-hlok
  # path. Only the unconfigured case is the pre-hlok
  # path. The wiring is Cybernetic.Application's boot
  # seam, exercised directly here.
  # ----------------------------------------------------------------

  defp wired_context(opts) do
    Cybernetic.Application.doorbell_put_triage_policy(ctx(), opts)
  end

  defp tmp_policy_file!(contents) do
    path =
      Path.join(
        System.tmp_dir!(),
        "hlok_wiring_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}.json"
      )

    File.write!(path, contents)
    path
  end

  defp assert_sentinel_refusal(context, handoff) do
    assert %{"__hlok_unreadable__" => _reason} = context[:triage_policy]

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :refused
    assert outcome.filter_reason == "triage_policy_malformed"

    assert [%{"decision" => "malformed_policy", "policy_version" => nil}] =
             entries_of("hlok_triage_decision")

    assert [%{"filter_reason" => "triage_policy_malformed", "stage" => "triage"}] =
             entries_of("doorbell_handoff_refused")

    assert entries_of("fleet_trigger_received") == []
  end

  test "wiring: a configured-but-missing policy file refuses every candidate on the chain" do
    missing =
      Path.join(
        System.tmp_dir!(),
        "hlok_wiring_missing_#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}.json"
      )

    context = wired_context(triage_policy_path: missing)
    handoff = candidate_handoff("issues", hintless_issue(@recast, 61))

    assert_sentinel_refusal(context, handoff)
  end

  test "wiring: a configured policy file with undecodable JSON refuses on the chain" do
    path = tmp_policy_file!("{this is not json")
    context = wired_context(triage_policy_path: path)
    handoff = candidate_handoff("issues", hintless_issue(@recast, 62))

    assert_sentinel_refusal(context, handoff)
  end

  test "wiring: a configured policy file whose JSON is not an object refuses on the chain" do
    path = tmp_policy_file!("[1, 2, 3]")
    context = wired_context(triage_policy_path: path)
    handoff = candidate_handoff("issues", hintless_issue(@recast, 63))

    assert_sentinel_refusal(context, handoff)
  end

  test "wiring: a configured, valid policy file loads and admits exactly as before" do
    raw_policy = triage_policy([auto_admit_owner_issues()])
    path = tmp_policy_file!(Jason.encode!(raw_policy))
    context = wired_context(triage_policy_path: path)

    assert context[:triage_policy] == raw_policy

    handoff = candidate_handoff("issues", hintless_issue(@recast, 64))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "would_accept"
    assert outcome.disposition.matched_rule == "hlok-triage:owner-issues-auto"

    assert [%{"decision" => "auto_admit", "class" => "owner-issues-auto"}] =
             entries_of("hlok_triage_decision")
  end

  test "wiring: no configured policy path leaves the context untouched — the pre-hlok path" do
    context = wired_context([])
    refute Map.has_key?(context, :triage_policy)

    handoff = candidate_handoff("issues", hintless_issue(@recast, 65))

    assert {:ok, outcome} = DoorbellIntake.consume(handoff, context)
    assert outcome.outcome == :assessed
    assert outcome.disposition.disposition == "deferred_to_backstop"
    assert entries_of("hlok_triage_decision") == []
  end

  # ----------------------------------------------------------------
  # Poll parity
  # ----------------------------------------------------------------

  test "the same event assesses identically on the poll discovery road" do
    payload = pull_request(@sandbox, 22)
    handoff = candidate_handoff("pull_request", payload)

    assert {:ok, doorbell} = DoorbellIntake.consume(handoff, ctx())
    assert doorbell.outcome == :assessed

    fresh_audit!()

    item =
      payload["pull_request"]
      |> Map.put("pull_request", %{})
      |> GitHubFeed.item_from_payload()

    trigger = Intake.trigger_from_discovery(item, @sandbox)

    {:ok, rules} = Rules.load()

    poll_context = %{
      configs: [config(@sandbox, [:triage, :reviewer, :tester, :coder])],
      rules: rules,
      modes: %{},
      producing_repos: [@sandbox]
    }

    assert {:ok, poll} = Intake.process_trigger(trigger, poll_context)

    for field <- [:disposition, :matched_rule, :matched_rule_version, :category, :accept_mode, :strength] do
      assert Map.get(poll, field) == Map.get(doorbell.disposition, field),
             "field #{field} differs: poll #{inspect(Map.get(poll, field))} vs doorbell #{inspect(Map.get(doorbell.disposition, field))}"
    end

    assert poll.disposition == "would_accept"
  end
end
