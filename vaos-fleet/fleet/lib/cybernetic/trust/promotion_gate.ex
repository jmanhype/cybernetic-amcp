defmodule Cybernetic.Trust.PromotionGate do
  @moduledoc """
  B1 slice 3: wire the envelope policy gate into the
  SDLC promotion path so it is load-bearing, not just
  callable (UNI-073v follow-through, 2026-12-15).

  Before this slice a `:verified` gate verdict still
  waited for a human promotion tap, and
  `EnvelopePolicy.decide/4` decided nothing the fleet
  acted on. Now `Cybernetic.Workloads.SDLC.gate_patch`
  asks here after the 5-gate stack:

    * `:verified` + an **approved** envelope policy
      decision for `commit_local` in the target repo
      → `:auto_promotable` — the signed envelope
      replaces the human tap for in-envelope work.
    * `:verified` + a **refused** decision →
      `:promotion_blocked` — out-of-envelope work does
      not promote, and the refusal receipt is the
      audited reason.
    * `:human_required` stays `:human_required`
      regardless of the envelope: the envelope never
      launders a hygiene flag into an approval. (Gate 4
      itself changed under Jay's 2026-12-28 ruling —
      machine hygiene proven, on the dwaz accrual and
      the pytest-cure record: a machine `:pass` now
      discharges gate 4's flag before the status reaches
      this gate, so a `:human_required` arriving here is
      a machine-held hygiene flag or a ratchet flag, and
      it stays human exactly as before.)
    * `:rejected` / `:incomplete` never promote.
    * No envelope configured → `:human_promotion`,
      the exact pre-slice behavior. Fail-closed: an
      unconfigured or malformed promotion config can
      never yield `:auto_promotable`.
    * **Standing hold (B4 wiring, 2026-12-28):** the
      promotion config may carry the node's unattended
      standing (`standing: :graduated | :quarantined`),
      fed by the SDLC workload from the demotion state
      machine (UNI-787h). While `:quarantined`, a
      decision that would be `:auto_promotable` is held
      to `:human_promotion` — auto-promotion stops until
      re-graduation (UNI-z1ca) restores standing. The
      decision receipt is retained and the result
      carries `held_by: :standing_quarantine`, so the
      held decision stays auditable: the record shows
      the envelope approved and standing held it. No
      other outcome changes (`:promotion_blocked`,
      `:human_required`, the unconfigured human path),
      and a config without a `:standing` key decides
      exactly as before this wiring.

  Promotion here means local promotion only
  (`commit_local`): push/merge/external/spend remain
  denied in the signed envelope, so nothing here can
  open a PR or merge. That authority jump is B4's,
  under a further Jay ruling.

  Key custody honesty (unchanged from slice 2): the
  daemon holds no signing key. A caller either
  injects `%{envelope, keys, repo}` (operator/test
  seam; `decide/4` verifies the envelope) or a
  pre-decided `%{receipt}` from the CLI-local
  `envelope-decide` path, which is re-validated here
  (`validate_receipt/1`: hash/id recompute, verdict
  consistency) before it can promote anything. A
  receipt for a different action than `commit_local`
  never promotes.
  """

  alias Cybernetic.Trust.EnvelopePolicy

  @type status ::
          :auto_promotable
          | :promotion_blocked
          | :human_required
          | :human_promotion
          | :not_promotable

  @doc """
  Decide promotion for one gated patch.

  `gate_status` is the SDLC gate verdict atom.
  `promotion` is `nil` (unconfigured, legacy human
  path), `%{envelope: env, keys: keys, repo: repo}`
  with optional `:now` (unix seconds), or
  `%{receipt: receipt}` (a slice-2 decision receipt).

  Returns `%{status, receipt}` where `receipt` is the
  policy decision receipt or `nil` when no decision
  was made. The caller audits the receipt; a
  promotion that cannot be audited must not be
  reported auto-promotable by the caller. When the
  standing hold applies (see the moduledoc), the map
  also carries `held_by: :standing_quarantine` and
  the receipt is the retained policy decision.
  """
  @spec decide(atom(), map() | nil) ::
          %{
            optional(:held_by) => :standing_quarantine,
            status: status(),
            receipt: map() | nil
          }
  def decide(gate_status, promotion) do
    decision = decide_promotion(gate_status, promotion)

    if standing_quarantined?(promotion) and decision.status == :auto_promotable do
      %{
        status: :human_promotion,
        receipt: decision.receipt,
        held_by: :standing_quarantine
      }
    else
      decision
    end
  end

  # The standing hold reads only the config's
  # `:standing` key; every other config shape decides
  # exactly as the pre-wiring clauses below.
  defp standing_quarantined?(%{standing: :quarantined}), do: true
  defp standing_quarantined?(_promotion), do: false

  defp decide_promotion(gate_status, promotion)

  defp decide_promotion(:human_required, _promotion),
    do: %{status: :human_required, receipt: nil}

  defp decide_promotion(status, _promotion) when status in [:rejected, :incomplete],
    do: %{status: :not_promotable, receipt: nil}

  defp decide_promotion(:verified, nil), do: %{status: :human_promotion, receipt: nil}

  defp decide_promotion(:verified, %{receipt: receipt}) do
    cond do
      EnvelopePolicy.validate_receipt(receipt) != :ok ->
        %{status: :promotion_blocked, receipt: nil}

      receipt["action"] != "commit_local" ->
        %{status: :promotion_blocked, receipt: receipt}

      receipt["verdict"] == "approved" ->
        %{status: :auto_promotable, receipt: receipt}

      true ->
        %{status: :promotion_blocked, receipt: receipt}
    end
  end

  # B1 slice 4 receipt-feed seam: the live node is
  # configured with a receipt FILE refreshed out-of-band
  # by the CLI-local `envelope-decide` path (daemon stays
  # keyless). The file is read fresh at gate time and the
  # receipt must validate, name `commit_local`, the exact
  # configured repo and envelope hash, and be no older
  # than `max_age_seconds` (default 3600). Missing,
  # malformed, stale, or mismatched feed fails closed to
  # the human path; a fresh refused receipt blocks.
  defp decide_promotion(:verified, %{receipt_path: path, repo: repo, envelope_hash: hash} = promotion)
      when is_binary(path) and is_binary(repo) and is_binary(hash) do
    now = Map.get(promotion, :now) || System.os_time(:second)
    max_age = Map.get(promotion, :max_age_seconds, 3600)

    with {:ok, raw} <- File.read(path),
         {:ok, receipt} <- Jason.decode(raw),
         true <- is_map(receipt),
         :ok <- EnvelopePolicy.validate_receipt(Map.drop(receipt, ["audit_seq", "ok"])),
         true <- receipt["action"] == "commit_local",
         true <- receipt["repo"] == repo,
         true <- receipt["envelope_hash"] == hash,
         {:ok, decided_at, _} <- DateTime.from_iso8601(receipt["decided_at"] || ""),
         age = now - DateTime.to_unix(decided_at),
         true <- age >= -60 and age <= max_age do
      # Retain audit_seq: the commit executor binds the
      # receipt to its hash-chained audit entry
      # (provenance), so a forged feed file cannot
      # authorize a commit.
      receipt = Map.drop(receipt, ["ok"])

      if receipt["verdict"] == "approved" do
        %{status: :auto_promotable, receipt: receipt}
      else
        %{status: :promotion_blocked, receipt: receipt}
      end
    else
      _ -> %{status: :human_promotion, receipt: nil}
    end
  end

  defp decide_promotion(:verified, %{envelope: envelope, keys: keys, repo: repo} = promotion)
      when is_map(keys) and is_binary(repo) do
    now = Map.get(promotion, :now) || System.os_time(:second)

    {verdict, receipt} =
      EnvelopePolicy.decide(
        envelope,
        %{"action" => "commit_local", "repo" => repo},
        keys,
        now
      )

    status = if verdict == :approved, do: :auto_promotable, else: :promotion_blocked
    %{status: status, receipt: receipt}
  end

  # Malformed promotion config on a verified patch:
  # fail closed to the human path, never auto.
  defp decide_promotion(:verified, _malformed), do: %{status: :human_promotion, receipt: nil}

  defp decide_promotion(_other_status, _promotion), do: %{status: :not_promotable, receipt: nil}
end
