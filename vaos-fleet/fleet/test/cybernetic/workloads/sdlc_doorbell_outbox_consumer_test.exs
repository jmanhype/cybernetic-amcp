defmodule Cybernetic.Workloads.SDLC.DoorbellOutboxConsumerTest do
  @moduledoc """
  B3 UNI-zrca, Leg BQ: the serialized outbox consumer.
  The proving bar, mapped:

  - **serialization** — under a burst of queued
    deliveries, no two `DoorbellIntake.consume/2`
    executions overlap (the `:on_consume` hook tracks
    concurrent entries; the maximum is 1, by
    construction: one process, one call at a time — the
    test stands as a regression guard: any future move
    of `consume/2` into tasks or a pool would surface
    here as overlap);
  - **ordering** — deliveries are claimed in exact
    outbox order;
  - **crash safety** — a consumer killed between
    consume and cursor re-reads a fully decided line,
    refused harmlessly as a duplicate; a consumer killed
    *inside* a consume strands that one delivery
    (claimed, never decided — refused on re-read, never
    assessed, tallied separately as `stranded`, its
    claim standing in the chain for an operator), while
    every other delivery is decided exactly once and the
    restarted consumer resumes from the recorded cursor;
  - **backpressure / pause** — a standing fleet global
    stop halts draining (before a pass, and mid-pass)
    without dropping or consuming queued deliveries;
    lifting the stop resumes exactly there;
  - **audit continuity** — after a full drain,
    `verify_with_checkpoint` passes with the checkpoint
    current over everything the drain recorded;
  - **poison lines** — an undecodable or malformed line
    is skipped with an audited skip record and never
    wedges the drain; a torn trailing line is held back;
  - **audit fail-closed** — with the audit log down the
    pass halts without advancing, and completes once
    the log returns;
  - **Decision 19 code-enforced (Leg CN)** — the
    consumer refuses to start when the context's policy
    is the keyed `%{envelope, keys}` shape; the drain
    tests above therefore run the deployed receipt-feed
    shape.

  Fixtures mirror the doorbell intake tests (fixture key
  only); no real delivery, nothing leaves the kit.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.TestSupport.AuditWait
  alias Cybernetic.Trust.DoorbellPolicyFeed
  alias Cybernetic.Trust.EnvelopeVerify
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.Workloads.SDLC.DoorbellOutboxConsumer
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.Rules
  alias Cybernetic.Workloads.SDLC.SeenSet

  @moduletag timeout: 120_000

  @sandbox "example-owner/example-sandbox"
  @recast "example-owner/example-repo"

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    audit_dir = Path.join(System.tmp_dir!(), "sdlc_outbox_audit_#{suffix}")
    work_dir = Path.join(System.tmp_dir!(), "sdlc_outbox_work_#{suffix}")
    File.mkdir_p!(audit_dir)
    File.mkdir_p!(work_dir)
    start_supervised!({Log, dir: audit_dir, name: Log})
    start_supervised!({BeliefSet, node_id: "outbox-test"})
    {:ok, audit_dir: audit_dir, outbox: Path.join(work_dir, "outbox.jsonl")}
  end

  # ----------------------------------------------------------------
  # Fixtures (mirroring sdlc_doorbell_intake_test.exs)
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

  defp ctx(opts) do
    {:ok, rules} = Rules.load()

    base = %{
      configs: [
        config(@sandbox, [:triage, :reviewer, :tester, :coder]),
        config(@recast, [:triage, :reviewer, :tester, :coder])
      ],
      rules: rules,
      modes: Keyword.get(opts, :modes, %{}),
      producing_repos: [@sandbox, @recast],
      now: @now,
      policy: feed_policy()
    }

    case Keyword.fetch(opts, :admission) do
      {:ok, callback} -> Map.put(base, :admission, callback)
      :error -> base
    end
  end

  # The deployed policy shape (Decision 19): a
  # chain-bound receipt feed for @sandbox, emitted by
  # the kit producer into this test's audit chain. Since
  # Leg CN the consumer refuses to start with the keyed
  # %{envelope, keys} shape, so these tests run the
  # shape the daemon will. The decision is made under
  # @sandbox's canonical name (Leg CQ), and the shape
  # carries the fleet owner the consumer canonicalizes
  # under. A feed covers one repo; @recast candidates
  # in these tests are disposition-agnostic (ordering /
  # counts), and every admission-dependent path is
  # @sandbox.
  defp feed_policy do
    path =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-consumer-#{System.unique_integer([:positive])}.json"
      )

    {:ok, receipt} =
      DoorbellPolicyFeed.emit(envelope(), @keys, "example-sandbox", path, @now)

    %{
      receipt_path: path,
      envelope_hash: receipt["envelope_hash"],
      fleet_owner: "example-owner"
    }
  end

  defp auto_ctx(opts \\ []) do
    ctx(
      modes: %{{@sandbox, :reviewer} => :auto, {@recast, :coder} => :auto},
      admission: Keyword.get(opts, :admission, accepting_callback())
    )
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

  defp hintless_issue(repo, number) do
    %{
      "action" => "opened",
      "sender" => %{"login" => "example-owner", "type" => "User"},
      "repository" => %{"full_name" => repo},
      "issue" => %{
        "number" => number,
        "title" => "An unadorned report",
        "body" => "Something is broken; no work hint attached.",
        "created_at" => "2026-12-09T00:00:00Z",
        "updated_at" => "2026-12-09T01:00:00Z",
        "labels" => [],
        "user" => %{"login" => "example-owner"}
      }
    }
  end

  defp candidate_handoff(event_name, payload, delivery_id) do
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
      "delivery_id" => delivery_id,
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

  defp endpoint_terminal_handoff(delivery_id) do
    %{
      "schema" => "vaos-fleet.webhook-handoff.v1",
      "trigger_id" => "fleet:v1:example-owner/example-sandbox:issues:31:2026-12-09T01:00:00Z",
      "event_type" => "issues",
      "action" => "opened",
      "repo" => @sandbox,
      "delivery_id" => delivery_id,
      "candidacy" => false,
      "endpoint_disposition" => "ignored_filtered",
      "filter_reason" => "bot_sender",
      "fleet_assessment_required" => false
    }
  end

  defp accepting_callback do
    fn _config, _trigger, assessment ->
      Map.merge(assessment.base, %{
        disposition: "accepted",
        effective_mode: "auto",
        accept_mode: "auto"
      })
    end
  end

  defp write_lines!(path, lines) do
    File.write!(path, Enum.map_join(lines, "", &(&1 <> "\n")))
  end

  defp encode(handoff), do: Jason.encode!(handoff)

  defp start_consumer!(outbox, context, opts \\ []) do
    start_supervised!(
      {DoorbellOutboxConsumer, [path: outbox, context: context] ++ opts}
    )
  end

  defp entries_of(type) do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == type))
    |> Enum.map(& &1["payload"])
  end

  # ----------------------------------------------------------------
  # Ordering + full drain + audit continuity
  # ----------------------------------------------------------------

  test "drains a mixed outbox in recorded order and the chain verifies", %{
    audit_dir: audit_dir,
    outbox: outbox
  } do
    handoffs = [
      candidate_handoff("pull_request", pull_request(@sandbox, 41), "dlv-ord-1"),
      endpoint_terminal_handoff("dlv-ord-2"),
      candidate_handoff("issues", hintless_issue(@recast, 8), "dlv-ord-3"),
      candidate_handoff("pull_request", pull_request(@sandbox, 42), "dlv-ord-4")
    ]

    write_lines!(outbox, Enum.map(handoffs, &encode/1))
    size = File.stat!(outbox).size

    consumer = start_consumer!(outbox, auto_ctx())
    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.consumed == 4
    assert summary.duplicates == 0
    assert summary.skipped == 0
    assert summary.paused == false
    assert summary.halted == nil
    assert summary.complete == true
    assert summary.offset == size
    assert DoorbellOutboxConsumer.status(consumer).offset == size

    claimed =
      entries_of("doorbell_handoff_claimed") |> Enum.map(& &1["delivery_id"])

    assert claimed == ["dlv-ord-1", "dlv-ord-2", "dlv-ord-3", "dlv-ord-4"]

    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(audit_dir)

    # A second pass over a drained outbox consumes nothing.
    assert {:ok, again} = DoorbellOutboxConsumer.drain(consumer)
    assert again.consumed == 0
    assert again.complete == true
  end

  test "a delivery line written twice is a duplicate, not stranded", %{outbox: outbox} do
    handoff = candidate_handoff("pull_request", pull_request(@sandbox, 44), "dlv-twice-1")
    write_lines!(outbox, [encode(handoff), encode(handoff)])

    consumer = start_consumer!(outbox, auto_ctx())
    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.consumed == 1
    assert summary.duplicates == 1
    assert summary.stranded == 0
    assert summary.complete == true

    # Decided once: exactly one claim, one completion,
    # and the re-read's claim-stage replay refusal.
    assert length(entries_of("doorbell_handoff_claimed")) == 1
    assert length(entries_of("doorbell_handoff")) == 1

    assert [%{"filter_reason" => "replay_delivery", "stage" => "claim"}] =
             entries_of("doorbell_handoff_refused")
  end

  test "an endpoint-terminal line written twice is a duplicate, not stranded", %{
    outbox: outbox
  } do
    handoff = endpoint_terminal_handoff("dlv-twice-terminal")
    write_lines!(outbox, [encode(handoff), encode(handoff)])

    consumer = start_consumer!(outbox, auto_ctx())
    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.consumed == 1
    assert summary.duplicates == 1
    assert summary.stranded == 0

    assert [%{"source" => "endpoint", "delivery_id" => "dlv-twice-terminal"}] =
             entries_of("doorbell_handoff")
  end

  # ----------------------------------------------------------------
  # Serialization under burst
  # ----------------------------------------------------------------

  test "a burst of queued deliveries never overlaps a consume", %{outbox: outbox} do
    {:ok, tracker} = Agent.start_link(fn -> %{active: 0, max: 0} end)

    hook = fn
      :enter, _delivery_id ->
        Agent.update(tracker, fn s ->
          active = s.active + 1
          %{active: active, max: max(s.max, active)}
        end)

      :exit, _delivery_id ->
        Agent.update(tracker, fn s -> %{s | active: s.active - 1} end)
    end

    handoffs =
      for n <- 51..58 do
        candidate_handoff("pull_request", pull_request(@sandbox, n), "dlv-burst-#{n}")
      end

    write_lines!(outbox, Enum.map(handoffs, &encode/1))

    consumer = start_consumer!(outbox, auto_ctx(), on_consume: hook)
    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.consumed == 8
    assert Agent.get(tracker, & &1.max) == 1
    assert Agent.get(tracker, & &1.active) == 0
  end

  # ----------------------------------------------------------------
  # Crash safety
  # ----------------------------------------------------------------

  test "a consumer killed inside a consume strands that delivery audibly; all others decided exactly once", %{
    audit_dir: audit_dir,
    outbox: outbox
  } do
    Process.flag(:trap_exit, true)
    test_pid = self()

    h1 = candidate_handoff("pull_request", pull_request(@sandbox, 61), "dlv-crash-1")
    h2 = candidate_handoff("pull_request", pull_request(@sandbox, 62), "dlv-crash-2")
    h3 = candidate_handoff("pull_request", pull_request(@sandbox, 63), "dlv-crash-3")
    write_lines!(outbox, Enum.map([h1, h2, h3], &encode/1))
    line1_bytes = byte_size(encode(h1) <> "\n")

    {:ok, armed} = Agent.start_link(fn -> true end)

    blocking_callback = fn _config, trigger, assessment ->
      if trigger.identity == h2["trigger_id"] and
           Agent.get_and_update(armed, fn was -> {was, false} end) do
        send(test_pid, {:blocking_in_consume, self()})

        receive do
          :release -> :ok
        after
          30_000 -> :ok
        end
      end

      Map.merge(assessment.base, %{
        disposition: "accepted",
        effective_mode: "auto",
        accept_mode: "auto"
      })
    end

    context = auto_ctx(admission: blocking_callback)

    {:ok, consumer} =
      DoorbellOutboxConsumer.start_link(path: outbox, context: context)

    spawn(fn -> DoorbellOutboxConsumer.drain(consumer) end)

    # The drain is inside delivery 2's consumption: its
    # claim stands, its disposition does not. Kill the
    # consumer where it stands.
    assert_receive {:blocking_in_consume, ^consumer}, 10_000
    Process.exit(consumer, :kill)
    assert_receive {:EXIT, ^consumer, :killed}, 10_000

    # Restart: the new incarnation resumes from the
    # cursor the chain recorded after delivery 1.
    {:ok, consumer2} =
      DoorbellOutboxConsumer.start_link(path: outbox, context: context)

    assert DoorbellOutboxConsumer.status(consumer2).offset == line1_bytes

    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer2)
    # Delivery 2 is tallied stranded, not as a duplicate:
    # its claim stands but no decision ever landed behind
    # it. Delivery 3 consumes fresh.
    assert summary.stranded == 1
    assert summary.duplicates == 0
    assert summary.consumed == 1
    assert summary.complete == true

    claimed = entries_of("doorbell_handoff_claimed") |> Enum.map(& &1["delivery_id"])
    assert Enum.sort(claimed) == ["dlv-crash-1", "dlv-crash-2", "dlv-crash-3"]
    assert length(claimed) == 3

    # Delivery 2 was never assessed twice and never
    # completed: exactly one trigger receipt, no
    # disposition, no completion link — its re-read was
    # refused as a replay against the persisted claim.
    received_for_h2 =
      entries_of("fleet_trigger_received")
      |> Enum.filter(&(&1["trigger_id"] == h2["trigger_id"]))

    assert length(received_for_h2) == 1

    completions = entries_of("doorbell_handoff") |> Enum.map(& &1["delivery_id"])
    assert "dlv-crash-1" in completions
    assert "dlv-crash-3" in completions
    refute "dlv-crash-2" in completions

    assert [%{"filter_reason" => "replay_delivery", "delivery_id" => "dlv-crash-2"}] =
             entries_of("doorbell_handoff_refused")

    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(audit_dir)
  end

  # ----------------------------------------------------------------
  # Global stop: backpressure / pause
  # ----------------------------------------------------------------

  test "a standing global stop pauses the drain and drops nothing", %{outbox: outbox} do
    handoffs =
      for n <- 71..73 do
        candidate_handoff("pull_request", pull_request(@sandbox, n), "dlv-stop-#{n}")
      end

    write_lines!(outbox, Enum.map(handoffs, &encode/1))
    consumer = start_consumer!(outbox, auto_ctx())

    assert {:ok, _seq} = Log.record_sync(:fleet_global_stop, %{"source" => "test"})

    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.paused == true
    assert summary.consumed == 0
    assert summary.offset == 0
    assert entries_of("doorbell_handoff_claimed") == []

    assert {:ok, _seq} = Log.record_sync(:fleet_global_stop_lifted, %{"source" => "test"})

    assert {:ok, resumed} = DoorbellOutboxConsumer.drain(consumer)
    assert resumed.paused == false
    assert resumed.consumed == 3
    assert resumed.complete == true
  end

  test "a stop landing mid-pass halts at the next line, queued lines intact", %{
    outbox: outbox
  } do
    h1 = candidate_handoff("pull_request", pull_request(@sandbox, 74), "dlv-midstop-1")
    h2 = candidate_handoff("pull_request", pull_request(@sandbox, 75), "dlv-midstop-2")
    h3 = candidate_handoff("pull_request", pull_request(@sandbox, 76), "dlv-midstop-3")
    write_lines!(outbox, Enum.map([h1, h2, h3], &encode/1))
    line1_bytes = byte_size(encode(h1) <> "\n")

    stopping_callback = fn _config, trigger, assessment ->
      if trigger.identity == h1["trigger_id"] do
        {:ok, _seq} = Log.record_sync(:fleet_global_stop, %{"source" => "test-mid-pass"})
      end

      Map.merge(assessment.base, %{
        disposition: "accepted",
        effective_mode: "auto",
        accept_mode: "auto"
      })
    end

    consumer = start_consumer!(outbox, auto_ctx(admission: stopping_callback))

    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.consumed == 1
    assert summary.paused == true
    assert summary.offset == line1_bytes

    claimed = entries_of("doorbell_handoff_claimed") |> Enum.map(& &1["delivery_id"])
    assert claimed == ["dlv-midstop-1"]

    assert {:ok, _seq} = Log.record_sync(:fleet_global_stop_lifted, %{"source" => "test"})

    assert {:ok, resumed} = DoorbellOutboxConsumer.drain(consumer)
    assert resumed.consumed == 2
    assert resumed.complete == true
  end

  # ----------------------------------------------------------------
  # Poison lines and torn writes
  # ----------------------------------------------------------------

  test "undecodable and malformed lines are skipped, audited, and never wedge the drain", %{
    outbox: outbox
  } do
    good1 = candidate_handoff("pull_request", pull_request(@sandbox, 81), "dlv-skip-1")
    good2 = candidate_handoff("pull_request", pull_request(@sandbox, 82), "dlv-skip-2")

    lines = [
      encode(good1),
      "this is not json at all",
      encode(%{"schema" => "vaos-fleet.webhook-handoff.v1"}),
      encode(good2)
    ]

    write_lines!(outbox, lines)
    consumer = start_consumer!(outbox, auto_ctx())

    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.consumed == 2
    assert summary.skipped == 2
    assert summary.complete == true

    skips = entries_of("doorbell_outbox_line_skipped")
    assert Enum.map(skips, & &1["reason"]) == ["undecodable_line", "malformed_handoff"]
    assert Enum.all?(skips, &is_binary(&1["line_sha256"]))

    claimed = entries_of("doorbell_handoff_claimed") |> Enum.map(& &1["delivery_id"])
    assert claimed == ["dlv-skip-1", "dlv-skip-2"]
  end

  test "a torn trailing line is held back until its writer finishes it", %{outbox: outbox} do
    h1 = candidate_handoff("pull_request", pull_request(@sandbox, 83), "dlv-torn-1")
    h2 = candidate_handoff("pull_request", pull_request(@sandbox, 84), "dlv-torn-2")
    line1 = encode(h1) <> "\n"
    line2 = encode(h2) <> "\n"
    half = div(byte_size(line2), 2)

    File.write!(outbox, line1 <> binary_part(line2, 0, half))
    consumer = start_consumer!(outbox, auto_ctx())

    assert {:ok, first} = DoorbellOutboxConsumer.drain(consumer)
    assert first.consumed == 1
    assert first.offset == byte_size(line1)

    File.write!(outbox, binary_part(line2, half, byte_size(line2) - half), [:append])

    assert {:ok, second} = DoorbellOutboxConsumer.drain(consumer)
    assert second.consumed == 1
    assert second.complete == true
    assert second.offset == byte_size(line1) + byte_size(line2)
  end

  # ----------------------------------------------------------------
  # Audit fail-closed
  # ----------------------------------------------------------------

  test "with the audit log down the pass halts unadvanced, then completes on its return", %{
    audit_dir: audit_dir,
    outbox: outbox
  } do
    handoffs =
      for n <- 91..92 do
        candidate_handoff("pull_request", pull_request(@sandbox, n), "dlv-down-#{n}")
      end

    write_lines!(outbox, Enum.map(handoffs, &encode/1))
    consumer = start_consumer!(outbox, auto_ctx())

    stop_supervised!(Cybernetic.Audit.Log)

    assert {:ok, summary} = DoorbellOutboxConsumer.drain(consumer)
    assert summary.halted == :audit_unavailable
    assert summary.consumed == 0
    assert summary.offset == 0

    start_supervised!({Log, dir: audit_dir, name: Log})

    assert {:ok, resumed} = DoorbellOutboxConsumer.drain(consumer)
    assert resumed.consumed == 2
    assert resumed.complete == true

    AuditWait.await_counts!(%{"doorbell_handoff_claimed" => 2})
    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(audit_dir)
  end

  # ----------------------------------------------------------------
  # Decision 19, code-enforced (Leg CN)
  # ----------------------------------------------------------------

  test "the consumer refuses to start with the keyed policy shape", %{outbox: outbox} do
    {:ok, rules} = Rules.load()

    base = %{
      configs: [config(@sandbox, [:triage])],
      rules: rules,
      modes: %{},
      producing_repos: [@sandbox],
      now: @now
    }

    # The full keyed shape, and each key on its own,
    # under either key form — any of them parks key
    # material in the consumer's context (Leg CN: the
    # refusal is either-key, atom or string).
    for policy <- [
          %{envelope: envelope(), keys: @keys},
          %{keys: @keys},
          %{envelope: envelope()},
          %{"keys" => @keys},
          %{"envelope" => envelope()}
        ] do
      assert_raise ArgumentError, ~r/refuses the keyed policy shape/, fn ->
        DoorbellOutboxConsumer.start_link(
          path: outbox,
          context: Map.put(base, :policy, policy)
        )
      end
    end
  end
end
