defmodule Cybernetic.Goldrush.TripwireTest do
  @moduledoc """
  The T3 tripwire (UNI-asy3 closure follow-up,
  2026-12-25): a one-shot observe-mode alert on the
  first ORGANIC `:goldrush_batch_certified` record.
  The known exercise batch never fires; a
  post-enablement certification does — once, with
  the readback and the event-to-dispatch latency
  staged — and then the tripwire stands down.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.SpentVerification
  alias Cybernetic.Goldrush.Tripwire

  # ---------------------------------------------------------------
  # Synthetic chain builders (decoded-entry shape).
  # The exercise era (five items, 45, no caller
  # cycle), then the first live walk for batch
  # "feed-x" (2+1+1 = 4, committed_before 45 -> 49)
  # closed by the standing caller's cycle record at
  # seq 207 — the EraBoundary anchor.
  # ---------------------------------------------------------------

  defp entry(seq, type, payload, ts) do
    %{"seq" => seq, "type" => type, "payload" => payload, "ts" => ts}
  end

  defp creation(decision_seq, batch_id, signal_id, cost, committed_before, ts) do
    [
      entry(
        decision_seq,
        "goldrush_work_creation",
        %{
          "batch_id" => batch_id,
          "signal_id" => signal_id,
          "signal_version" => "v1",
          "decision" => "create_decided",
          "cost" => cost,
          "committed_before" => committed_before
        },
        ts
      ),
      entry(
        decision_seq + 1,
        "goldrush_work_item",
        %{
          "batch_id" => batch_id,
          "item_id" => "goldrush-work:#{signal_id}@v1",
          "signal_id" => signal_id,
          "signal_version" => "v1",
          "cost" => cost,
          "decision_seq" => decision_seq
        },
        ts
      )
    ]
  end

  defp exercise_entries do
    [
      {101, "ca-exercise-a", "ex-1", 10, 0},
      {103, "ca-exercise-a", "ex-2", 7, 10},
      {105, "ca-exercise-a", "ex-3", 3, 17},
      {107, "ca-exercise-k2", "ex-4", 5, 20},
      {109, "ca-exercise-b", "ex-5", 20, 25}
    ]
    |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
      creation(seq, batch, id, cost, before, "2026-12-21T00:00:00.000000Z")
    end)
  end

  defp anchor_walk do
    creations =
      [
        {201, "feed-x", "live-1", 2, 45},
        {203, "feed-x", "live-2", 1, 47},
        {205, "feed-x", "live-3", 1, 48}
      ]
      |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
        creation(seq, batch, id, cost, before, "2026-12-24T00:00:00.000000Z")
      end)

    creations ++
      [
        entry(
          207,
          "goldrush_caller_cycle",
          %{
            "batch_id" => "feed-x",
            "outcome" => "walk_completed",
            "created" => 3,
            "failures" => 0,
            "spent_before" => 45,
            "committed" => 49
          },
          "2026-12-24T00:00:10.000000Z"
        )
      ]
  end

  defp established_chain, do: exercise_entries() ++ anchor_walk()

  defp cert(seq, batch_id, ts, overrides \\ %{}) do
    payload =
      Map.merge(
        %{
          "batch_id" => batch_id,
          "candidates" => 3,
          "ranked" => 3,
          "refused" => 0,
          "walk" => "originated",
          "committed" => 4,
          "verified" => true
        },
        overrides
      )

    entry(seq, "goldrush_batch_certified", payload, ts)
  end

  # The anchor batch's own certification, recorded
  # BEFORE the anchor cycle (seq 199 < 207): the
  # exercise-era certification of this chain.
  defp anchor_cert, do: cert(199, "feed-x", "2026-12-24T00:00:01.000000Z")

  # ---------------------------------------------------------------
  # The organic batch: scored, walked by origination,
  # certified AFTER the anchor (seq 305 > 207), then
  # consumed by the standing caller and dispositioned.
  # Timestamps are spaced so every latency span is an
  # exact known number of milliseconds.
  # ---------------------------------------------------------------

  @organic "feed-organic-1"

  defp organic_scored do
    [
      entry(
        301,
        "goldrush_scoring_decision",
        %{
          "batch_id" => @organic,
          "signal_id" => "o-1",
          "signal_version" => "v1",
          "outcome" => "scored",
          "rank" => 1,
          "final_score" => 0.9,
          "contributions" => [%{"intensity" => 0.9}],
          "cost" => 2,
          "candidate_count" => 2,
          "ranked_count" => 2
        },
        "2026-12-25T10:00:00.000000Z"
      ),
      entry(
        302,
        "goldrush_scoring_decision",
        %{
          "batch_id" => @organic,
          "signal_id" => "o-2",
          "signal_version" => "v1",
          "outcome" => "scored",
          "rank" => 2,
          "final_score" => 0.5,
          "contributions" => [%{"intensity" => 0.5}],
          "cost" => 1,
          "candidate_count" => 2,
          "ranked_count" => 2
        },
        "2026-12-25T10:00:01.000000Z"
      ),
      entry(
        303,
        "goldrush_origination_decision",
        %{
          "batch_id" => @organic,
          "signal_id" => "o-1",
          "signal_version" => "v1",
          "rank" => 1,
          "score" => 0.9,
          "cost" => 2
        },
        "2026-12-25T10:00:02.000000Z"
      ),
      entry(
        304,
        "goldrush_origination_decision",
        %{
          "batch_id" => @organic,
          "signal_id" => "o-2",
          "signal_version" => "v1",
          "rank" => 2,
          "score" => 0.5,
          "cost" => 1
        },
        "2026-12-25T10:00:03.000000Z"
      )
    ]
  end

  defp organic_cert do
    cert(305, @organic, "2026-12-25T10:00:05.000000Z", %{
      "candidates" => 2,
      "ranked" => 2,
      "committed" => 3
    })
  end

  defp organic_consumption do
    creations =
      [
        {306, @organic, "o-1", 2, 49},
        {308, @organic, "o-2", 1, 51}
      ]
      |> Enum.flat_map(fn {seq, batch, id, cost, before} ->
        creation(seq, batch, id, cost, before, "2026-12-25T10:00:10.000000Z")
      end)

    creations ++
      [
        entry(
          310,
          "goldrush_caller_cycle",
          %{
            "batch_id" => @organic,
            "outcome" => "walk_completed",
            "created" => 2,
            "failures" => 0,
            "spent_before" => 49,
            "committed" => 52
          },
          "2026-12-25T10:00:12.000000Z"
        ),
        entry(
          311,
          "goldrush_caller_outbox_cursor",
          %{
            "item_id" => "goldrush-work:o-1@v1",
            "disposition" => "deferred_to_backstop",
            "offset" => 1
          },
          "2026-12-25T10:00:20.000000Z"
        ),
        entry(
          312,
          "goldrush_caller_outbox_cursor",
          %{
            "item_id" => "goldrush-work:o-2@v1",
            "disposition" => "deferred_to_backstop",
            "offset" => 2
          },
          "2026-12-25T10:00:21.000000Z"
        )
      ]
  end

  defp organic_chain(consumed?) do
    base = established_chain() ++ [anchor_cert()] ++ organic_scored() ++ [organic_cert()]
    if consumed?, do: base ++ organic_consumption(), else: base
  end

  # ---------------------------------------------------------------
  # Per-test tripwire state in its own tmp dir
  # ---------------------------------------------------------------

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "t3-tripwire-#{System.unique_integer([:positive])}-#{:erlang.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    {:ok,
     dir: dir,
     state_path: Path.join(dir, "tripwire.json"),
     events_path: Path.join(dir, "tripwire-events.jsonl")}
  end

  defp read_state!(state_path), do: state_path |> File.read!() |> Jason.decode!()

  defp read_events!(events_path) do
    events_path
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
  end

  defp opts(context), do: [state_path: context.state_path, events_path: context.events_path]

  # ---------------------------------------------------------------
  # (i) The exercise era never fires
  # ---------------------------------------------------------------

  test "baseline: the exercise-era certification is seen, classified exercise, and never fires",
       context do
    chain = established_chain() ++ [anchor_cert()]

    assert {:ok, result} = Tripwire.observe(chain, opts(context))
    assert result.outcome == :baseline
    assert result.seen == 1
    assert result.organic_seen == 0

    state = read_state!(context.state_path)
    assert [%{"batch_id" => "feed-x", "cert_seq" => 199, "classification" => "exercise"}] =
             state["seen"]

    assert state["fired"] == nil
    assert state["pending"] == nil
    refute File.exists?(context.events_path)
    refute File.exists?(Path.join(context.dir, "TRIPWIRE-REPORT.md"))

    # A second run over the same chain: still nothing.
    assert {:ok, %{outcome: :no_change}} = Tripwire.observe(chain, opts(context))
    refute File.exists?(context.events_path)
  end

  test "the disclosed exercise batch never fires, even certified after the anchor and consumed",
       context do
    # The registry limb: the batch id is the fleet's
    # disclosed exercise batch, so a late cert seq
    # cannot launder it into an organic one.
    registry_batch = "feed-14901-14904-9794"

    chain =
      established_chain() ++
        [
          cert(400, registry_batch, "2026-12-25T09:00:00.000000Z"),
          entry(
            410,
            "goldrush_caller_cycle",
            %{
              "batch_id" => registry_batch,
              "outcome" => "walk_completed",
              "created" => 3,
              "failures" => 0,
              "spent_before" => 49,
              "committed" => 53
            },
            "2026-12-25T09:01:00.000000Z"
          )
        ]

    assert {:ok, %{outcome: :baseline}} = Tripwire.observe(chain, opts(context))

    state = read_state!(context.state_path)

    assert [%{"batch_id" => ^registry_batch, "classification" => "exercise"}] = state["seen"]
    assert state["fired"] == nil
    refute File.exists?(context.events_path)
  end

  test "the real exercise batch id, certified pre-anchor, is exercise (limb 2 on the real id)",
       context do
    chain =
      established_chain() ++
        [cert(150, "feed-14901-14904-9794", "2026-12-21T09:21:39.674455Z")]

    assert {:ok, %{outcome: :baseline}} = Tripwire.observe(chain, opts(context))

    state = read_state!(context.state_path)

    assert [%{"batch_id" => "feed-14901-14904-9794", "classification" => "exercise"}] =
             state["seen"]

    assert state["fired"] == nil
    refute File.exists?(context.events_path)
  end

  test "a non-registry batch certified at a disclosed exercise seq is exercise (limb 3b)",
       context do
    # Seq 14911 is in Reconciliation's disclosed
    # exercise seqs (the real exercise batch's cert
    # seq). A different batch id certified AT that
    # seq — far above this chain's anchor (207), so
    # limb 2 passes — is still exercise by the seq
    # limb of the registry, even once consumed.
    chain =
      established_chain() ++
        [
          cert(14_911, "feed-other", "2026-12-25T09:00:00.000000Z"),
          entry(
            14_920,
            "goldrush_caller_cycle",
            %{
              "batch_id" => "feed-other",
              "outcome" => "walk_completed",
              "created" => 3,
              "failures" => 0,
              "spent_before" => 49,
              "committed" => 53
            },
            "2026-12-25T09:01:00.000000Z"
          )
        ]

    assert {:ok, %{outcome: :baseline}} = Tripwire.observe(chain, opts(context))

    state = read_state!(context.state_path)
    assert [%{"batch_id" => "feed-other", "cert_seq" => 14_911, "classification" => "exercise"}] =
             state["seen"]

    assert state["fired"] == nil
    refute File.exists?(context.events_path)
  end

  test "a certification with a non-integer seq is skipped, never persisted", context do
    malformed = %{
      "seq" => "not-an-integer",
      "type" => "goldrush_batch_certified",
      "payload" => %{"batch_id" => "feed-broken"},
      "ts" => "2026-12-25T09:00:00.000000Z"
    }

    chain = established_chain() ++ [malformed]

    assert {:ok, %{outcome: :baseline}} = Tripwire.observe(chain, opts(context))
    assert read_state!(context.state_path)["seen"] == []

    # And the state the module wrote is one it can
    # itself re-read: the next run is a clean
    # no-change, not an invalid-shape refusal.
    assert {:ok, %{outcome: :no_change}} = Tripwire.observe(chain, opts(context))
  end

  test "no established era: nothing is classified, nothing is written, nothing fires",
       context do
    chain = exercise_entries() ++ [cert(150, "feed-x", "2026-12-21T01:00:00.000000Z")]

    assert {:ok, result} = Tripwire.observe(chain, opts(context))
    assert result.outcome == :era_unestablished
    assert result.era == :absent
    refute File.exists?(context.state_path)
    refute File.exists?(context.events_path)
  end

  # ---------------------------------------------------------------
  # (ii) Pending, then the one-shot fire
  # ---------------------------------------------------------------

  test "an organic certification pends once, then fires on consumption with readback and latency",
       context do
    assert {:ok, %{outcome: :baseline}} =
             Tripwire.observe(established_chain() ++ [anchor_cert()], opts(context))

    # Certified after the anchor, not yet consumed:
    # pending, exactly one event.
    assert {:ok, result} = Tripwire.observe(organic_chain(false), opts(context))
    assert result.outcome == :pending
    assert result.batch_id == @organic
    assert result.cert_seq == 305

    assert [%{"kind" => "organic_batch_pending", "batch_id" => @organic}] =
             read_events!(context.events_path)

    state = read_state!(context.state_path)
    assert state["pending"]["batch_id"] == @organic
    assert state["fired"] == nil

    # Same chain again: still pending, no duplicate event.
    assert {:ok, %{outcome: :pending}} = Tripwire.observe(organic_chain(false), opts(context))
    assert length(read_events!(context.events_path)) == 1

    # Consumed: the tripwire fires.
    assert {:ok, result} = Tripwire.observe(organic_chain(true), opts(context))
    assert result.outcome == :fired

    fire = result.fire
    assert fire["batch_id"] == @organic
    assert fire["cert_seq"] == 305
    assert fire["certified_ts"] == "2026-12-25T10:00:05.000000Z"
    assert fire["at_baseline"] == false
    assert fire["consuming_cycle"]["seq"] == 310
    assert fire["consuming_cycle"]["created"] == 2
    assert length(fire["items"]) == 2
    assert length(fire["dispositions"]) == 2
    assert fire["readback"]["status"] == "ok"
    assert fire["readback"]["ranked"] == 2

    # Latency, from the fabricated chain timestamps:
    # event 10:00:00, certified 10:00:05, dispatch
    # (cycle) 10:00:12, last disposition 10:00:21.
    assert fire["latency_ms"]["event_to_certified"] == 5_000
    assert fire["latency_ms"]["certified_to_dispatch"] == 7_000
    assert fire["latency_ms"]["event_to_dispatch"] == 12_000
    assert fire["latency_ms"]["event_to_last_disposition"] == 21_000

    # The staged reports exist, in the state directory.
    report_md = Path.join(context.dir, "TRIPWIRE-REPORT.md")
    report_json = Path.join(context.dir, "tripwire-report.json")
    assert File.read!(report_md) =~ @organic
    assert File.read!(report_md) =~ "12"
    assert %{"kind" => "t3_tripwire_fire", "batch_id" => @organic} =
             report_json |> File.read!() |> Jason.decode!()

    # Two events total: pending, then fired.
    assert [
             %{"kind" => "organic_batch_pending"},
             %{"kind" => "tripwire_fired", "batch_id" => @organic, "event_to_dispatch_ms" => 12_000}
           ] = read_events!(context.events_path)

    state = read_state!(context.state_path)
    assert state["fired"]["batch_id"] == @organic
    assert state["pending"] == nil

    # One-shot: a further run stands down and
    # appends nothing.
    report_before = File.read!(report_md)
    assert {:ok, %{outcome: :already_fired, batch_id: @organic}} =
             Tripwire.observe(organic_chain(true), opts(context))

    assert length(read_events!(context.events_path)) == 2
    assert File.read!(report_md) == report_before
  end

  test "an organic batch already landed and consumed before the first run fires at baseline",
       context do
    assert {:ok, result} = Tripwire.observe(organic_chain(true), opts(context))
    assert result.outcome == :fired
    assert result.fire["at_baseline"] == true
    assert result.fire["latency_ms"]["event_to_dispatch"] == 12_000

    state = read_state!(context.state_path)
    assert state["fired"]["batch_id"] == @organic

    assert [%{"kind" => "tripwire_fired"}] = read_events!(context.events_path)
  end

  test "a readback that RAISES is recorded as a readback error and the fire still happens",
       context do
    # A malformed origination record (payload not a
    # map) makes verify_against_decisions raise
    # BadMapError inside the readback. The readback's
    # own rescue records it; the fire is not vetoed.
    malformed =
      entry(313, "goldrush_origination_decision", ["not-a-map"], "2026-12-25T10:00:04.000000Z")

    chain = organic_chain(true) ++ [malformed]

    assert {:ok, result} = Tripwire.observe(chain, opts(context))
    assert result.outcome == :fired
    assert result.fire["readback"]["status"] == "error"

    # The error must be the RESCUE path's, not an
    # ordinary {:error, _} return: the encoded reason
    # is the {:readback_raised, struct, message}
    # tuple.
    assert %{"t" => [%{"a" => "readback_raised"} | _rest]} = result.fire["readback"]["error"]
    assert File.exists?(Path.join(context.dir, "TRIPWIRE-REPORT.md"))
  end

  test "an earlier organic batch stuck unconsumed does not block a later batch's fire",
       context do
    # Batch A (the @organic builders): certified,
    # but its only cycle reports failures — never
    # consumed under the caller's completion
    # definition. Batch B: certified later, fully
    # consumed. The tripwire fires on B and names A.
    a_failed_cycle =
      entry(
        310,
        "goldrush_caller_cycle",
        %{
          "batch_id" => @organic,
          "outcome" => "walk_completed",
          "created" => 1,
          "failures" => 2,
          "spent_before" => 49,
          "committed" => 51
        },
        "2026-12-25T10:00:12.000000Z"
      )

    b = "feed-organic-2"

    b_chain =
      [
        entry(
          401,
          "goldrush_scoring_decision",
          %{
            "batch_id" => b,
            "signal_id" => "p-1",
            "signal_version" => "v1",
            "outcome" => "scored",
            "rank" => 1,
            "final_score" => 0.8,
            "contributions" => [%{"intensity" => 0.8}],
            "cost" => 2,
            "candidate_count" => 1,
            "ranked_count" => 1
          },
          "2026-12-25T11:00:00.000000Z"
        ),
        entry(
          402,
          "goldrush_origination_decision",
          %{
            "batch_id" => b,
            "signal_id" => "p-1",
            "signal_version" => "v1",
            "rank" => 1,
            "score" => 0.8,
            "cost" => 2
          },
          "2026-12-25T11:00:01.000000Z"
        ),
        cert(405, b, "2026-12-25T11:00:05.000000Z", %{
          "candidates" => 1,
          "ranked" => 1,
          "committed" => 2
        })
      ] ++
        creation(406, b, "p-1", 2, 49, "2026-12-25T11:00:10.000000Z") ++
        [
          entry(
            410,
            "goldrush_caller_cycle",
            %{
              "batch_id" => b,
              "outcome" => "walk_completed",
              "created" => 1,
              "failures" => 0,
              "spent_before" => 49,
              "committed" => 51
            },
            "2026-12-25T11:00:12.000000Z"
          )
        ]

    chain =
      established_chain() ++
        [anchor_cert()] ++ organic_scored() ++ [organic_cert(), a_failed_cycle] ++ b_chain

    assert {:ok, result} = Tripwire.observe(chain, opts(context))
    assert result.outcome == :fired
    assert result.fire["batch_id"] == b
    assert result.fire["readback"]["status"] == "ok"

    assert [%{"batch_id" => @organic, "cert_seq" => 305}] =
             result.fire["earlier_unconsumed_organic"]

    # The state keeps naming A as the pending
    # (earliest unconsumed) batch after the fire.
    state = read_state!(context.state_path)
    assert state["pending"]["batch_id"] == @organic
    assert state["fired"]["batch_id"] == b
  end

  test "a readback failure is recorded in the fire record and does not suppress the fire",
       context do
    # Tamper: o-1's recorded final score no longer
    # recomputes from its contributions.
    tampered =
      Enum.map(organic_chain(true), fn
        %{"seq" => 301} = entry ->
          put_in(entry, ["payload", "final_score"], 0.7)

        entry ->
          entry
      end)

    assert {:ok, result} = Tripwire.observe(tampered, opts(context))
    assert result.outcome == :fired
    assert result.fire["readback"]["status"] == "error"
    assert File.exists?(Path.join(context.dir, "TRIPWIRE-REPORT.md"))
  end

  # ---------------------------------------------------------------
  # (iii) Fail-closed state posture
  # ---------------------------------------------------------------

  test "corrupt state: an error, the file byte-identical, nothing fabricated", context do
    File.write!(context.state_path, "not json at all {{{")

    assert {:error, {:tripwire_state_unreadable, _detail}} =
             Tripwire.observe(organic_chain(true), opts(context))

    assert File.read!(context.state_path) == "not json at all {{{"
    refute File.exists?(context.events_path)
  end

  test "wrong-shape state: an error, nothing written", context do
    contents = Jason.encode!(%{"version" => 99, "seen" => "nope"})
    File.write!(context.state_path, contents)

    assert {:error, {:tripwire_state_unreadable, :invalid_shape}} =
             Tripwire.observe(established_chain(), opts(context))

    assert File.read!(context.state_path) == contents
    refute File.exists?(context.events_path)
  end

  test "missing state with a non-empty events file behind it is an error, not a baseline",
       context do
    File.write!(context.events_path, "{\"kind\":\"tripwire_fired\"}\n")

    assert {:error, {:tripwire_state_unreadable, :state_missing_events_present}} =
             Tripwire.observe(established_chain(), opts(context))

    refute File.exists?(context.state_path)
  end

  test "no state path configured: an error, never a silent pass" do
    previous = Application.get_env(:cybernetic, :goldrush_tripwire_state_path)
    Application.delete_env(:cybernetic, :goldrush_tripwire_state_path)

    on_exit(fn ->
      if previous, do: Application.put_env(:cybernetic, :goldrush_tripwire_state_path, previous)
    end)

    assert {:error, :tripwire_state_path_unconfigured} = Tripwire.observe(established_chain(), [])
  end

  test "observe_current with no audit log running is an error, never a pass", context do
    assert {:error, :audit_unavailable} = Tripwire.observe_current(state_path: context.state_path)
    refute File.exists?(context.state_path)
  end

  # ---------------------------------------------------------------
  # (iv) The wiring: SpentVerification carries the
  # tripwire, non-gating, and the tripwire mutates
  # nothing on the chain
  # ---------------------------------------------------------------

  defp start_log! do
    dir =
      Path.join(
        System.tmp_dir!(),
        "t3-tripwire-log-#{System.unique_integer([:positive])}-#{:erlang.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
      File.rm(Log.checkpoint_path(dir))
    end)

    dir
  end

  defp record_creation!(batch_id, signal_id, cost, committed_before) do
    {:ok, decision_seq} =
      Log.record_sync(:goldrush_work_creation, %{
        batch_id: batch_id,
        signal_id: signal_id,
        signal_version: "v1",
        decision: :create_decided,
        cost: cost,
        committed_before: committed_before,
        repo: "example-repo"
      })

    {:ok, item_seq} =
      Log.record_sync(:goldrush_work_item, %{
        batch_id: batch_id,
        item_id: "goldrush-work:#{signal_id}@v1",
        signal_id: signal_id,
        signal_version: "v1",
        cost: cost,
        decision_seq: decision_seq
      })

    {decision_seq, item_seq}
  end

  defp snapshot_tree(dir) do
    dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(&File.regular?/1)
    |> Map.new(fn path ->
      {Path.relative_to(path, dir), :crypto.hash(:sha256, File.read!(path))}
    end)
  end

  test "observe_current over the running log mutates nothing on the chain", context do
    audit_dir = start_log!()

    for {batch, id, cost, before} <- [
          {"ca-exercise-a", "ex-1", 10, 0},
          {"ca-exercise-a", "ex-2", 7, 10},
          {"ca-exercise-a", "ex-3", 3, 17},
          {"ca-exercise-k2", "ex-4", 5, 20},
          {"ca-exercise-b", "ex-5", 20, 25}
        ] do
      record_creation!(batch, id, cost, before)
    end

    record_creation!("feed-x", "live-1", 2, 45)
    record_creation!("feed-x", "live-2", 1, 47)
    record_creation!("feed-x", "live-3", 1, 48)

    {:ok, _anchor_seq} =
      Log.record_sync(:goldrush_caller_cycle, %{
        batch_id: "feed-x",
        outcome: :walk_completed,
        created: 3,
        failures: 0,
        spent_before: 45,
        committed: 49
      })

    before = snapshot_tree(audit_dir)
    entries_before = Log.entries_between()

    assert {:ok, result} = Tripwire.observe_current(state_path: context.state_path)
    assert result.outcome == :baseline

    assert snapshot_tree(audit_dir) == before
    assert Log.entries_between() == entries_before
    assert File.exists?(context.state_path)
  end

  test "verify() carries the tripwire outcome and a tripwire error does not gate it", context do
    audit_dir = start_log!()

    for {batch, id, cost, before} <- [
          {"ca-exercise-a", "ex-1", 10, 0},
          {"ca-exercise-a", "ex-2", 7, 10},
          {"ca-exercise-a", "ex-3", 3, 17},
          {"ca-exercise-k2", "ex-4", 5, 20},
          {"ca-exercise-b", "ex-5", 20, 25}
        ] do
      record_creation!(batch, id, cost, before)
    end

    record_creation!("feed-x", "live-1", 2, 45)
    record_creation!("feed-x", "live-2", 1, 47)
    record_creation!("feed-x", "live-3", 1, 48)

    {:ok, _anchor_seq} =
      Log.record_sync(:goldrush_caller_cycle, %{
        batch_id: "feed-x",
        outcome: :walk_completed,
        created: 3,
        failures: 0,
        spent_before: 45,
        committed: 49
      })

    # The reconciliation record verify() cross-checks
    # against: written through the module's own
    # record path, as the live chain's was.
    assert {:ok, :recorded, _info} =
             Cybernetic.Goldrush.SpendReconciled.record_current()

    # Point the tripwire at this test's state path:
    # a clean baseline rides the report.
    previous = Application.get_env(:cybernetic, :goldrush_tripwire_state_path)
    Application.put_env(:cybernetic, :goldrush_tripwire_state_path, context.state_path)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:cybernetic, :goldrush_tripwire_state_path, previous),
        else: Application.delete_env(:cybernetic, :goldrush_tripwire_state_path)
    end)

    assert {:ok, report} = SpentVerification.verify()
    assert report.tripwire.outcome == :baseline
    assert report.spent == 4

    # Corrupt the tripwire state: the error rides the
    # report; the verification still passes.
    File.write!(context.state_path, "corrupt {{{")

    assert {:ok, report2} = SpentVerification.verify()
    assert report2.tripwire.outcome == :error
    assert report2.spent == 4

    _ = audit_dir
  end
end
