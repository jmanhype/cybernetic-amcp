defmodule Cybernetic.Trust.EnvelopePolicy do
  @moduledoc """
  Envelope policy gate + policy decision receipts
  (B1 slice 2: UNI-073v + UNI-9vdp, under Jay's signed
  autonomy-enable envelope, Decision 13, 2026-12-15).

  The signed envelope replaces the human promotion tap for
  in-envelope work: `decide/4` first verifies the envelope
  exactly as `Cybernetic.Trust.EnvelopeVerify` does
  (signature, expiry, required-denied actions), then
  evaluates one requested action against it:

    * actions in `denied_actions` (merge/external/spend
      under the B4 Option A amendment, Jay-ruled
      2026-12-24) refuse; the generic `push` action is
      NOT a repo action and refuses as `unknown_action` —
      the only push-shaped approvals are the named repo
      actions `push_branch` / `pr_create` below, granted
      per-repo in the envelope's `repos[]`, and they are
      NOT a general external grant (external requests
      still refuse while `external.enabled` is false);
    * envelope-mutation actions (`modify_envelope`,
      `amend_envelope`, `sign_envelope`, `widen_envelope`)
      always refuse — agents cannot modify the envelope;
      only Jay's exact-hash signing act can;
    * repo actions (`read_only`, `branch`, `commit_local`,
      and — B4 Option A, Jay-ruled 2026-12-24 — the named
      repo actions `push_branch`, `pr_create`)
      approve only inside a `repos` path glob that grants
      that action — these are the ONLY actions this gate
      can approve (default-deny, B1 gap fix 2026-12-16);
    * the two push-shaped repo actions additionally carry
      a branch requirement (B4 cure, Opus HOLD basis,
      2026-12-24): `push_branch` must name its target in
      the request's `branch` field and `pr_create` its
      head branch in the `head` field, and the named
      branch must match `vaos/*` — the promotion clause's
      branch-name requirement, enforced here in code, not
      prose. A missing branch refuses `branch_required`;
      a branch that is not text, is empty/oversize, or
      does not have the `vaos/<name>` shape refuses
      `branch_malformed`; the default branches `main` and
      `master` refuse `branch_is_default`. The shape is
      checked over the whole string (B4 cure follow-up,
      Opus delta HOLD basis, 2026-12-24): the name must
      be a valid, unambiguous branch ref name, so a
      refspec spelling like `vaos/x:main` — whose git
      destination is `main` — refuses as malformed too,
      as do whitespace, `..`, `//`, `@{`, a trailing `/`
      or `.`, and a `.lock` component. Without this,
      a `push_branch` approval could land on the default
      branch — a merge without Jay's tap, which Option A
      rules out (merge stays denied and Jay's);
    * every other action refuses as `unknown_action`,
      including `autonomy_enable`: enablement was Jay's
      signing act, not a grant this gate can re-approve,
      and an unrecognized action name carries no grant;
    * the single exception to the merge denial is the
      signed `merge_exception` field (union-test
      amendment, Jay-signed 2026-12-18): a `merge`
      request approves only through `decide/5` when it
      matches the exception's repo, branch, exact path,
      and pinned content hash exactly, AND the caller
      supplies verified audit-chain state showing no
      `merge_exception_claimed`,
      `merge_exception_consumed`, or
      `merge_exception_claim_orphaned` record for this
      envelope hash. Missing or uncertain audit state
      refuses; `decide/4` (no audit state) always
      refuses a merge. Every other merge refuses with
      the existing denied reason;
    * `spend_usd` above the envelope caps refuses (signed
      caps are 0/0: any spend refuses);
    * external requests refuse while `external.enabled`
      is false, and outside named domains when enabled;
    * anything malformed or unrecognized refuses.
      Fail-closed is the default, never approval.

  Every decision — approved or refused — returns a policy
  decision receipt (UNI-9vdp): a deterministic
  `decision_id`, the envelope `full_coverage_hash` it was
  decided under, verdict, machine-readable reasons, and a
  `receipt_hash` over the canonical receipt body. The
  receipt carries no key or signature material, so it can
  cross the control socket and land in the daemon's
  hash-chained audit log (`policy_decision` action),
  where a duplicate `decision_id` refuses. That is the
  "out-of-envelope refused + audited" half of the
  acceptance; this module itself writes nothing.
  """

  alias Cybernetic.Trust.EnvelopeVerify

  @envelope_mutation_actions ~w(modify_envelope amend_envelope sign_envelope widen_envelope)
  @repo_actions ~w(read_only branch commit_local push_branch pr_create)
  # The push-shaped repo actions and the request field
  # that names the branch each one targets: `push_branch`
  # pushes its `branch`; `pr_create` opens a PR from its
  # `head` branch. Both must match `vaos/*` (see
  # check_branch/3).
  @branch_fields %{"push_branch" => "branch", "pr_create" => "head"}
  @default_branches ~w(main master)
  @max_text_bytes 256

  @doc """
  Decide one request under a signed envelope.

  `request` is `%{"action" => action}` plus optional
  `"repo"` (path the action targets), `"spend_usd"`
  (integer dollars), and `"external_domain"`. The
  push-shaped repo actions require a branch field:
  `"branch"` for `push_branch`, `"head"` for
  `pr_create` (its head branch); the named branch must
  match `vaos/*` or the request refuses. `keys`/`now`
  are as in `EnvelopeVerify.verify/3`.

  Returns `{:approved, receipt}` or `{:refused, receipt}`;
  there is no error tuple — a malformed request or an
  unverifiable envelope is a refusal with reasons, so the
  caller always has a receipt to audit.
  """
  @spec decide(term(), term(), map(), integer()) ::
          {:approved, map()} | {:refused, map()}
  def decide(envelope, request, keys, now)
      when is_map(keys) and is_integer(now) do
    decide(envelope, request, keys, now, audit_state: :missing)
  end

  @doc """
  Decide with caller-supplied audit-chain state (the
  merge-exception claim store). `opts[:audit_state]` is
  `:missing` (no state supplied — the `decide/4`
  default), `:uncertain` (the chain could not be read
  or verified), or `{:ok, entries}` where `entries`
  are the audit chain's decoded entry maps as read by
  a trusted caller (the fleet-control CLI reads the
  chain from disk and verifies it before supplying
  entries). Only a `merge` request under a signed
  `merge_exception` consults the state, and it refuses
  unless the state is `{:ok, entries}` with no claim
  record for this envelope hash. The state is evidence
  the caller gathered, never a caller assertion: a
  merge approval additionally requires the envelope's
  own signature verification to pass in `decide/5`
  itself, and the executor's atomic claim append
  (single-flight, hash-chained) is the second,
  independent check before any covered operation.
  """
  @spec decide(term(), term(), map(), integer(), keyword()) ::
          {:approved, map()} | {:refused, map()}
  def decide(envelope, request, keys, now, opts)
      when is_map(keys) and is_integer(now) and is_list(opts) do
    # A non-keyword opts list is a caller bug; treat
    # the audit state as uncertain (merge refuses)
    # rather than raising out of a decision.
    audit_state =
      if Keyword.keyword?(opts),
        do: Keyword.get(opts, :audit_state, :missing),
        else: :uncertain

    reasons =
      []
      |> check_envelope(envelope, keys, now)
      |> check_request(envelope, request, audit_state)

    verdict = if reasons == [], do: "approved", else: "refused"
    receipt = build_receipt(envelope, request, verdict, reasons, now)
    {if(verdict == "approved", do: :approved, else: :refused), receipt}
  end

  defp check_envelope(reasons, envelope, keys, now) do
    case EnvelopeVerify.verify(envelope, keys, now) do
      :ok -> reasons
      {:error, reason} -> reasons ++ ["envelope_unverified:#{reason}"]
    end
  end

  defp check_request(reasons, envelope, request, audit_state) when is_map(request) do
    action = request["action"]

    cond do
      not text?(action) ->
        reasons ++ ["malformed_request"]

      action in @envelope_mutation_actions ->
        reasons ++ ["envelope_immutable_to_agents"]

      action == "merge" and is_map(envelope) and is_map(envelope["merge_exception"]) ->
        reasons
        |> check_merge_exception(envelope, request, audit_state)
        |> check_spend(envelope, request)
        |> check_external(envelope, request)

      denied?(envelope, action) ->
        reasons ++ ["denied_action:#{action}"]

      true ->
        reasons
        |> check_repo_action(envelope, request)
        |> check_spend(envelope, request)
        |> check_external(envelope, request)
    end
  end

  defp check_request(reasons, _envelope, _request, _audit_state),
    do: reasons ++ ["malformed_request"]

  # The merge-exception branch. The envelope's exception
  # shape itself was strictly validated by
  # EnvelopeVerify during check_envelope (a malformed
  # exception already added envelope_unverified), so the
  # values read here are the pinned ones. The request
  # must name the exception's repo root, branch, the one
  # exact path, and the pinned content hash; the audit
  # state must be verified entries showing no claim
  # record of any kind for this envelope hash.
  @merge_claim_types ~w(merge_exception_claimed merge_exception_consumed
                        merge_exception_claim_orphaned)

  defp check_merge_exception(reasons, envelope, request, audit_state) do
    exception = envelope["merge_exception"]

    if not (exception["repo"] == "jmanhype/recastroom-studio" and
              is_binary(exception["repo_path_glob"]) and
              is_binary(exception["target_branch"]) and
              is_binary(exception["file_content_sha256"])) do
      # Malformed exception shape (EnvelopeVerify has
      # already refused the envelope itself): refuse the
      # request too, never crash on the malformed fields.
      reasons ++ ["merge_exception_repo_mismatch"]
    else
      check_merge_exception_match(reasons, envelope, request, audit_state)
    end
  end

  defp check_merge_exception_match(reasons, envelope, request, audit_state) do
    exception = envelope["merge_exception"]
    path = request["path"]
    full = if text?(request["repo"]) and text?(path), do: request["repo"] <> "/" <> path

    reasons =
      cond do
        not text?(request["repo"]) or not text?(path) or
            not text?(request["target_branch"]) or
            not text?(request["file_content_sha256"]) ->
          reasons ++ ["malformed_request"]

        request["repo"] <> "/" !=
            String.trim_trailing(exception["repo_path_glob"], "**") ->
          reasons ++ ["merge_exception_repo_mismatch"]

        not glob_match?(exception["repo_path_glob"], full) ->
          reasons ++ ["merge_exception_repo_mismatch"]

        request["target_branch"] != exception["target_branch"] ->
          reasons ++ ["merge_exception_branch_mismatch"]

        path != exception_path(exception) ->
          reasons ++ ["merge_exception_path_mismatch"]

        request["file_content_sha256"] != exception["file_content_sha256"] ->
          reasons ++ ["merge_exception_content_hash_mismatch"]

        true ->
          reasons
      end

    if "malformed_request" in reasons or
         Enum.any?(reasons, &String.starts_with?(&1, "merge_exception_")) do
      reasons
    else
      reasons ++ merge_claim_reasons(audit_state, receipt_envelope_hash(envelope))
    end
  end

  # The one permitted path, read defensively: a
  # malformed exception (already refused as
  # envelope_unverified) must refuse here too, never
  # crash the decision.
  defp exception_path(%{"paths_exactly" => [path]}), do: path
  defp exception_path(_exception), do: nil

  defp merge_claim_reasons(:missing, _hash),
    do: ["merge_exception_audit_state_missing"]

  defp merge_claim_reasons(:uncertain, _hash),
    do: ["merge_exception_audit_uncertain"]

  defp merge_claim_reasons({:ok, entries}, hash) when is_list(entries) do
    found =
      Enum.filter(entries, fn
        %{"type" => type, "payload" => %{"envelope_hash" => ^hash}}
        when type in @merge_claim_types ->
          true

        _other ->
          false
      end)

    types = Enum.map(found, & &1["type"])

    cond do
      "merge_exception_consumed" in types -> ["merge_exception_consumed"]
      "merge_exception_claimed" in types -> ["merge_exception_already_claimed"]
      "merge_exception_claim_orphaned" in types -> ["merge_exception_claim_orphaned"]
      true -> []
    end
  end

  defp merge_claim_reasons(_other, _hash),
    do: ["merge_exception_audit_uncertain"]

  defp denied?(envelope, action) when is_map(envelope) do
    case envelope["denied_actions"] do
      denied when is_list(denied) -> action in denied
      _other -> true
    end
  end

  defp denied?(_envelope, _action), do: true

  defp check_repo_action(reasons, envelope, %{"action" => action} = request)
       when action in @repo_actions do
    repo = request["repo"]

    reasons =
      cond do
        not text?(repo) ->
          reasons ++ ["repo_required"]

        repo_granted?(envelope, repo, action) ->
          reasons

        true ->
          reasons ++ ["repo_action_not_granted:#{action}"]
      end

    check_branch(reasons, action, request)
  end

  # Branch-name enforcement for the push-shaped repo
  # actions (B4 cure, Opus HOLD basis 2026-12-24). The
  # promotion clause requires branch names `vaos/*`;
  # before this check that requirement was prose only and
  # `check_repo_action` approved `push_branch` to ANY
  # branch — including the default branch, where a direct
  # push effects a merge without Jay's tap, which Option
  # A rules out. The reasons are fixed strings, as
  # everywhere in this module: the untrusted branch text
  # never enters the receipt.
  defp check_branch(reasons, action, request) do
    case Map.fetch(@branch_fields, action) do
      :error ->
        reasons

      {:ok, field} ->
        branch = request[field]

        cond do
          is_nil(branch) ->
            reasons ++ ["branch_required"]

          not text?(branch) ->
            reasons ++ ["branch_malformed"]

          branch in @default_branches ->
            reasons ++ ["branch_is_default"]

          not vaos_branch?(branch) ->
            reasons ++ ["branch_malformed"]

          true ->
            reasons
        end
    end
  end

  # The `vaos/*` shape, validated as a WHOLE string
  # (B4 cure follow-up, Opus delta HOLD basis
  # 2026-12-24). The first cure checked only the prefix
  # — split on the first "/" and a non-empty remainder —
  # so `vaos/x:main` approved; in git that string is a
  # refspec whose destination is `main`, a push to the
  # default branch in another spelling, and `vaos/x
  # main` (whitespace) and `vaos/x:refs/heads/main`
  # approved the same way. The branch must now be
  # exactly `vaos/<name>` where the full string is a
  # valid, unambiguous branch ref name: the character
  # rule below admits only the characters a fleet branch
  # name carries (ruling out `:`, whitespace, `~^?*[\`,
  # `@`, and control characters outright), and the
  # explicit rejections rule out the shapes git itself
  # rejects or reads ambiguously — `..`, `//`, `@{`, a
  # trailing `/` or `.`, and a `.lock` suffix on any
  # path component. Anything else is not a fleet
  # promotion branch and refuses `branch_malformed`.
  defp vaos_branch?(branch) do
    Regex.match?(~r/\Avaos\/[A-Za-z0-9][A-Za-z0-9._\-\/]*\z/u, branch) and
      not String.contains?(branch, ["..", "//", "@{"]) and
      not String.ends_with?(branch, ["/", "."]) and
      branch
      |> String.split("/")
      |> Enum.all?(fn component -> not String.ends_with?(component, ".lock") end)
  end

  defp check_repo_action(reasons, _envelope, %{"action" => _action}) do
    # Default-deny (B1 gap fix 2026-12-16): only the repo
    # actions above can approve, and only inside a granted
    # glob. Any other action — unknown names and
    # `autonomy_enable` alike — carries no grant in the
    # envelope's `repos` and refuses. The reason is a fixed
    # string: echoing the untrusted action name would break
    # the receipt reason vocabulary (and leak caller text
    # into the audit record); the receipt's `action` field
    # already names what was refused.
    reasons ++ ["unknown_action"]
  end

  defp repo_granted?(envelope, repo, action) when is_map(envelope) do
    case envelope["repos"] do
      repos when is_list(repos) ->
        Enum.any?(repos, fn
          %{"path_glob" => glob, "actions" => actions}
          when is_binary(glob) and is_list(actions) ->
            action in actions and glob_match?(glob, repo)

          _other ->
            false
        end)

      _other ->
        false
    end
  end

  defp repo_granted?(_envelope, _repo, _action), do: false

  # Only the envelope's own glob shape: "prefix/**" matches
  # the prefix and everything under it; anything else is an
  # exact match. No other wildcard is honored.
  defp glob_match?(glob, path) do
    case String.split(glob, "/**", parts: 2) do
      [prefix, ""] -> path == prefix or String.starts_with?(path, prefix <> "/")
      _other -> glob == path
    end
  end

  defp check_spend(reasons, envelope, request) do
    case Map.get(request, "spend_usd", 0) do
      spend when is_integer(spend) and spend >= 0 ->
        caps = if is_map(envelope), do: envelope["spend"], else: nil

        cond do
          spend == 0 ->
            reasons

          is_map(caps) and is_integer(caps["per_item_cap"]) and
              spend <= caps["per_item_cap"] ->
            reasons

          true ->
            reasons ++ ["spend_above_cap"]
        end

      _other ->
        reasons ++ ["malformed_spend"]
    end
  end

  defp check_external(reasons, envelope, request) do
    case Map.get(request, "external_domain") do
      nil ->
        reasons

      domain when is_binary(domain) ->
        external = if is_map(envelope), do: envelope["external"], else: nil

        cond do
          not is_map(external) -> reasons ++ ["external_disabled"]
          external["enabled"] != true -> reasons ++ ["external_disabled"]
          domain in List.wrap(external["domains"]) -> reasons
          true -> reasons ++ ["external_domain_not_named"]
        end

      _other ->
        reasons ++ ["malformed_external_domain"]
    end
  end

  defp text?(value),
    do: is_binary(value) and value != "" and byte_size(value) <= @max_text_bytes

  # A refused receipt must still validate so the refusal can
  # be audited: an envelope whose stated hash is missing or
  # malformed binds the receipt to the computed coverage
  # hash of what was presented (or the zero hash for a
  # non-map), never to an empty string the validator rejects.
  defp receipt_envelope_hash(envelope) when is_map(envelope) do
    stated = envelope["full_coverage_hash"]

    if is_binary(stated) and Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, stated) do
      stated
    else
      case EnvelopeVerify.full_coverage_hash(envelope) do
        {:ok, computed} -> computed
        {:error, _reason} -> "sha256:" <> String.duplicate("0", 64)
      end
    end
  end

  defp receipt_envelope_hash(_envelope), do: "sha256:" <> String.duplicate("0", 64)

  defp build_receipt(envelope, request, verdict, reasons, now) do
    request = if is_map(request), do: request, else: %{}

    body = %{
      "action" => if(text?(request["action"]), do: request["action"], else: "malformed"),
      "repo" => if(text?(request["repo"]), do: request["repo"], else: ""),
      "spend_usd" =>
        if(is_integer(request["spend_usd"]) and request["spend_usd"] >= 0,
          do: request["spend_usd"],
          else: 0
        ),
      "external_domain" =>
        if(text?(request["external_domain"]), do: request["external_domain"], else: ""),
      "envelope_hash" => receipt_envelope_hash(envelope),
      "verdict" => verdict,
      "reasons" => reasons,
      "decided_at" => now |> DateTime.from_unix!() |> DateTime.to_iso8601(),
      "policy" => "envelope_policy_b1_slice2"
    }

    hash = receipt_hash(body)

    Map.merge(body, %{
      "decision_id" => "policy-" <> String.slice(hash, 7, 24),
      "receipt_hash" => hash
    })
  end

  @doc """
  Receipt hash: sha256 over the canonical JSON of the
  receipt body (every field except `decision_id` and
  `receipt_hash` themselves).
  """
  @spec receipt_hash(map()) :: String.t()
  def receipt_hash(receipt) when is_map(receipt) do
    body = Map.drop(receipt, ["decision_id", "receipt_hash"])

    case EnvelopeVerify.canonical_json(body) do
      {:ok, json} ->
        "sha256:" <> (:crypto.hash(:sha256, json) |> Base.encode16(case: :lower))

      {:error, _reason} ->
        "sha256:" <> String.duplicate("0", 64)
    end
  end

  @doc """
  Validate a receipt crossing the control socket: exact
  field set, bounded text, verdict/reasons consistency,
  and a `receipt_hash`/`decision_id` that recompute.
  Anything else is malformed, never audited as a decision.
  """
  @spec validate_receipt(term()) :: :ok | {:error, atom()}
  def validate_receipt(receipt) when is_map(receipt) do
    fields =
      ~w(action repo spend_usd external_domain envelope_hash verdict
         reasons decided_at policy decision_id receipt_hash)

    cond do
      Enum.sort(Map.keys(receipt)) != Enum.sort(fields) ->
        {:error, :receipt_fields}

      not text?(receipt["action"]) or not is_binary(receipt["repo"]) or
          byte_size(receipt["repo"]) > @max_text_bytes or
          not is_binary(receipt["external_domain"]) or
          byte_size(receipt["external_domain"]) > @max_text_bytes ->
        {:error, :receipt_text}

      not (is_integer(receipt["spend_usd"]) and receipt["spend_usd"] >= 0) ->
        {:error, :receipt_spend}

      not (is_binary(receipt["envelope_hash"]) and
               Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, receipt["envelope_hash"])) ->
        {:error, :receipt_envelope_hash}

      receipt["verdict"] not in ["approved", "refused"] ->
        {:error, :receipt_verdict}

      not valid_reasons?(receipt["reasons"]) ->
        {:error, :receipt_reasons}

      receipt["verdict"] == "approved" and receipt["reasons"] != [] ->
        {:error, :receipt_verdict_reasons}

      receipt["verdict"] == "refused" and receipt["reasons"] == [] ->
        {:error, :receipt_verdict_reasons}

      receipt["policy"] != "envelope_policy_b1_slice2" ->
        {:error, :receipt_policy}

      not match?({:ok, _, _}, DateTime.from_iso8601(to_string(receipt["decided_at"]))) ->
        {:error, :receipt_decided_at}

      receipt["receipt_hash"] != receipt_hash(receipt) ->
        {:error, :receipt_hash_mismatch}

      receipt["decision_id"] !=
          "policy-" <> String.slice(receipt["receipt_hash"], 7, 24) ->
        {:error, :receipt_decision_id}

      true ->
        :ok
    end
  end

  def validate_receipt(_other), do: {:error, :receipt_not_a_map}

  defp valid_reasons?(reasons) when is_list(reasons) and length(reasons) <= 8 do
    Enum.all?(reasons, fn reason ->
      is_binary(reason) and byte_size(reason) <= @max_text_bytes and
        Regex.match?(~r/\A[a-z0-9_:\-]+\z/, reason)
    end)
  end

  defp valid_reasons?(_other), do: false
end
