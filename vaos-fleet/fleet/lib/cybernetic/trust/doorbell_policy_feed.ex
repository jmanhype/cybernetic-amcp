defmodule Cybernetic.Trust.DoorbellPolicyFeed do
  @moduledoc """
  The producer half of the doorbell policy receipt feed
  (B3 UNI-zrca, Decision 19, 2026-12-23): the key-holding
  side emits the envelope-policy material
  `Cybernetic.Workloads.SDLC.DoorbellIntake`'s policy
  stage consumes, as a receipt file in the PromotionGate
  pattern (B1 slice 4).

  Jay's Decision 19 settled the custody question: the
  fleet daemon stays keyless. The doorbell consumer
  therefore never sees an envelope or a keyring; it is
  configured with a receipt **file path** and the
  expected envelope hash, and reads its policy material
  only from that feed (see `DoorbellIntake`, "Policy").
  This module is the other end of the seam, in its
  in-process form: `emit/5` appends through
  `Cybernetic.Audit.Log` directly, so it runs only
  where the caller's own node hosts both the keys and
  the chain the consumer will read — in practice the
  kit's tests and any in-node operator tooling. It is
  **not** the deployable producer for the daemon's
  chain: a CLI-side process has no `Log`, or a
  different one, and an append there would land in the
  wrong chain (or nowhere — `{:error, :audit_unavailable}`).
  The deployable producer is the standing CLI route
  (below), which appends through the daemon's
  authenticated socket. Stating this plainly is part of
  the Leg CN cure: the first seat review of this seam
  (Leg CL) held the docs to exactly what the code does,
  and the re-check held this module's placement claim
  to the same standard.

  ## What is emitted

  One `Cybernetic.Trust.EnvelopePolicy` decision receipt
  for the request the doorbell gate itself makes —
  `read_only` on one repo — produced by
  `EnvelopePolicy.decide/4` under the caller's signed
  envelope and keys.

  The receipt's `receipt_hash` is an **unkeyed**
  integrity recompute: anyone can compute it, so on its
  own it proves only that the file's body is internally
  consistent — it authenticates nothing. Authenticity
  comes from the audit chain, as on the promotion
  path (whose feed is made safe at its commit
  executor, not in its feed clause) — in a narrower
  form, stated exactly: the commit executor
  additionally requires the daemon's four origin
  stamps on its entry; the doorbell consumer does
  not read them. What substitutes is the sole-writer
  property below. With that stated: `emit/5`
  **appends the decision to the audit log running in
  its own node (`:envelope_policy_decision`) before
  anything is published**, and stamps the entry's
  sequence into the published receipt as `audit_seq`
  (with `ok`, the verdict flag — the same extras the
  CLI artifact carries). The consumer requires the
  chain entry at `audit_seq` to carry the same
  `decision_id` and `receipt_hash` as the receipt it
  is holding, and refuses `policy_unavailable`
  otherwise: a forged or transplanted feed file has
  no matching chain entry — which holds because the
  only writers of this entry type in the kit are the
  daemon's authenticated `policy_decision` append
  and this module, a property the test suite pins by
  scanning for any further writer (see
  `DoorbellIntake`, "Policy", for the same statement
  from the consumer's side).
  The receipt carries no key or signature material, so
  the file needs no protection beyond its mode (0600,
  below); its authenticity rests on the chain, not on
  the file.

  The standing CLI route — `fleet-control
  envelope-decide ENVELOPE REQUEST` with request
  `{"action":"read_only","repo":...}`, its stdout
  redirected onto the feed path — produces the same
  feed format: it appends its decision through the
  daemon's authenticated `policy_decision` socket
  action (the entry additionally carries the daemon's
  transport stamps) and prints the same receipt plus
  `audit_seq`/`ok`. The two artifacts are
  interchangeable **at the consumer**, whose binding
  reads only `decision_id` and `receipt_hash`, which
  both routes record. They are not interchangeable in
  append route or publish discipline: this module
  appends in-process and publishes atomically, never
  on a refusal; the CLI route appends through the
  socket, and a stdout redirect onto the feed path is
  neither atomic nor refusal-aware. One feed format,
  two producers, no new mechanism.

  ## Coverage: one repo per feed

  A feed file holds exactly one receipt, and a receipt
  is a decision for exactly one repo: **a feed covers
  one repo**. A consumer configured with this feed
  refuses deliveries for every other repo
  (`policy_unavailable`) — fail-closed by design, not a
  malfunction — until the seam is extended (a
  repo-to-path map, or a feed holding a set of
  receipts). The fleet's deployed shape has exactly one
  producing repo, so one feed is the honest shape
  today.

  The repo a receipt names is the envelope's
  **canonical** identity — the name this module's
  caller passes to `emit/5` is the name the envelope
  decides under (`recastroom-studio`, the live
  envelope's grant form), not the GitHub full name a
  delivery carries (`jmanhype/recastroom-studio`).
  Producers have always decided under the canonical
  name (the Leg CP live exercise is the proof: the
  full-name decision was refused by the envelope
  itself, the canonical-name one approved); the
  consumer canonicalizes the trigger's full name at
  its edge by stripping the configured fleet-owner
  prefix, exactly and fail-closed (see
  `Cybernetic.Workloads.SDLC.DoorbellIntake`,
  "Policy"). This module does not translate anything:
  emit under the canonical name, or the envelope
  refuses the decision and nothing is published.

  ## Publish discipline

  Mirrors the promotion feed's refresh wrapper
  (`jay-test.sh promotion-feed`):

    * the decision is appended to the audit chain
      **first**; if the append fails, nothing is
      published and the emit is
      `{:error, :audit_unavailable}` — an unaudited
      decision is never published as feed material;
    * an **approved** decision then replaces the feed
      file atomically — write to a temp file in the
      same directory (opened exclusively, so a
      pre-planted file at the temp name cannot redirect
      the write), chmod 0600, rename over the path — so
      a consumer mid-read never sees a torn receipt;
    * a **refused** decision is returned to the caller
      (with its `audit_seq`: the refusal is in the
      chain) and does **not** replace the feed: the
      standing receipt ages out and the consumer fails
      closed on staleness, rather than a refusal being
      republished as fresh material. (A fresh refused
      receipt that an operator writes to the feed by
      hand is still honored by the consumer as
      `envelope_policy_refused` with the decision
      recorded — provided its `audit_seq` names the
      chain entry this emit appended, which is what
      makes the hand-write verifiable. The consumer
      takes the feed as it finds it; this module's
      publish choice is the conservative one, not a
      consumer rule.)
    * a write failure is `{:error, reason}` and leaves
      the previous feed untouched (the temp write either
      renames whole or not at all).

  ## Shadow discipline

  Built and tested in the kit only. Nothing here runs in
  the daemon, no feed path is configured anywhere, and
  deployment (an operator refresh on the key-holding
  side, the consumer configured with the feed path and
  the live envelope hash) is the zrca deployment work
  that follows this leg, separately gated.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Trust.EnvelopePolicy

  @doc """
  Decide `read_only` on `repo` — the envelope's
  canonical repo name, as in "Coverage" above — under
  the signed `envelope` and `keys` at `now` (unix
  seconds), append the decision to the audit chain,
  and — on approval — publish the decision receipt
  (stamped with the chain entry's `audit_seq`) to the
  feed file at `path`.

  Returns `{:ok, receipt}` when an approved receipt was
  published, `{:refused, receipt}` when the envelope
  refused (the refusal is appended to the chain; the
  feed file is untouched), `{:error, :audit_unavailable}`
  when the decision could not be appended (nothing is
  published), or `{:error, reason}` when the approved
  receipt could not be written.
  """
  @spec emit(map(), map(), binary(), Path.t(), integer()) ::
          {:ok, map()} | {:refused, map()} | {:error, term()}
  def emit(envelope, keys, repo, path, now)
      when is_map(envelope) and is_map(keys) and is_binary(repo) and is_binary(path) and
             is_integer(now) do
    {verdict, receipt} =
      EnvelopePolicy.decide(envelope, %{"action" => "read_only", "repo" => repo}, keys, now)

    # The audit binding comes first: the decision lands
    # in the hash-chained log before the receipt exists
    # as feed material, and the published receipt names
    # the entry (`audit_seq`) so the consumer can require
    # the match. The payload is the receipt itself, the
    # same record the daemon writes for the CLI route's
    # `policy_decision` append, minus that route's
    # transport stamps (this append does not travel the
    # socket, and does not claim to).
    payload = Map.new(receipt, fn {key, value} -> {String.to_atom(key), value} end)

    case Log.record_sync(:envelope_policy_decision, payload) do
      {:ok, seq} ->
        receipt =
          Map.merge(receipt, %{"audit_seq" => seq, "ok" => verdict == :approved})

        case verdict do
          :approved -> publish(receipt, path)
          :refused -> {:refused, receipt}
        end

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  # Atomic publish: temp file in the feed's own
  # directory (same filesystem, so the rename is
  # atomic), opened exclusively so a pre-planted file
  # at the temp name cannot redirect the write, mode
  # 0600 before it becomes the feed, then rename over
  # the path. Any failure removes the temp file and
  # leaves the standing feed untouched.
  defp publish(receipt, path) do
    dir = Path.dirname(path)
    tmp = Path.join(dir, ".doorbell-policy-feed.tmp.#{System.unique_integer([:positive])}")

    with :ok <- File.mkdir_p(dir),
         :ok <- File.write(tmp, Jason.encode!(receipt), [:exclusive]),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- File.rename(tmp, path) do
      {:ok, receipt}
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, reason}
    end
  end
end
