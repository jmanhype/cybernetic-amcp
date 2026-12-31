defmodule Cybernetic.Goldrush.WorkCreation do
  @moduledoc """
  GoldRush work creation under the ceiling (B3 UNI-eubx,
  Leg BZ 2026-12-21): the built route that turns a ranked,
  originated signal into an actual work item through the
  existing admission stack — under cap, with dedupe and an
  envelope check per creation. UNI-eubx inherited this
  scope from UNI-g647 under Decision 16 (Jay's ruling,
  2026-12-21); "live (non-shadow) mode" went to UNI-asy3
  and is NOT here.

  ## Shadow-first construction

  `Cybernetic.Goldrush.Origination` decides in shadow and
  creates nothing, by construction. This module is the
  creation path proper, and it is built the way the
  fleet's intake is built (see
  `Cybernetic.Workloads.SDLC.Intake`'s observe
  integrity): **by default it hands the item to no one.**
  A creation is "real" in exactly two audited records —
  the creation decision and the work-item record (below)
  — unless the context carries a `:sink`, a 1-arity
  function the CALLER supplies to hand each created item
  to the existing intake/work machinery. The sink is the
  boot-path/exercise-path seam, exactly as Intake's
  `:admission` callback is: this module never invents
  one, no config in this kit supplies one, and the
  summary reports `mode: :shadow` when none was carried
  and `mode: :sink` when one was. Turning creation into
  a running, sink-wired behaviour is UNI-asy3's cutover,
  which remains Jay-gated; nothing here performs it.

  ## State is derived from the chain, never from process memory

  The budget already spent and the set of versions
  already created are folded from the audit chain at the
  start of every call: `spent` is the sum of `cost` over
  the LIVE-ERA `:goldrush_work_item` records — the era
  split of Decision 21 (2026-12-24), derived by
  `Cybernetic.Goldrush.EraBoundary` from the standing
  caller's first creating cycle; exercise-era items
  before the boundary are proof history and do not
  count against the ceiling, and when the boundary
  cannot be established the fold falls back to the
  chain-wide sum — and the created set is ALL item
  records' `{signal_id, signal_version}` pairs, both
  eras, so dedupe never weakens under the split. A daemon restart, a fresh caller process, or a
  second caller therefore sees the same cap and the same
  dedupe truth — the property UNI-eubx's acceptance
  needs and the ScoringFeed's in-process `spent` carry
  (Leg BR, disclosed there) does not have. The caller's
  context carries the `ceiling` and the fleet `seen` set
  (the SeenSet remains the SDLC-side seen/attempted
  authority, consulted as an additional dedupe source);
  it does NOT carry a spent figure — a caller-supplied
  spent would be process memory wearing a chain costume.

  ## The walk

  Signals are walked in the one total order scorer,
  shadow walk, and read-back share (score descending,
  signal id ascending, signal version ascending). For
  each signal, in order:

  1. **Kill fence, rechecked before EVERY decision**
     (inherited requirement #3 — the shadow walk checks
     once per batch; a path that creates real work
     rechecks per decision, so a kill landing mid-batch
     halts creation at the next signal). The fence state
     is read from the widening ledger's ETS table for
     the origination scope (`Origination.scope/0` — the
     same scope UNI-j0h2's kill control fences):
     - table missing ⇒ **fail-closed**: one run-level
       record (`decision: :refused`,
       `reason: :fence_table_missing`) and
       `{:error, :fence_unavailable}`. The shadow walk
       may treat a missing table as "not fenced" (it
       creates nothing; `Widening.fenced?/1` documents
       that posture for its own seam); a creation path
       whose kill switch cannot even be read does not
       create. This is the named missing-table case the
       g647 seats asked to see asserted (residual #4 /
     5′), asserted here where it can do harm.
     - fenced ⇒ one run-level record
       (`decision: :killed`) and
       `{:error, :goldrush_killed}`; decisions already
       recorded stand, no later signal is decided.
     The context may carry `:fence_check`, a 0-arity
     function returning `:ok | :killed | :unavailable`,
     in place of the ETS read — an ops/test seam for
     callers that mediate the fence themselves; absent,
     the ETS read above is the check.
  2. **Shape.** A signal that is not a map with a binary
     `:id`, a numeric `:score`, and a positive-integer
     `:cost` is refused per-signal
     (`decision: :refused`, `reason: :invalid_signal`),
     consuming no budget (the shadow walk's rule,
     unchanged).
  3. **Dedupe, in order:** the same identity+version
     already created in THIS batch
     (`:dedupe_skip/:created_this_batch`); another
     version of an id already claimed in this batch
     (step 4's claim rule,
     `:dedupe_skip/:other_version_in_batch`); the
     SeenSet suppresses the current version
     (`:dedupe_skip/:already_seen`); the chain's created
     set already holds it
     (`:dedupe_skip/:already_created` — the restart-safe
     source).
  4. **Two versions of one item in one batch**
     (inherited requirement #2 — the decision the g647
     seats left to the live path): **the first validly
     shaped signal for an id, in rank order, claims the
     id for the batch — whatever its own outcome (create,
     dedupe skip, deferral, envelope refusal, sink
     failure) — and any other version of the same id in
     the same batch is skipped**
     (`:dedupe_skip/:other_version_in_batch`). Only the
     claiming signal can create for its id. A batch is
     one snapshot of the world; two versions in it are
     the same work item seen twice, and a creation path
     that created both would double-create the work —
     including the quieter double-create where the
     first version's skip or deferral leaves the id open
     and an older version creates behind it. The claim
     closes that: an id's outcome for the batch is its
     first signal's outcome. The shadow walk originates
     both (a decision is cheap); creation is not a
     decision. Across batches the rule is the SeenSet's
     redrive rule, unchanged: a version the chain has
     not created creates fresh, even when an older
     version stands created.
  5. **Ceiling.** `spent` (chain) plus the cost of every
     item created so far in this batch plus this signal's
     cost must not exceed the ceiling, or the signal
     defers (`:over_ceiling_defer`) and the walk
     continues — a cheaper lower-ranked signal may still
     fit. The cap is hard: no partial creation, no
     over-commit, and deferral records no created state
     against the signal.
  6. **Envelope check, per creation.** Before any
     creation, the signal is checked against the signed
     autonomy envelope through
     `Cybernetic.Trust.EnvelopePolicy.decide/4` — the
     B1 gate, used exactly as the doorbell path uses it
     (Leg BP): the context's `:policy` material
     (`%{envelope: envelope, keys: keys}`) decides the
     request `%{"action" => "read_only", "repo" => repo}`
     where `repo` is the signal's `:repo`. The envelope's
     grants are repo-scoped, so a signal that names no
     repo (not a binary, empty, or over 256 bytes) has
     nothing to check against and is refused per-signal
     (`:refused/:envelope_unavailable`) — fail-closed,
     audited. A refused verdict is refused per-signal
     (`:refused/:envelope_refused`) with the receipt's
     `decision_id` recorded; the walk continues (another
     signal's repo may be granted). The receipt itself is
     deterministic from its `decision_id`, as the
     doorbell path relies on. Policy material is
     REQUIRED context: a context without a well-shaped
     `:policy` is an invalid context (step 0 below) —
     creation with no envelope to check against is the
     one configuration this path refuses to exist in.

  ## The receipt-feed policy shape (Decision 19/20)

  The keyed shape above is the operator/test seam: it
  holds the envelope and the verification keys in the
  caller. The daemon never holds either (Decision 19,
  Jay's ruling 2026-12-23: the daemon stays keyless),
  so the standing caller carries the second shape —
  `%{receipt_path: path, envelope_hash: hash,
  fleet_owner: owner}` (optional `:max_age_seconds`,
  default 3600) — the Decision 19 receipt feed, exactly
  as the doorbell consumer carries it. The key-holding
  side decides `%{"action" => "read_only", "repo" =>
  repo}` once, appends the decision to the chain, and
  publishes the receipt; this path consumes it:

  - **Resolution, once per call, before the walk.**
    The receipt file is read fresh and re-validated
    exactly as `DoorbellIntake` validates its feed:
    wire shape (`EnvelopePolicy.validate_receipt/1`
    with the producer's `audit_seq`/`ok` extras
    dropped), action `read_only`, the configured
    envelope hash, a `decided_at` inside the freshness
    bound (−60 s of future skew, at most
    `max_age_seconds` old — the bound itself is
    shape-validated in the context, because an
    unguarded bound fails open under Erlang term
    order, the Leg CN lesson), and chain provenance:
    the whole chain verifies, and the
    `:envelope_policy_decision` entry at the receipt's
    `audit_seq` carries the same `decision_id` and
    `receipt_hash`. Any failure is no decision at all:
    ONE run-level record (`decision: :refused`,
    `reason: :policy_unavailable`, the suppressed
    signal count, no envelope fields — there is no
    envelope decision to cite) and
    `{:error, :policy_unavailable}`; if even that
    record cannot land, `{:error, :audit_unavailable}`.
    The refusal is audited, never silent — this path's
    requirement #1 posture — but no policy decision is
    fabricated for a feed that never decided.
  - **Per signal, the standing decision binds.** The
    producer decided ONE repo (the receipt's `repo`,
    in the canonical name the envelope grants); a
    signal naming any other repo — or none — has no
    applicable decision and refuses per-signal
    (`:refused/:envelope_unavailable`). A receipt
    whose verdict is not `approved` refuses per-signal
    (`:refused/:envelope_refused`) with its
    `decision_id` recorded, as the keyed path does.
    An approved receipt creates with its own
    `decision_id`, `verdict`, and `envelope_hash` on
    the creation records — the same fields the keyed
    path records from its per-signal receipt, so the
    chain's account of a creation does not depend on
    which seam produced its decision.
  - **Freshness is per call.** Resolution happens at
    the start of every `create_work/2` call, so a
    standing caller that calls per batch never creates
    on a receipt older than the bound plus one batch's
    walk. The standing refresher that keeps the feed
    fresh is the caller's wiring, not this module's.
  7. **Creation, audited before the item exists.** The
     creation decision is appended via
     `Audit.Log.record_sync/3` (type
     `:goldrush_work_creation`, `decision:
     :create_decided`, carrying the envelope
     `decision_id` and verdict) BEFORE the item is
     created; if that record cannot land, the walk halts
     with `{:error, :audit_unavailable}` and the item is
     NOT created — an unaudited creation is never
     claimed. The sink (if any) is then called; a sink
     error records `:create_failed`
     (`reason: :sink_failed`), commits no cost, and the
     walk continues — the decision record stands as the
     audit of the attempt, and a later call may create
     the item, since the chain's created set (the dedupe
     truth) never gained it. Finally the work item
     itself is appended (type `:goldrush_work_item`,
     carrying the decision record's seq as
     `decision_seq`); if THAT record cannot land the
     walk halts with `{:error, :audit_unavailable}` —
     in shadow mode the record is the item, so the two
     cannot diverge; with a sink, the divergence is the
     `timeout_may_have_landed` class the fleet already
     names, and the error return discloses it rather
     than claiming the creation.

  ## Invalid context is audited (inherited requirement #1)

  The shadow walk's one traceless refusal is its invalid
  context: nothing is recorded, because a shadow decision
  that never happened harms no one. A creation path does
  not get that pass. When the context is not a
  ceiling/seen/policy triple of the right shapes,
  `create_work/2` first appends ONE run-level record
  (`:goldrush_work_creation`, `decision: :refused`,
  `reason: :invalid_context`, with the suppressed signal
  count) and only then returns
  `{:error, :invalid_context}`; if even that record
  cannot land, the return is
  `{:error, :audit_unavailable}` — the refusal is
  either audited or reported as unauditable, never
  silent.

  ## Audit payload discipline

  Records carry only bounded derivations: the signal's
  identity key and version (the SeenSet's derivations),
  its score, cost, and repo, the decision, the reason,
  the ceiling, the committed total before the decision,
  and — on envelope-checked decisions — the envelope
  receipt's `decision_id` and verdict. No title, body,
  or other sender content is recorded, here as in the
  shadow walk. When the context carries a `:batch_id`
  (the scoring batch this walk was fed from, UNI-x49v),
  every record carries it, so the scoring read-back can
  scope its cross-check to exactly this walk.

  ## What this is not

  - Not the live flip: this module wires no sink of
    its own. The standing caller
    (`Cybernetic.Goldrush.CreationCaller`, UNI-asy3
    wiring leg, 2026-12-24, under Decision 20) supplies
    one under its own enablement gate; nothing here
    performs or bypasses that gate.
  - Not the kill switch: UNI-j0h2 owns it; this path
    honors the same fence the shadow walk honors, and
    adds no kill surface.
  - Not scoring: UNI-x49v owns it; signals arrive
    ranked, the score is recorded, not computed.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.Origination
  alias Cybernetic.Goldrush.Widening
  alias Cybernetic.Trust.EnvelopePolicy
  alias Cybernetic.Workloads.SDLC.SeenSet

  @decision_type :goldrush_work_creation
  @item_type :goldrush_work_item
  @max_repo_bytes 256

  @type signal :: Origination.signal()

  @type context :: %{
          required(:ceiling) => non_neg_integer(),
          required(:seen) => SeenSet.t(),
          required(:policy) =>
            %{envelope: map(), keys: map()}
            | %{
                optional(:max_age_seconds) => non_neg_integer(),
                receipt_path: binary(),
                envelope_hash: binary(),
                fleet_owner: binary()
              },
          optional(atom()) => term()
        }

  @type decision :: %{
          signal_id: binary() | nil,
          signal_version: binary() | nil,
          rank: pos_integer(),
          score: number() | nil,
          cost: pos_integer() | nil,
          repo: binary() | nil,
          decision:
            :created
            | :dedupe_skip
            | :over_ceiling_defer
            | :refused
            | :create_failed,
          reason: atom() | nil,
          committed_before: non_neg_integer(),
          envelope_decision_id: binary() | nil
        }

  @type work_item :: %{
          item_id: binary(),
          signal_id: binary(),
          signal_version: binary(),
          repo: binary(),
          score: number(),
          cost: pos_integer()
        }

  @type summary :: %{
          mode: :shadow | :sink,
          ceiling: non_neg_integer(),
          spent_before: non_neg_integer(),
          committed: non_neg_integer(),
          created: [work_item()],
          decisions: [decision()]
        }

  @doc """
  Create work for a batch of ranked signals under the
  ceiling (see the moduledoc for the walk). Returns
  `{:ok, summary}` with one decision per signal in rank
  order; `{:error, :goldrush_killed}` when the kill
  fence stands at a per-decision recheck (a run-level
  record is written; earlier decisions stand);
  `{:error, :fence_unavailable}` when the fence table
  does not exist at a recheck (run-level record
  written); `{:error, :audit_unavailable}` when a record
  could not be made durable (the walk stops; no
  unaudited creation is claimed); or
  `{:error, :invalid_context}` when the context is not
  of the right shapes (the refusal itself is recorded
  first — see the moduledoc); or
  `{:error, :policy_unavailable}` when the context
  carries the receipt-feed policy shape and the feed
  cannot be resolved into a chain-bound decision (the
  refusal itself is recorded first — see the
  moduledoc's receipt-feed section).
  """
  @spec create_work([signal()], context()) ::
          {:ok, summary()}
          | {:error,
             :goldrush_killed
             | :fence_unavailable
             | :audit_unavailable
             | :invalid_context
             | :policy_unavailable}
  def create_work(signals, context) when is_list(signals) do
    case validate_context(context) do
      {:ok, parsed} ->
        if Process.whereis(Log) == nil do
          {:error, :audit_unavailable}
        else
          walk(signals, parsed)
        end

      :error ->
        audited_invalid_context(length(signals), context)
    end
  end

  # A call whose signals are not even a list is still an
  # invalid-context refusal, and requirement #1 audits it
  # like any other: the suppressed count is nil (a
  # non-list has no count), the record lands first, and
  # an unauditable refusal reports :audit_unavailable.
  def create_work(_signals, context), do: audited_invalid_context(nil, context)

  # Requirement #1: the refusal is audited before it is
  # returned. If the audit itself is down, that is the
  # answer instead.
  defp audited_invalid_context(suppressed, context) do
    record = %{
      mode: mode_of(context),
      scope: Origination.scope(),
      decision: :refused,
      reason: :invalid_context,
      signals_suppressed: suppressed,
      ceiling: nil,
      committed_before: nil
    }

    case safe_record_sync(@decision_type, record) do
      {:ok, _seq} -> {:error, :invalid_context}
      {:error, _reason} -> {:error, :audit_unavailable}
    end
  end

  # ----------------------------------------------------------------
  # The walk
  # ----------------------------------------------------------------

  defp walk(signals, parsed) do
    case resolve_feed_policy(parsed) do
      {:ok, parsed} -> walk_resolved(signals, parsed)
      {:error, :policy_unavailable} -> audited_policy_unavailable(length(signals), parsed)
    end
  end

  # The receipt-feed refusal is audited before it is
  # returned, like the invalid-context refusal: ONE
  # run-level record naming the unavailable policy and
  # the suppressed signal count, with no envelope
  # fields — the feed produced no decision to cite.
  # If the record cannot land, the answer is the
  # audit's unavailability instead.
  defp audited_policy_unavailable(suppressed, parsed) do
    record =
      %{
        mode: parsed.mode,
        scope: Origination.scope(),
        decision: :refused,
        reason: :policy_unavailable,
        signals_suppressed: suppressed,
        ceiling: parsed.ceiling,
        committed_before: nil
      }
      |> put_batch_id(parsed.batch_id)

    case safe_record_sync(@decision_type, record) do
      {:ok, _seq} -> {:error, :policy_unavailable}
      {:error, _reason} -> {:error, :audit_unavailable}
    end
  end

  defp walk_resolved(signals, parsed) do
    {spent, created_set} = chain_state()

    ranked =
      signals
      |> Enum.with_index(1)
      |> Enum.sort_by(fn {signal, _index} -> rank_key(signal) end)
      |> Enum.with_index(1)
      |> Enum.map(fn {{signal, _input_index}, rank} -> {signal, rank} end)

    initial = %{
      committed: spent,
      spent_before: spent,
      created_set: created_set,
      created_pairs: MapSet.new(),
      claimed_ids: MapSet.new(),
      created: [],
      decisions: []
    }

    result =
      Enum.reduce_while(ranked, initial, fn {signal, rank}, acc ->
        case step(signal, rank, acc, parsed) do
          {:cont, acc} -> {:cont, acc}
          {:halt, error} -> {:halt, error}
        end
      end)

    case result do
      {:error, _reason} = error ->
        error

      acc ->
        {:ok,
         %{
           mode: parsed.mode,
           ceiling: parsed.ceiling,
           spent_before: acc.spent_before,
           committed: acc.committed,
           created: Enum.reverse(acc.created),
           decisions: Enum.reverse(acc.decisions)
         }}
    end
  end

  # One signal's full step: fence recheck, shape, dedupe,
  # batch-version rule, ceiling, envelope, audited
  # creation. Every branch either records its decision
  # and continues, or halts the walk with the error the
  # moduledoc names.
  defp step(signal, rank, acc, parsed) do
    case fence_state(parsed) do
      :killed ->
        run_level_refusal(:killed, :goldrush_killed, acc, parsed, {:error, :goldrush_killed})

      :unavailable ->
        run_level_refusal(
          :refused,
          :fence_table_missing,
          acc,
          parsed,
          {:error, :fence_unavailable}
        )

      :ok ->
        decide(signal, rank, acc, parsed)
    end
  end

  defp run_level_refusal(decision, reason, acc, parsed, error) do
    record =
      %{
        mode: parsed.mode,
        scope: Origination.scope(),
        decision: decision,
        reason: reason,
        signals_suppressed: nil,
        ceiling: parsed.ceiling,
        committed_before: acc.committed
      }
      |> put_batch_id(parsed.batch_id)

    case safe_record_sync(@decision_type, record) do
      {:ok, _seq} -> {:halt, error}
      {:error, _reason} -> {:halt, {:error, :audit_unavailable}}
    end
  end

  defp decide(signal, rank, acc, parsed) do
    base = %{
      signal_id: nil,
      signal_version: nil,
      rank: rank,
      score: nil,
      cost: nil,
      repo: nil,
      decision: :refused,
      reason: :invalid_signal,
      committed_before: acc.committed,
      envelope_decision_id: nil
    }

    if valid_signal?(signal) do
      id = SeenSet.key(signal)
      version = SeenSet.version(signal)

      base = %{
        base
        | signal_id: id,
          signal_version: version,
          score: signal.score,
          cost: signal.cost,
          repo: repo_of(signal)
      }

      cond do
        # The same pair twice in one batch: the first
        # occurrence's outcome stands; this one names the
        # batch as its skip reason.
        MapSet.member?(acc.created_pairs, {id, version}) ->
          record_decision(%{base | decision: :dedupe_skip, reason: :created_this_batch}, acc, parsed)

        # Requirement #2's claim rule: the first validly
        # shaped signal for an id claims the id for the
        # batch, WHATEVER its outcome (below). Any other
        # version arriving after the claim skips here.
        MapSet.member?(acc.claimed_ids, id) ->
          record_decision(
            %{base | decision: :dedupe_skip, reason: :other_version_in_batch},
            acc,
            parsed
          )

        true ->
          # Claim the id for the batch before any outcome
          # is decided, so a dedupe skip, a deferral, an
          # envelope refusal, or a sink failure on this
          # signal can never leave the id open for a
          # second version to create behind it.
          acc = %{acc | claimed_ids: MapSet.put(acc.claimed_ids, id)}
          decide_claimed(base, signal, acc, parsed)
      end
    else
      record_decision(base, acc, parsed)
    end
  end

  # The claimed signal's own gauntlet: SeenSet dedupe,
  # chain dedupe, ceiling, envelope, creation — in that
  # order, each audited.
  defp decide_claimed(base, signal, acc, parsed) do
    id = base.signal_id
    version = base.signal_version

    cond do
      not SeenSet.offer?(parsed.seen, signal) ->
        record_decision(%{base | decision: :dedupe_skip, reason: :already_seen}, acc, parsed)

      MapSet.member?(acc.created_set, {id, version}) ->
        record_decision(%{base | decision: :dedupe_skip, reason: :already_created}, acc, parsed)

      acc.committed + signal.cost > parsed.ceiling ->
        record_decision(
          %{base | decision: :over_ceiling_defer, reason: :exceeds_budget_ceiling},
          acc,
          parsed
        )

      true ->
        envelope_gate(base, acc, parsed)
    end
  end

  # The envelope gate for one creation candidate: check,
  # then — only on approval — the audited creation. A
  # signal naming no repo has nothing to check against
  # under either policy shape.
  defp envelope_gate(base, acc, parsed) do
    case base.repo do
      nil ->
        record_decision(%{base | decision: :refused, reason: :envelope_unavailable}, acc, parsed)

      repo ->
        case parsed.policy do
          {:keyed, envelope, keys} -> keyed_gate(base, repo, acc, parsed, envelope, keys)
          {:feed, _feed} -> feed_gate(base, acc, parsed)
        end
    end
  end

  # The keyed seam: decide this signal's request
  # against the held envelope, per creation.
  defp keyed_gate(base, repo, acc, parsed, envelope, keys) do
    {verdict, receipt} =
      EnvelopePolicy.decide(
        envelope,
        %{"action" => "read_only", "repo" => repo},
        keys,
        parsed.now
      )

    base = %{base | envelope_decision_id: receipt["decision_id"]}

    case verdict do
      :refused ->
        record_decision(%{base | decision: :refused, reason: :envelope_refused}, acc, parsed)

      :approved ->
        create(base, receipt, acc, parsed)
    end
  end

  # The receipt-feed seam: the standing decision was
  # resolved before the walk (resolve_feed_policy/1).
  # It binds exactly the repo it names; any other repo
  # has no applicable decision. Its verdict decides
  # every signal it binds, with its decision_id on the
  # records, as the keyed path's per-signal receipts
  # land on theirs.
  defp feed_gate(base, acc, parsed) do
    receipt = parsed.feed_receipt
    # The summary's decision maps carry the receipt's
    # decision id on every branch, as the keyed seam's
    # do (GLM bundle-1 note: the chain records always
    # carried it — create/4 reads the receipt — but
    # the returned summary's approved branch did not).
    base = %{base | envelope_decision_id: receipt["decision_id"]}

    cond do
      base.repo != receipt["repo"] ->
        record_decision(%{base | decision: :refused, reason: :envelope_unavailable}, acc, parsed)

      receipt["verdict"] != "approved" ->
        record_decision(%{base | decision: :refused, reason: :envelope_refused}, acc, parsed)

      true ->
        create(base, receipt, acc, parsed)
    end
  end

  # ----------------------------------------------------------------
  # Receipt-feed resolution (Decision 19/20)
  # ----------------------------------------------------------------

  # The keyed shape needs no resolution: its material
  # is already in hand. The feed shape resolves ONCE,
  # before the walk, into the producer's chain-bound
  # decision receipt — re-validated exactly as the
  # doorbell consumer validates its feed
  # (DoorbellIntake.policy_from_receipt_feed/7 and its
  # check_feed_provenance/1, Legs CL/CN/CQ): wire
  # shape, action, envelope hash, freshness, and the
  # chain binding. Any failure is :policy_unavailable:
  # no decision exists, and none is fabricated. The
  # repo binding is deliberately NOT resolved here —
  # it is per signal, at the gate, because a batch
  # could in principle name more than one repo and
  # the standing decision covers exactly its own.
  defp resolve_feed_policy(%{policy: {:keyed, _envelope, _keys}} = parsed), do: {:ok, parsed}

  defp resolve_feed_policy(%{policy: {:feed, feed}} = parsed) do
    resolved =
      with true <- valid_fleet_owner?(feed.fleet_owner),
           {:ok, raw} <- File.read(feed.receipt_path),
           {:ok, receipt} <- Jason.decode(raw),
           true <- is_map(receipt),
           :ok <- EnvelopePolicy.validate_receipt(Map.drop(receipt, ["audit_seq", "ok"])),
           true <- receipt["action"] == "read_only",
           true <- receipt["envelope_hash"] == feed.envelope_hash,
           true <- is_binary(receipt["decided_at"]),
           {:ok, decided_at, _offset} <- DateTime.from_iso8601(receipt["decided_at"]),
           age = parsed.now - DateTime.to_unix(decided_at),
           true <- age >= -60 and age <= feed.max_age_seconds,
           :ok <- check_feed_provenance(receipt) do
        {:ok, receipt}
      else
        _other -> :error
      end

    case resolved do
      {:ok, receipt} -> {:ok, Map.put(parsed, :feed_receipt, receipt)}
      :error -> {:error, :policy_unavailable}
    end
  catch
    # A log process dying mid-resolution is an
    # unavailable feed, never a crash into the caller
    # and never a pass.
    :exit, _reason -> {:error, :policy_unavailable}
  end

  # The configured fleet owner, validated before it
  # is trusted (the doorbell consumer's guard, same
  # shape): a GitHub login is a single path segment,
  # so an empty owner, a non-binary owner, or one
  # carrying a separator is a wiring error — and a
  # wiring error on this path refuses, it does not
  # quietly redefine the binding.
  defp valid_fleet_owner?(owner) do
    is_binary(owner) and owner != "" and not String.contains?(owner, "/")
  end

  # Receipt provenance (Leg CN, the doorbell
  # consumer's check, duplicated because that path is
  # not this module's to refactor): the receipt hash
  # is unkeyed, so authenticity comes from the
  # hash-chained audit log — the whole chain must
  # verify, and the `:envelope_policy_decision` entry
  # at the receipt's `audit_seq` must carry the same
  # `decision_id` and `receipt_hash`. A forged or
  # transplanted feed file has no matching chain entry
  # and refuses; a missing or non-integer `audit_seq`
  # refuses; a chain that does not verify, or a log
  # that is down, refuses. This module only READS the
  # entry type — it appends none; the sole-writer pin
  # in DoorbellPolicyFeedTest accounts for it as the
  # third reader (UNI-asy3 wiring leg, 2026-12-24).
  defp check_feed_provenance(receipt) do
    audit_seq = receipt["audit_seq"]

    if is_integer(audit_seq) do
      with {:ok, _chain} <- Log.verify_chain(),
           entries = Log.entries_between(),
           entry when is_map(entry) <-
             Enum.find(entries, fn e ->
               e["seq"] == audit_seq and
                 e["type"] == "envelope_policy_decision" and
                 get_in(e, ["payload", "decision_id"]) == receipt["decision_id"]
             end),
           true <- entry["payload"]["receipt_hash"] == receipt["receipt_hash"] do
        :ok
      else
        _other -> {:error, :receipt_provenance}
      end
    else
      {:error, :receipt_provenance}
    end
  end

  # Creation proper: decision record first, sink second,
  # item record last. See the moduledoc for the ordering
  # discipline and what each failure means.
  defp create(base, receipt, acc, parsed) do
    decision_payload =
      %{
        mode: parsed.mode,
        scope: Origination.scope(),
        signal_id: base.signal_id,
        signal_version: base.signal_version,
        rank: base.rank,
        score: base.score,
        cost: base.cost,
        repo: base.repo,
        decision: :create_decided,
        reason: nil,
        ceiling: parsed.ceiling,
        committed_before: acc.committed,
        envelope_decision_id: receipt["decision_id"],
        envelope_verdict: receipt["verdict"],
        envelope_hash: receipt["envelope_hash"]
      }
      |> put_batch_id(parsed.batch_id)

    case safe_record_sync(@decision_type, decision_payload) do
      {:error, _reason} ->
        {:halt, {:error, :audit_unavailable}}

      {:ok, decision_seq} ->
        item = %{
          item_id: "goldrush-work:#{base.signal_id}@#{base.signal_version}",
          signal_id: base.signal_id,
          signal_version: base.signal_version,
          repo: base.repo,
          score: base.score,
          cost: base.cost
        }

        case run_sink(parsed.sink, item) do
          :ok ->
            item_payload =
              Map.merge(item, %{
                mode: parsed.mode,
                scope: Origination.scope(),
                decision_seq: decision_seq,
                ceiling: parsed.ceiling,
                committed_before: acc.committed
              })
              |> put_batch_id(parsed.batch_id)

            case safe_record_sync(@item_type, item_payload) do
              {:error, _reason} ->
                {:halt, {:error, :audit_unavailable}}

              {:ok, _seq} ->
                decision = %{base | decision: :created, reason: nil}

                acc = %{
                  acc
                  | decisions: [decision | acc.decisions],
                    committed: acc.committed + base.cost,
                    created_set: MapSet.put(acc.created_set, {base.signal_id, base.signal_version}),
                    created_pairs:
                      MapSet.put(acc.created_pairs, {base.signal_id, base.signal_version}),
                    created: [item | acc.created]
                }

                {:cont, acc}
            end

          {:error, _sink_reason} ->
            failed_payload =
              %{
                mode: parsed.mode,
                scope: Origination.scope(),
                signal_id: base.signal_id,
                signal_version: base.signal_version,
                rank: base.rank,
                score: base.score,
                cost: base.cost,
                repo: base.repo,
                decision: :create_failed,
                reason: :sink_failed,
                ceiling: parsed.ceiling,
                committed_before: acc.committed,
                envelope_decision_id: receipt["decision_id"],
                envelope_verdict: receipt["verdict"],
                envelope_hash: receipt["envelope_hash"]
              }
              |> put_batch_id(parsed.batch_id)

            case safe_record_sync(@decision_type, failed_payload) do
              {:error, _reason} ->
                {:halt, {:error, :audit_unavailable}}

              {:ok, _seq} ->
                decision = %{base | decision: :create_failed, reason: :sink_failed}
                {:cont, %{acc | decisions: [decision | acc.decisions]}}
            end
        end
    end
  end

  defp run_sink(nil, _item), do: :ok

  defp run_sink(sink, item) when is_function(sink, 1) do
    case sink.(item) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
      _other -> {:error, :bad_sink_return}
    end
  rescue
    _error -> {:error, :sink_raised}
  catch
    _kind, _reason -> {:error, :sink_raised}
  end

  # Record a non-creation decision and continue the walk.
  defp record_decision(decision, acc, parsed) do
    payload =
      %{
        mode: parsed.mode,
        scope: Origination.scope(),
        signal_id: decision.signal_id,
        signal_version: decision.signal_version,
        rank: decision.rank,
        score: decision.score,
        cost: decision.cost,
        repo: decision.repo,
        decision: decision.decision,
        reason: decision.reason,
        ceiling: parsed.ceiling,
        committed_before: decision.committed_before,
        envelope_decision_id: decision.envelope_decision_id
      }
      |> put_batch_id(parsed.batch_id)

    case safe_record_sync(@decision_type, payload) do
      {:ok, _seq} -> {:cont, %{acc | decisions: [decision | acc.decisions]}}
      {:error, _reason} -> {:halt, {:error, :audit_unavailable}}
    end
  end

  # ----------------------------------------------------------------
  # Chain-derived state
  # ----------------------------------------------------------------

  # The budget spent and the versions created, folded
  # from the chain's :goldrush_work_item records — the
  # only creations that count, because the item record
  # is the creation's durable half. Decision records
  # (including :create_failed attempts) never count:
  # an item that does not exist consumed no budget and
  # blocks no redrive.
  #
  # The spent figure is era-aware (Decision 21,
  # 2026-12-24): the ceiling binds live-era spend —
  # items at or after the enablement boundary
  # `Cybernetic.Goldrush.EraBoundary` derives from
  # the standing caller's first creating cycle — and
  # the exercise era before it is proof history, not
  # budget. When the boundary cannot be established
  # (absent, or ambiguous), the fold falls back to
  # the chain-wide total: this path never undercounts
  # against the ceiling. The created set is NOT
  # era-split — dedupe truth stays chain-wide, so no
  # committed work, exercise or live, can be created
  # twice under the era fold.
  defp chain_state do
    entries = Log.entries_between()

    items =
      entries
      |> Enum.filter(&(&1["type"] == "goldrush_work_item"))
      |> Enum.map(& &1["payload"])

    split = Cybernetic.Goldrush.EraBoundary.split(entries)

    spent =
      case split.era do
        {:established, _boundary} -> split.live_spent
        _fallback -> split.total_spent
      end

    created_set =
      MapSet.new(items, fn payload -> {payload["signal_id"], payload["signal_version"]} end)

    {spent, created_set}
  end

  # ----------------------------------------------------------------
  # Fence
  # ----------------------------------------------------------------

  # The per-decision fence recheck (requirement #3). The
  # default reads the widening ledger's ETS table
  # directly, as the shadow walk does — with the one
  # deliberate divergence the moduledoc states: a missing
  # table is :unavailable here, not "not fenced".
  defp fence_state(parsed) do
    case parsed.fence_check do
      nil ->
        default_fence_state()

      check ->
        # A check that answers outside the contract fails
        # closed, like every other unreadable fence.
        case check.() do
          :ok -> :ok
          :killed -> :killed
          _other -> :unavailable
        end
    end
  end

  defp default_fence_state do
    if :ets.info(Widening.fence_table()) == :undefined do
      :unavailable
    else
      if Widening.fenced?(Origination.scope()), do: :killed, else: :ok
    end
  rescue
    # The table vanished between the existence check and
    # the read: an unreadable fence, fail-closed.
    ArgumentError -> :unavailable
  end

  # ----------------------------------------------------------------
  # Context + signal shapes
  # ----------------------------------------------------------------

  defp validate_context(%{ceiling: ceiling, seen: seen, policy: policy} = context)
       when is_integer(ceiling) and ceiling >= 0 and is_map(seen) and is_map(policy) do
    with {:ok, parsed_policy} <- validate_policy(policy),
         {:ok, batch_id} <- validate_batch_id(Map.get(context, :batch_id)),
         {:ok, sink} <- validate_sink(Map.get(context, :sink)),
         {:ok, fence_check} <- validate_fence_check(Map.get(context, :fence_check)) do
      now =
        case Map.get(context, :now) do
          now when is_integer(now) -> now
          _other -> System.system_time(:second)
        end

      {:ok,
       %{
         ceiling: ceiling,
         seen: seen,
         policy: parsed_policy,
         feed_receipt: nil,
         batch_id: batch_id,
         sink: sink,
         fence_check: fence_check,
         now: now,
         mode: if(sink == nil, do: :shadow, else: :sink)
       }}
    else
      _other -> :error
    end
  end

  defp validate_context(_other), do: :error

  # The two policy shapes (see the moduledoc): the
  # keyed operator/test seam, and the Decision 19
  # receipt feed the keyless daemon's standing caller
  # carries. A map carrying the keyed pair is the
  # keyed shape (the doorbell gate's precedence). The
  # feed's freshness bound is shape-validated HERE:
  # an unguarded `max_age_seconds` fails open under
  # Erlang term order (the Leg CN lesson), so anything
  # but a non-negative integer is an invalid context,
  # audited like every other shape failure — never a
  # bound the resolution step would have to trust.
  defp validate_policy(%{envelope: envelope, keys: keys})
       when is_map(envelope) and is_map(keys),
       do: {:ok, {:keyed, envelope, keys}}

  defp validate_policy(
         %{receipt_path: path, envelope_hash: hash, fleet_owner: owner} = policy
       )
       when is_binary(path) and is_binary(hash) and is_binary(owner) do
    case Map.get(policy, :max_age_seconds, 3600) do
      max_age when is_integer(max_age) and max_age >= 0 ->
        {:ok,
         {:feed,
          %{
            receipt_path: path,
            envelope_hash: hash,
            fleet_owner: owner,
            max_age_seconds: max_age
          }}}

      _other ->
        :error
    end
  end

  defp validate_policy(_other), do: :error

  defp validate_batch_id(nil), do: {:ok, nil}

  defp validate_batch_id(batch_id)
       when is_binary(batch_id) and batch_id != "" and byte_size(batch_id) <= 128,
       do: {:ok, batch_id}

  defp validate_batch_id(_other), do: :error

  defp validate_sink(nil), do: {:ok, nil}
  defp validate_sink(sink) when is_function(sink, 1), do: {:ok, sink}
  defp validate_sink(_other), do: :error

  defp validate_fence_check(nil), do: {:ok, nil}
  defp validate_fence_check(check) when is_function(check, 0), do: {:ok, check}
  defp validate_fence_check(_other), do: :error

  defp mode_of(context) do
    case context do
      %{sink: sink} when is_function(sink, 1) -> :sink
      _other -> :shadow
    end
  end

  defp valid_signal?(signal) when is_map(signal) do
    is_binary(Map.get(signal, :id)) and Map.get(signal, :id) != "" and
      is_number(Map.get(signal, :score)) and
      is_integer(Map.get(signal, :cost)) and Map.get(signal, :cost) > 0
  end

  defp valid_signal?(_other), do: false

  # The repo the envelope check decides against: a
  # binary, non-empty, and within the envelope gate's
  # own text bound — anything else is not a repo this
  # path can check, and the signal refuses as
  # envelope-unavailable rather than passing unchecked.
  defp repo_of(signal) do
    case Map.get(signal, :repo) do
      repo when is_binary(repo) and repo != "" and byte_size(repo) <= @max_repo_bytes -> repo
      _other -> nil
    end
  end

  # Rank: the one total order scorer, walk, and
  # read-back share (see Origination): score descending,
  # signal id ascending, then signal version ascending.
  # Invalid signals key on 0 / "" / "" and are refused at
  # decision time regardless.
  defp rank_key(signal) do
    score =
      case signal do
        %{score: score} when is_number(score) -> -score
        _other -> 0
      end

    {score, rank_id(signal), rank_version(signal)}
  end

  defp rank_id(signal) do
    case signal do
      %{id: id} when is_binary(id) -> id
      _other -> ""
    end
  end

  defp rank_version(signal) do
    if valid_signal?(signal), do: SeenSet.version(signal), else: ""
  rescue
    _error -> ""
  end

  defp put_batch_id(payload, nil), do: payload
  defp put_batch_id(payload, batch_id), do: Map.put(payload, :batch_id, batch_id)

  # An audit-process crash mid-call must not kill the
  # caller; it is an unavailable audit, reported as such
  # — the decision is not claimed (the Origination /
  # EventGate posture).
  defp safe_record_sync(type, payload) do
    Log.record_sync(type, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end
end
