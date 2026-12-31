defmodule Cybernetic.Workloads.SDLC.DoorbellIntake do
  @moduledoc """
  Fleet-side consumer for doorbell handoffs (B3 UNI-zrca):
  the path by which a GitHub App webhook delivery reaches
  intake and dispatch **without the poll cycle**.

  The doorbell endpoint (`webhook-endpoint/`, Go) verifies
  the GitHub HMAC, applies its transport gate (scope,
  staleness, delivery dedupe, stop mirror, sender lock,
  repo allowlist) and writes one handoff record per
  delivery (`vaos-fleet.webhook-handoff.v1`). It never
  admits. This module is the fleet-side half it hands off
  to: handoff → policy → intake → dispatch.

  ## Trust posture: candidacy is a claim, not a verdict

  Every fleet gate re-runs fleet-side. A candidate handoff
  carries the verbatim signed payload; the Trigger is
  rebuilt with `Intake.trigger_from_event/2` — the fleet's
  own mapping — and the rebuilt identity and item key must
  equal the handoff's claimed `trigger_id` / `item_id`, or
  the handoff is refused (`trigger_identity_mismatch`).
  Intake then applies its full gate (stop, self-originated,
  owner sender lock, repo-in-fleet, SeenSet) exactly as on
  every other transport: a candidate whose sender is not
  the owner is refused by intake itself
  (`sender_not_owner`), whatever the endpoint believed.

  ## The claim: persisted-nonce discipline (UNI-c52l)

  Before any decision, the delivery is **claimed** in the
  audit chain (`:doorbell_handoff_claimed`, via
  `Audit.Log.record_sync/3`): claim-before-dispatch,
  persisted, exact — the discipline the c52l EventGate
  implements for fleet-signed events. A re-consumed
  delivery (outbox re-read, consumer restart) finds its
  claim in the audit-derived fold and is refused
  `duplicate` / `replay_delivery` before policy or intake
  run. A crash after the claim consumes the delivery,
  exactly as a claimed EventGate nonce is consumed; the
  poll backstop remains the item's recovery road.

  The claim is exact for **sequential** consumption: the
  fold-check and the claim append are two steps, not one
  atomic operation, so two consumers racing the same
  delivery could both claim it (Opus round-1 note 1).
  Before any outbox reader is wired to this module, the
  wiring must either serialize consumption (a single
  consumer process) or make the claim atomic
  (append-if-absent inside the Log process). Intake's own
  trigger registry is the second line of defence, not a
  substitute for that wiring requirement.

  `EventGate.admit/4` itself is deliberately **not** wired
  here: it is default-off and Jay-gated (UNI-asy3), and its
  signature scheme is the fleet's own event signing
  (`nonce.timestamp.payload` under a fleet secret), not
  GitHub's webhook HMAC — the doorbell already verified
  that signature at the edge. What this path borrows from
  c52l is the discipline, on the fleet's own persisted
  store (the audit chain), not the disabled gate.

  ## Policy (B1)

  A candidate routes through
  `Cybernetic.Trust.EnvelopePolicy.decide/4` before intake:
  the request is `read_only` on the trigger's repo — the
  weakest envelope grant, and the one the event path itself
  exercises when it takes a repo's item into the fleet. The
  work kinds an admission later performs stay separately
  gated by the same envelope at promotion/execution
  (PromotionGate). A repo the envelope does not grant
  refuses here (`envelope_policy_refused`), before intake
  records anything. The receipt is recorded
  (`:doorbell_policy_decision`) before the path proceeds.

  Policy material reaches this stage through the
  context (`:policy`), in one of two shapes — the two
  seams `PromotionGate` carries:

    * `%{envelope, keys}` — the operator/test seam:
      `decide/4` runs here, which means the caller holds
      the keyring. Never the daemon's shape. The keyed
      seam is **not** canonicalized: it decides on the
      trigger's full name exactly as it always has, so
      against an envelope granting only canonical names
      it refuses — it is not namespace-equivalent to
      the feed seam below.
    * `%{receipt_path, envelope_hash, fleet_owner}` —
      the receipt-feed seam, and the deployed shape
      under Jay's **Decision 19 (2026-12-23): the
      daemon stays keyless**. The key-holding side
      publishes an `EnvelopePolicy` decision receipt
      for `read_only` (produced by
      `Cybernetic.Trust.DoorbellPolicyFeed`, or by the
      standing `envelope-decide` CLI route) to a file
      refreshed out-of-band; this stage reads the file
      fresh at gate time and re-validates it exactly
      as the promotion feed is validated: the receipt
      must validate (`validate_receipt/1`, `audit_seq`/
      `ok` extras dropped first), name the action
      `read_only`, the trigger's repo in its canonical
      form (below), and the configured envelope hash,
      and be no older than `max_age_seconds` (default
      3600, the promotion feed's bound). The `receipt_hash` recompute is an
      integrity check only — the hash is unkeyed, anyone
      can recompute it — so the receipt must also be
      **bound to the audit chain**: its `audit_seq` must
      name an `:envelope_policy_decision` entry carrying
      the same `decision_id` and `receipt_hash`, on a
      chain that verifies. This is the promotion path's
      binding applied at the gate, in a narrower form,
      stated exactly: the commit executor additionally
      requires the daemon's four origin stamps on its
      entry; this gate does not. The origin side of the
      guarantee here rests on a pinned fact about who
      can write this entry type at all — in the daemon,
      the only append route for it is the authenticated
      `policy_decision` socket action (the generic
      `audit_append` route writes ruling records only),
      and the kit producer appends in-process in its own
      node's chain; the test suite scans the kit for
      any further writer. A receipt with no matching
      entry (missing, transplanted, or forged
      `audit_seq`) is no decision at all. A bound, valid
      receipt is recorded (`:doorbell_policy_decision`,
      `audit_seq` retained) before the path proceeds:
      approved proceeds, refused refuses here
      (`envelope_policy_refused`). A missing, malformed,
      stale, mismatched, or unbound feed is no decision
      at all and refuses the candidate
      (`policy_unavailable`) — the same fail-closed
      refusal as no material.

      One feed file holds one receipt for one repo, so
      **a feed covers exactly one repo**: deliveries for
      every other repo refuse `policy_unavailable` under
      a feed configured for this one — fail-closed by
      design, until the seam is extended. The deployed
      shape has exactly one producing repo, so one feed
      is the honest shape today (see
      `Cybernetic.Trust.DoorbellPolicyFeed`).

      The repo a receipt names is the envelope's
      **canonical** repo identity, and the trigger
      carries the GitHub full name — the two namespaces
      the Leg CP live exercise proved do not meet
      (`recastroom-studio/**` is what the signed
      envelope grants and what producers decide under;
      `jmanhype/recastroom-studio` is what a delivery
      carries). The binding therefore canonicalizes the
      trigger's repo at this edge (Leg CQ, Jay's
      ruling: translate at the intake edge): the
      trigger repo must be exactly
      `<fleet_owner>/<name>` under the **configured**
      fleet owner — the same owner the endpoint is
      configured with (`VAOS_FLEET_OWNER`) and intake's
      sender lock reads — and the `<name>` remainder is
      what the receipt's repo must equal, exactly. The
      translation is derived from that one configured
      value, never from a mapping table, and it is
      total-or-nothing: a different owner, a bare name
      with no owner segment, extra path segments, an
      empty remainder, a case difference, or a
      non-binary value is not a name this binding
      recognizes and refuses `policy_unavailable`, as
      does a missing or malformed `fleet_owner` in the
      configuration itself. The comparison after
      translation stays exact equality — no glob, no
      prefix, no fuzzy match, and no reverse
      translation: a receipt naming the full
      `<owner>/<name>` form matches nothing here.

  No policy material in the context refuses the
  candidate (`policy_unavailable`) — fail-closed, never
  a bypass.

  ## The hintless route

  Nothing on this path requires a hint block. The Trigger
  is assessed by intake's standing Rules: a complete hint
  proposes its kind, and a hintless event assesses through
  the rules as it does on the boot-trigger path (an owner
  PR on a producing repo proposes `reviewer` via
  `pr-review-request`; a hintless issue defers to the
  backstop). When the context carries an `:admission`
  callback — the boot path's contract (`Fleet.fleet_admit/3`
  → `SDLC.admit_event/2`), supplied only by a caller whose
  node is explicitly enabled with trust clients — a positive
  assessment in an `auto` Category dispatches through it
  immediately: no poll, no cycle, no discovery map. Without
  the callback, observe integrity holds exactly as
  everywhere else: a positive assessment is `would_accept`,
  never `accepted`.

  ## Triage (UNI-hlok)

  Which hintless events may assess positively without a
  hint is a policy question, and it is answered at this
  seam — after the envelope gate, before intake — by
  `Cybernetic.Workloads.SDLC.TriagePolicy`, when the
  context carries `:triage_policy` material. The stage
  runs only when that material is present; its absence is
  the pre-hlok behaviour exactly (no auto-admission
  beyond the standing Rules, no triage records).

  With material present, every candidate gets a recorded
  triage decision (`:hlok_triage_decision`, via
  `record_sync`, **before** intake runs — a decision that
  cannot be recorded is not acted on, and the consumption
  halts `{:error, :audit_unavailable}`). Only an **absent**
  `:triage_policy` key is the legacy path: a key present
  with a nil or otherwise non-map value is material that
  fails validation and refuses every candidate as
  malformed — a wiring slip stops the path rather than
  silently disabling the policy:

    * a candidate carrying a complete hint is recorded
      `hint_path` and proceeds untouched — the hint is
      the owner's per-item instruction and outranks any
      class policy; triage never classifies it;
    * a hintless candidate is classified: `auto_admit`
      carries the recorded decision into the intake
      context, where it positively assesses the
      candidate kind if no Rule matched (see `Intake`);
      `hint_gated` proceeds with no carry-in — the
      standing deferral; `refuse` refuses the candidate
      here (`triage_policy_refused`), before intake
      records anything;
    * material that fails validation is
      `{:error, :malformed_policy}` in the policy module
      and refuses **every** candidate at this stage
      (`triage_policy_malformed`): an operator who put a
      policy on this path and broke it has stopped the
      path, not loosened it. The record carries the
      material's hash when one is computable, and no
      version.

  The ordering is load-bearing: the envelope gate runs
  first and is never waived by triage — an `auto_admit`
  class naming a repo the signed envelope does not grant
  is refused at the envelope and triage is never reached.
  Triage is a class policy inside the grants, not a
  second envelope and not a sender lock: intake's own
  gates (stop, self-originated, owner sender, SeenSet)
  all still run after it, on every candidate it passes.

  ## Audit discipline

  Every decision this module makes is recorded with
  `record_sync/3` **before** the path proceeds past it —
  claim, policy decision, triage decision (when triage
  material is configured), consumer refusal
  (`:doorbell_handoff_refused`), and the completion link
  (`:doorbell_handoff`). A failed append at any decision
  point halts the consumption with
  `{:error, :audit_unavailable}`: nothing is decided
  unaudited, and no intake record is written by a
  consumption that could not record its own claim. (The
  disposition itself, for an assessed candidate, is
  intake's own record, written by `process_trigger/2` as
  on every transport; if the completion link then fails,
  the return is still `{:error, :audit_unavailable}` —
  the disposition stands in the chain, the delivery stays
  claimed, and a retry is refused as a replay rather than
  re-assessed, so no sequential double admission is
  possible — the concurrency caveat in "The claim" above
  applies.)

  ## Endpoint-terminal handoffs

  A handoff the endpoint already terminated (candidacy
  false, an endpoint disposition present) is **recorded,
  not assessed**: the claim and a `:doorbell_handoff`
  receipt carrying the endpoint's disposition and reason
  land in the chain, and the consumption returns them.
  Intake's exactly-one-disposition doctrine governs the
  triggers intake assesses; the endpoint's transport
  disposition is the record for its own, and if the item
  is later poll-discovered, intake assesses that trigger
  on its own merits.

  ## Shadow discipline

  This module is built and tested in the kit only. Nothing
  here starts a process, reads an outbox, or wires into the
  daemon; the doorbell endpoint stays observe-only and
  undeployed. Deployment (App creation under Jay's
  Decision 18, endpoint hosting, outbox wiring, admission
  enablement) is later, separately gated work.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Trust.EnvelopePolicy
  alias Cybernetic.Workloads.SDLC.Intake
  alias Cybernetic.Workloads.SDLC.SeenSet
  alias Cybernetic.Workloads.SDLC.TriagePolicy

  @schema "vaos-fleet.webhook-handoff.v1"
  @max_id_bytes 256

  @type context :: %{
          required(:configs) => [Cybernetic.VSM.Node.Config.t()],
          required(:rules) => Cybernetic.Workloads.SDLC.Rules.t(),
          required(:modes) => map(),
          required(:producing_repos) => [binary()],
          optional(:policy) =>
            %{envelope: map(), keys: map()}
            | %{
                optional(:max_age_seconds) => non_neg_integer(),
                receipt_path: binary(),
                envelope_hash: binary(),
                fleet_owner: binary()
              },
          optional(:triage_policy) => map(),
          optional(:admission) => function(),
          optional(:now) => integer()
        }

  @type outcome :: %{
          outcome: :assessed | :endpoint_terminal | :refused,
          disposition: binary() | map(),
          filter_reason: binary() | nil,
          delivery_id: binary(),
          trigger_id: binary() | nil
        }

  # ------------------------------------------------------------------
  # Consumption
  # ------------------------------------------------------------------

  @doc """
  Consume one doorbell handoff record (the decoded JSON
  object the endpoint's sink wrote) under `context`.

  Returns `{:ok, outcome}` for every decided consumption —
  assessed, endpoint-terminal, or refused — and
  `{:error, :audit_unavailable}` when a decision could not
  be recorded, or `{:error, :malformed_handoff}` when the
  record carries no claimable delivery identity at all.
  """
  @spec consume(term(), context()) :: {:ok, outcome()} | {:error, atom()}
  def consume(handoff, context) do
    with {:ok, delivery_id} <- delivery_identity(handoff),
         :ok <- check_audit_available(),
         {:ok, claimed} <- claim(delivery_id, handoff) do
      if claimed == :replay do
        refuse(handoff, delivery_id, "duplicate", "replay_delivery", :claim)
      else
        route(handoff, delivery_id, context)
      end

    end
  end

  # A record with no usable delivery identity cannot be
  # claimed, and an unclaimable record is never decided
  # silently: the error is the caller's to surface, and the
  # outbox line itself is the evidence.
  defp delivery_identity(%{"schema" => @schema, "delivery_id" => id})
       when is_binary(id) and id != "" and byte_size(id) <= @max_id_bytes,
       do: {:ok, id}

  defp delivery_identity(_handoff), do: {:error, :malformed_handoff}

  # The claim fold needs the log; a consumption that cannot
  # even read its claim registry decides nothing.
  defp check_audit_available do
    case claimed_deliveries() do
      {:ok, _claims} -> :ok
      :not_running -> {:error, :audit_unavailable}
    end
  end

  # The claim registry, folded from the audit record the
  # same way intake folds its trigger registry: the chain
  # is the only store, this is its process-local derivation.
  defp claimed_deliveries do
    case Log.replay_cached(:doorbell_delivery_claims, MapSet.new(), fn entry, claims ->
           case entry do
             %{"type" => "doorbell_handoff_claimed", "payload" => %{"delivery_id" => id}}
             when is_binary(id) ->
               MapSet.put(claims, id)

             _other ->
               claims
           end
         end) do
      {:ok, claims} -> {:ok, claims}
      :not_running -> :not_running
    end
  end

  # Claim-before-dispatch: the claim record lands (fsynced,
  # hash-chained) before policy or intake see the delivery.
  # Total by construction: a log that dies between the
  # availability check and the claim surfaces as
  # `{:error, :audit_unavailable}`, never a raise (Opus
  # round-1 note 2).
  defp claim(delivery_id, handoff) do
    case claimed_deliveries() do
      {:ok, claims} ->
        if MapSet.member?(claims, delivery_id) do
          {:ok, :replay}
        else
          case Log.record_sync(:doorbell_handoff_claimed, %{
                 delivery_id: delivery_id,
                 trigger_id: bounded(handoff["trigger_id"]),
                 repo: bounded(handoff["repo"]),
                 event_type: bounded(handoff["event_type"])
               }) do
            {:ok, _seq} -> {:ok, :claimed}
            {:error, _reason} -> {:error, :audit_unavailable}
          end
        end

      :not_running ->
        {:error, :audit_unavailable}
    end
  end

  # ------------------------------------------------------------------
  # Routing
  # ------------------------------------------------------------------

  defp route(handoff, delivery_id, context) do
    if candidate?(handoff) do
      assess_candidate(handoff, delivery_id, context)
    else
      record_endpoint_terminal(handoff, delivery_id)
    end
  end

  # Candidacy is the endpoint's claim that this delivery is
  # an owner-sent, in-scope, in-fleet, non-duplicate Trigger
  # carrying its verbatim payload for fleet assessment. A
  # record that does not carry the payload is not a
  # candidate whatever its flag says — it is routed to the
  # candidate path only to be refused there as malformed,
  # so the refusal is recorded against the claim.
  defp candidate?(%{"candidacy" => true}), do: true
  defp candidate?(_handoff), do: false

  defp record_endpoint_terminal(handoff, delivery_id) do
    disposition = bounded(handoff["endpoint_disposition"])
    reason = bounded(handoff["filter_reason"])
    trigger_id = bounded(handoff["trigger_id"])

    case Log.record_sync(:doorbell_handoff, %{
           delivery_id: delivery_id,
           trigger_id: trigger_id,
           disposition: disposition,
           filter_reason: reason,
           source: "endpoint"
         }) do
      {:ok, _seq} ->
        {:ok,
         %{
           outcome: :endpoint_terminal,
           disposition: disposition,
           filter_reason: reason,
           delivery_id: delivery_id,
           trigger_id: trigger_id
         }}

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  # ------------------------------------------------------------------
  # The candidate path: rebuild → policy → intake
  # ------------------------------------------------------------------

  defp assess_candidate(handoff, delivery_id, context) do
    case rebuild_trigger(handoff, delivery_id) do
      {:ok, trigger} ->
        with :ok <- check_identity(handoff, delivery_id, trigger),
             :ok <- policy_gate(handoff, delivery_id, trigger, context) do
          case triage_gate(handoff, delivery_id, trigger, context) do
            {:proceed, extras} -> dispatch_via_intake(handoff, delivery_id, trigger, context, extras)
            other -> other
          end
        end

      {:handled, result} ->
        result
    end
  end

  # A rebuild failure is itself a recorded refusal, so this
  # returns either the rebuilt Trigger or the consumption's
  # finished result (`{:ok, outcome}` / `{:error, _}`).
  defp rebuild_trigger(%{"github_event" => payload, "event_type" => event_name} = handoff, delivery_id)
       when is_map(payload) do
    case Intake.trigger_from_event(event_name, payload) do
      {:ok, trigger} ->
        {:ok, trigger}

      {:error, _reason} ->
        {:handled,
         refuse_claimed(delivery_id, bounded(handoff["trigger_id"]), "trigger_rebuild_failed", :intake_pre)}
    end
  end

  defp rebuild_trigger(handoff, delivery_id),
    do:
      {:handled,
       refuse_claimed(delivery_id, bounded(handoff["trigger_id"]), "trigger_rebuild_failed", :intake_pre)}

  # The fleet re-derives identity authoritatively; the
  # endpoint's claimed identity is evidence, not truth.
  defp check_identity(handoff, delivery_id, trigger) do
    if handoff["trigger_id"] == trigger.identity and
         handoff["item_id"] == SeenSet.key(trigger.item) do
      :ok
    else
      refuse_claimed(delivery_id, trigger.identity, "trigger_identity_mismatch", :intake_pre)
    end
  end

  defp policy_gate(_handoff, delivery_id, trigger, context) do
    now = Map.get(context, :now) || System.system_time(:second)

    case Map.get(context, :policy) do
      %{envelope: envelope, keys: keys} when is_map(envelope) and is_map(keys) ->
        {verdict, receipt} =
          EnvelopePolicy.decide(envelope, %{"action" => "read_only", "repo" => trigger.repo}, keys, now)

        record_policy_decision(delivery_id, trigger, verdict, receipt)

      %{receipt_path: path, envelope_hash: hash, fleet_owner: owner} = policy
      when is_binary(path) and is_binary(hash) ->
        policy_from_receipt_feed(policy, path, hash, owner, now, delivery_id, trigger)

      _missing_or_malformed ->
        refuse_claimed(delivery_id, trigger.identity, "policy_unavailable", :policy)
    end
  end

  # The decision record both policy seams land before
  # the path proceeds: the receipt is in the chain
  # before intake records anything, whichever seam
  # produced it. A receipt that cannot be recorded
  # decides nothing (`{:error, :audit_unavailable}`).
  defp record_policy_decision(delivery_id, trigger, verdict, receipt) do
    case Log.record_sync(:doorbell_policy_decision, %{
           delivery_id: delivery_id,
           trigger_id: trigger.identity,
           verdict: receipt["verdict"],
           decision_id: receipt["decision_id"],
           envelope_hash: receipt["envelope_hash"],
           reasons: receipt["reasons"],
           receipt: receipt
         }) do
      {:ok, _seq} ->
        if verdict == :approved do
          :ok
        else
          refuse_claimed(delivery_id, trigger.identity, "envelope_policy_refused", :policy)
        end

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  # The Decision 19 receipt-feed seam: the daemon-side
  # policy material is a decision receipt in a file,
  # read fresh at gate time and re-validated exactly as
  # PromotionGate validates its feed (B1 slice 4) — the
  # receipt must validate with its `audit_seq`/`ok`
  # extras dropped, name `read_only`, the trigger's
  # repo in its canonical form (canonical_repo/2
  # below) and the configured envelope hash, sit
  # inside the freshness bound (default 3600s, 60s of
  # future skew), and be bound to the audit chain
  # (check_feed_provenance/1 below). `max_age_seconds`
  # is configuration, and configuration can fail open
  # if it is not guarded: Erlang term order puts every
  # number below atoms and binaries, so a string or
  # atom bound would make the age comparison always
  # true — the guard refuses anything but a
  # non-negative integer. The configured fleet owner
  # is guarded the same way: anything but a non-empty
  # binary with no path separator is refused by the
  # clause itself (an absent key does not reach the
  # clause at all — the policy_gate pattern requires
  # it). Any failure is no
  # decision at all: the candidate refuses
  # `policy_unavailable`, the standing fail-closed
  # refusal, and no policy decision is recorded —
  # there is none to record.
  defp policy_from_receipt_feed(policy, path, expected_hash, owner, now, delivery_id, trigger) do
    max_age = Map.get(policy, :max_age_seconds, 3600)

    with true <- is_integer(max_age) and max_age >= 0,
         true <- valid_fleet_owner?(owner),
         {:ok, raw} <- File.read(path),
         {:ok, receipt} <- Jason.decode(raw),
         true <- is_map(receipt),
         :ok <- EnvelopePolicy.validate_receipt(Map.drop(receipt, ["audit_seq", "ok"])),
         true <- receipt["action"] == "read_only",
         {:ok, canonical} <- canonical_repo(trigger.repo, owner),
         true <- receipt["repo"] == canonical,
         true <- receipt["envelope_hash"] == expected_hash,
         true <- is_binary(receipt["decided_at"]),
         {:ok, decided_at, _offset} <- DateTime.from_iso8601(receipt["decided_at"]),
         age = now - DateTime.to_unix(decided_at),
         true <- age >= -60 and age <= max_age,
         :ok <- check_feed_provenance(receipt) do
      # The audit_seq survived the provenance check
      # above; it is retained in the recorded decision,
      # so the chain shows which producer entry this
      # consumption bound to.
      receipt = Map.drop(receipt, ["ok"])
      verdict = if receipt["verdict"] == "approved", do: :approved, else: :refused
      record_policy_decision(delivery_id, trigger, verdict, receipt)
    else
      _ -> refuse_claimed(delivery_id, trigger.identity, "policy_unavailable", :policy)
    end
  end

  # The configured fleet owner, validated before it is
  # trusted as a prefix: a GitHub login is a single
  # path segment, so an empty owner, a non-binary
  # owner, or one carrying a separator is a wiring
  # error — and a wiring error on this path refuses
  # every candidate rather than quietly redefining
  # the binding.
  defp valid_fleet_owner?(owner) do
    is_binary(owner) and owner != "" and not String.contains?(owner, "/")
  end

  # Repo canonicalization at the intake edge (Leg CQ):
  # the trigger carries the GitHub full name
  # (<owner>/<name>); the envelope, and therefore
  # every producer decision and receipt, names the
  # repo by its canonical identity — the name with
  # the owner segment removed (the live envelope
  # grants `recastroom-studio/**`; deliveries carry
  # `jmanhype/recastroom-studio`). The translation
  # strips exactly the configured owner prefix and is
  # total-or-nothing: the trigger repo must be a
  # binary of exactly the shape <owner>/<name> under
  # the configured owner. A different owner, a bare
  # name, extra segments, an empty remainder, an
  # owner-segment case difference, or a non-binary
  # value yields :error and the feed clause refuses;
  # a name-segment case difference yields the variant
  # name and refuses at the exact-equality comparison
  # instead — the disposition is the same. There is
  # no partial or approximate translation, and the
  # receipt's name is never translated in the other
  # direction. The
  # comparison after translation is the exact
  # equality it always was.
  defp canonical_repo(repo, owner) when is_binary(repo) do
    prefix = owner <> "/"

    if String.starts_with?(repo, prefix) do
      case String.replace_prefix(repo, prefix, "") do
        "" -> :error
        name -> if String.contains?(name, "/"), do: :error, else: {:ok, name}
      end
    else
      :error
    end
  end

  defp canonical_repo(_repo, _owner), do: :error

  # Receipt provenance (Leg CN, curing the Leg CL
  # seat-review HOLD basis 1): the receipt hash is
  # unkeyed, so authenticity comes from the
  # hash-chained audit log — the whole chain must
  # verify, and the `:envelope_policy_decision` entry
  # at the receipt's `audit_seq` must carry the same
  # `decision_id` and `receipt_hash`. This is the
  # promotion path's binding in a narrower form: the
  # commit executor additionally requires the daemon's
  # four origin stamps on the entry; this check does
  # not read them. What substitutes is the pinned
  # sole-writer property documented in the moduledoc
  # ("Policy"): in the daemon this entry type is
  # appended only by the authenticated `policy_decision`
  # socket action, and in the kit by the producer
  # in-process — the suite scans for any other writer.
  # Both producer routes record the two fields read
  # here. A forged or transplanted feed file has no
  # matching chain entry and refuses; a missing or
  # non-integer `audit_seq` refuses; a chain that does
  # not verify, or a log that is down, refuses.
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
        _ -> {:error, :receipt_provenance}
      end
    else
      {:error, :receipt_provenance}
    end
  end

  # ------------------------------------------------------------------
  # Triage (UNI-hlok): the hintless class policy, at the seam
  # ------------------------------------------------------------------

  # Runs only when the context carries triage material;
  # its absence is the pre-hlok path exactly. Returns
  # `{:proceed, extras}` (extras merged into the intake
  # context), a finished refusal `{:ok, outcome}`, or
  # `{:error, :audit_unavailable}` when the decision
  # could not be recorded — a decision that cannot be
  # recorded is not acted on.
  defp triage_gate(handoff, delivery_id, trigger, context) do
    case Map.fetch(context, :triage_policy) do
      :error ->
        {:proceed, %{}}

      {:ok, raw} ->
        case TriagePolicy.new(raw) do
          {:error, :malformed_policy} ->
            triage_malformed(handoff, raw, delivery_id, trigger)

          {:ok, policy} ->
            triage_decide(handoff, delivery_id, trigger, policy)
        end
    end
  end

  # A policy on this path that cannot be read refuses
  # every candidate at this stage: the record carries
  # the material's hash when one is computable and no
  # version — there is no version to cite.
  defp triage_malformed(handoff, raw, delivery_id, trigger) do
    fields = %{
      decision: "malformed_policy",
      class: nil,
      policy_version: nil,
      policy_hash: TriagePolicy.policy_hash(raw),
      actor_class: TriagePolicy.actor_class(triage_descriptor(handoff, trigger)),
      hint_complete: Intake.complete_hint?(trigger.item)
    }

    case record_triage_decision(delivery_id, trigger, fields) do
      {:ok, _seq} -> refuse_claimed(delivery_id, trigger.identity, "triage_policy_malformed", :triage)
      {:error, :audit_unavailable} = error -> error
    end
  end

  defp triage_decide(handoff, delivery_id, trigger, policy) do
    descriptor = triage_descriptor(handoff, trigger)

    if Intake.complete_hint?(trigger.item) do
      # The hint is the owner's per-item instruction;
      # triage records that it did not classify and the
      # candidate proceeds exactly as it always has.
      fields = %{
        decision: "hint_path",
        class: nil,
        policy_version: policy.version,
        policy_hash: policy.hash,
        actor_class: TriagePolicy.actor_class(descriptor),
        hint_complete: true
      }

      case record_triage_decision(delivery_id, trigger, fields) do
        {:ok, _seq} -> {:proceed, %{}}
        {:error, :audit_unavailable} = error -> error
      end
    else
      classification = TriagePolicy.classify(policy, descriptor)

      fields = %{
        decision: Atom.to_string(classification.decision),
        class: classification.class,
        policy_version: classification.policy_version,
        policy_hash: classification.policy_hash,
        actor_class: classification.actor_class,
        hint_complete: false
      }

      case record_triage_decision(delivery_id, trigger, fields) do
        {:ok, triage_seq} ->
          case classification.decision do
            :refuse ->
              refuse_claimed(delivery_id, trigger.identity, "triage_policy_refused", :triage)

            :auto_admit ->
              {:proceed,
               %{
                 triage: %{
                   decision: :auto_admit,
                   class: classification.class,
                   policy_version: classification.policy_version,
                   policy_hash: classification.policy_hash,
                   triage_decision_seq: triage_seq
                 }
               }}

            :hint_gated ->
              {:proceed, %{}}
          end

        {:error, :audit_unavailable} = error ->
          error
      end
    end
  end

  # The event descriptor the policy classifies: the
  # rebuilt Trigger's own fields (never the handoff's
  # claims about them), the handoff's transport as the
  # source, and the configured owner login Intake's
  # sender lock reads — the actor class is derived from
  # these, not asserted by the event.
  defp triage_descriptor(handoff, trigger) do
    %{
      source: Map.get(handoff, "transport") || trigger.transport,
      event_type: trigger.event_type,
      action: trigger.action,
      repo: trigger.repo,
      sender: trigger.sender,
      sender_type: trigger.sender_type,
      owner: Application.get_env(:cybernetic, Intake, [])[:owner]
    }
  end

  defp record_triage_decision(delivery_id, trigger, fields) do
    payload =
      Map.merge(fields, %{
        delivery_id: delivery_id,
        trigger_id: trigger.identity,
        event_type: trigger.event_type,
        action: trigger.action,
        repo: trigger.repo,
        sender: bounded(trigger.sender)
      })

    case Log.record_sync(:hlok_triage_decision, payload) do
      {:ok, seq} -> {:ok, seq}
      {:error, _reason} -> {:error, :audit_unavailable}
    end
  end

  defp dispatch_via_intake(_handoff, delivery_id, trigger, context, extras) do
    intake_context =
      Map.merge(
        %{
          configs: context.configs,
          rules: context.rules,
          modes: context.modes,
          producing_repos: context.producing_repos,
          run_id: nil
        },
        extras
      )

    intake_context =
      case Map.get(context, :admission) do
        callback when is_function(callback, 3) -> Map.put(intake_context, :admission, callback)
        _absent -> intake_context
      end

    {:ok, disposition} = Intake.process_trigger(trigger, intake_context)

    case Log.record_sync(:doorbell_handoff, %{
           delivery_id: delivery_id,
           trigger_id: trigger.identity,
           disposition: disposition.disposition,
           filter_reason: disposition.filter_reason,
           source: "fleet_intake"
         }) do
      {:ok, _seq} ->
        {:ok,
         %{
           outcome: :assessed,
           disposition: disposition,
           filter_reason: disposition.filter_reason,
           delivery_id: delivery_id,
           trigger_id: trigger.identity
         }}

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  # ------------------------------------------------------------------
  # Refusals
  # ------------------------------------------------------------------

  # A refusal of a not-yet-claimed delivery (the replay
  # path: the claim already stands from the first
  # consumption, this records the refusal against it).
  defp refuse(handoff, delivery_id, disposition, reason, stage) do
    record_refusal(delivery_id, bounded(handoff["trigger_id"]), disposition, reason, stage)
  end

  defp refuse_claimed(delivery_id, trigger_id, reason, stage) do
    record_refusal(delivery_id, trigger_id, "ignored_filtered", reason, stage)
  end

  defp record_refusal(delivery_id, trigger_id, disposition, reason, stage) do
    case Log.record_sync(:doorbell_handoff_refused, %{
           delivery_id: delivery_id,
           trigger_id: trigger_id,
           disposition: disposition,
           filter_reason: reason,
           stage: Atom.to_string(stage)
         }) do
      {:ok, _seq} ->
        {:ok,
         %{
           outcome: :refused,
           disposition: disposition,
           filter_reason: reason,
           delivery_id: delivery_id,
           trigger_id: trigger_id
         }}

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  # Bounded audit fields: a claimed identifier is recorded
  # as-is; anything oversize or non-binary is recorded only
  # as its SHA-256 (or nil), so a malformed record cannot
  # grow the chain unbounded — the EventGate recording
  # discipline for unvalidated sender input.
  defp bounded(value) when is_binary(value) and byte_size(value) <= @max_id_bytes, do: value

  defp bounded(value) when is_binary(value),
    do: "sha256:" <> Base.encode16(:crypto.hash(:sha256, value), case: :lower)

  defp bounded(_value), do: nil
end
