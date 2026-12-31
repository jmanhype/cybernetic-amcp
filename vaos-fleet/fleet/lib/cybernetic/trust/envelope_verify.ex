defmodule Cybernetic.Trust.EnvelopeVerify do
  @moduledoc """
  Signature verification wiring for the Jay transition envelope
  (UNI-f2i3 / UNI-yrzo prep leg).

  The bounded-swarm ruling validator checks that a signature is
  *declared*; it never verifies one. This module is the host-side
  verifier that makes the ruling session sign-once:

    1. Recompute `full_coverage_hash` over the envelope exactly as
       the draft was hashed: canonical JSON (sorted keys, `,`/`:
       separators, ASCII-escaped strings — byte-identical to
       Python `json.dumps(sort_keys=True, separators=(",", ":"),
       ensure_ascii=True)`) over every field except `signature`,
       `signer`, `signed_at`, `content_hash`, and
       `full_coverage_hash` itself. Note `signature_alg`, `key_id`,
       and `expiry_review_date` ARE bound: filling Jay's fields
       changes the hash, which must be recomputed before signing —
       `full_coverage_hash/1` is that recompute.
    2. Verify the signature over the UTF-8 bytes of the
       `"sha256:<64hex>"` string (the draft's signed_payload_spec):
       `hmac-sha256` (hex MAC, keyring from
       `Cybernetic.Audit.AnchorHmac`, revoked keys verify nothing)
       or `ed25519` (base64 signature, caller-supplied public keys
       by key id). No other algorithm is accepted; there is no
       `none` downgrade.
    3. Fail closed on `JAY_FILL` placeholders, missing/expired
       expiry, or a `denied_actions` list that no longer denies
       merge/external/spend.
       `autonomy_enable` was removed from the required-denied list
       2026-12-15 under Jay's Decision 13 (observe waived, enable
       autonomy now). `push` was removed from the required-denied
       list 2026-12-24 under Jay's B4 Option A ruling (auto-PR
       only, merge stays Jay's): the generic `push` action stays
       denied by `EnvelopePolicy` default-deny, and the only
       push-shaped grants an envelope may carry are the named
       repo actions `push_branch` / `pr_create` in `repos[]` —
       named repo actions, NOT a general external grant:
       `external` remains required-denied here and disabled in
       the envelope, and merge/external/spend remain required.
    4. Fail closed on a malformed T4 coder-cap rule when
       `threshold_values` is present: either the legacy
       `T4_coder_admissions_per_day_never_auto_widens` alone
       (positive integer — the signed 968a66ea shape, still
       valid) or the bounded auto-widen triple alone
       (start >= 1, step >= 1, hard_max >= start, hard_max
       <= 50). Both present is a dual rule and refuses;
       a partial triple refuses. Envelopes without
       `threshold_values` (pre-threshold drafts) are
       unaffected.
    5. Fail closed on a malformed `merge_exception` when
       present (union-test merge-exception amendment,
       Jay-signed 2026-12-18, hash df8d24ae…): the field
       is validated against the exact permitted shape —
       operation `merge`, `max_merges` exactly 1,
       `single_use` true, the one repo/branch/path, the
       pinned content hash and byte/line counts, the
       `repo_path_glob` cross-checked against `repos[]`,
       covered operations exactly the enumerated set,
       and no unknown keys. Any deviation refuses the
       envelope; absence of the field is the pre-amendment
       behavior (merge fully denied). The general
       `denied_actions` requirement is unchanged: push and
       merge stay in the denied list; the exception lives
       in its own field and is enforced by
       `Cybernetic.Trust.EnvelopePolicy`.

  This module holds no keys and signs nothing. It cannot create a
  ruling: an unsigned or placeholder envelope verifies as an
  error, never as a pass.
  """

  alias Cybernetic.Audit.AnchorHmac

  @hash_excluded ~w(signature signer signed_at content_hash full_coverage_hash)
  @required_denied ~w(merge external spend)
  @algorithms ~w(hmac-sha256 ed25519)

  @doc """
  Canonical JSON, byte-identical to Python
  `json.dumps(term, sort_keys=True, separators=(",", ":"),
  ensure_ascii=True)` for maps with string keys, lists, strings,
  integers, booleans, and nil. Floats and other terms are refused
  rather than risking a representation mismatch.
  """
  @spec canonical_json(term()) :: {:ok, binary()} | {:error, :unsupported_term}
  def canonical_json(term) do
    case encode(term) do
      {:ok, iodata} -> {:ok, IO.iodata_to_binary(iodata)}
      err -> err
    end
  end

  defp encode(nil), do: {:ok, "null"}
  defp encode(true), do: {:ok, "true"}
  defp encode(false), do: {:ok, "false"}
  defp encode(n) when is_integer(n), do: {:ok, Integer.to_string(n)}

  defp encode(s) when is_binary(s) do
    if String.valid?(s), do: {:ok, [?", escape(s), ?"]}, else: {:error, :unsupported_term}
  end

  defp encode(list) when is_list(list) do
    case encode_all(list) do
      {:ok, parts} -> {:ok, [?[, Enum.intersperse(parts, ?,), ?]]}
      err -> err
    end
  end

  defp encode(map) when is_map(map) do
    if Enum.all?(Map.keys(map), &(is_binary(&1) and String.valid?(&1))) do
      parts =
        map
        |> Enum.sort_by(fn {k, _v} -> k end)
        |> Enum.map(fn {k, v} ->
          case encode(v) do
            {:ok, encoded} -> {:ok, [?", escape(k), ?", ?:, encoded]}
            err -> err
          end
        end)

      case collect(parts) do
        {:ok, parts} -> {:ok, [?{, Enum.intersperse(parts, ?,), ?}]}
        err -> err
      end
    else
      {:error, :unsupported_term}
    end
  end

  defp encode(_other), do: {:error, :unsupported_term}

  defp encode_all(list) do
    list |> Enum.map(&encode/1) |> collect()
  end

  defp collect(results) do
    Enum.reduce_while(results, {:ok, []}, fn
      {:ok, part}, {:ok, acc} -> {:cont, {:ok, acc ++ [part]}}
      {:error, _} = err, _acc -> {:halt, err}
    end)
  end

  # Python ensure_ascii escaping: quote, backslash, the short
  # control escapes, and \uXXXX (surrogate pairs above U+FFFF) for
  # everything outside printable ASCII.
  defp escape(string) do
    for <<cp::utf8 <- string>>, into: "" do
      case cp do
        ?" -> "\\\""
        ?\\ -> "\\\\"
        ?\n -> "\\n"
        ?\r -> "\\r"
        ?\t -> "\\t"
        0x08 -> "\\b"
        0x0C -> "\\f"
        cp when cp >= 0x20 and cp < 0x7F -> <<cp>>
        cp when cp <= 0xFFFF -> "\\u" <> hex4(cp)
        cp -> surrogate_pair(cp)
      end
    end
  end

  defp hex4(cp),
    do: cp |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(4, "0")

  defp surrogate_pair(cp) do
    v = cp - 0x10000
    "\\u" <> hex4(0xD800 + div(v, 0x400)) <> "\\u" <> hex4(0xDC00 + rem(v, 0x400))
  end

  @doc """
  Recompute the envelope's full-coverage hash (`"sha256:<64hex>"`)
  over all non-signature fields, as specified in the moduledoc.
  """
  @spec full_coverage_hash(term()) :: {:ok, String.t()} | {:error, atom()}
  def full_coverage_hash(envelope) when is_map(envelope) do
    body = Map.drop(envelope, @hash_excluded)

    case canonical_json(body) do
      {:ok, json} ->
        digest = :crypto.hash(:sha256, json) |> Base.encode16(case: :lower)
        {:ok, "sha256:" <> digest}

      err ->
        err
    end
  end

  def full_coverage_hash(_other), do: {:error, :envelope_not_a_map}

  @doc """
  Verify a signed envelope.

  `keys` is `%{hmac_keyring: AnchorHmac.keyring(),
  ed25519_public_keys: %{key_id => 32-byte public key}}` (either
  may be omitted if unused). `now` is unix seconds, used for key
  windows and the expiry date check (UTC date of `now` must be on
  or before `expiry_review_date`).

  Returns `:ok` only when every check passes; otherwise
  `{:error, reason}` naming the first failed check.
  """
  @spec verify(term(), map(), integer()) :: :ok | {:error, atom()}
  def verify(envelope, keys, now)
      when is_map(envelope) and is_map(keys) and is_integer(now) do
    with :ok <- check_no_placeholders(envelope),
         :ok <- check_denied_actions(envelope),
         :ok <- check_t4_coder_rule(envelope),
         :ok <- check_merge_exception(envelope),
         :ok <- check_expiry(envelope, now),
         {:ok, hash} <- check_hash(envelope),
         :ok <- check_signature(envelope, keys, hash, now) do
      :ok
    end
  end

  def verify(_envelope, _keys, _now), do: {:error, :malformed_envelope}

  defp check_no_placeholders(envelope) do
    fields = ~w(signature signer signed_at signature_alg key_id expiry_review_date)

    cond do
      Enum.any?(fields, fn f ->
        v = Map.get(envelope, f)
        not is_binary(v) or v == "" or String.starts_with?(v, "JAY_FILL")
      end) ->
        {:error, :unsigned_or_placeholder}

      not match?({:ok, _, _}, DateTime.from_iso8601(envelope["signed_at"])) ->
        {:error, :invalid_signed_at}

      envelope["signature_alg"] not in @algorithms ->
        {:error, :unknown_signature_alg}

      true ->
        :ok
    end
  end

  defp check_denied_actions(envelope) do
    denied = Map.get(envelope, "denied_actions")

    if is_list(denied) and Enum.all?(@required_denied, &(&1 in denied)) do
      :ok
    else
      {:error, :denied_actions_weakened}
    end
  end

  @t4_legacy "T4_coder_admissions_per_day_never_auto_widens"
  @t4_start "T4_coder_admissions_per_day_start"
  @t4_step "T4_coder_auto_raise_step"
  @t4_max "T4_coder_admissions_per_day_hard_max"

  defp check_t4_coder_rule(envelope) do
    case Map.get(envelope, "threshold_values") do
      nil ->
        :ok

      %{} = values ->
        legacy = Map.get(values, @t4_legacy)
        triple = [Map.get(values, @t4_start), Map.get(values, @t4_step), Map.get(values, @t4_max)]
        legacy_present? = Map.has_key?(values, @t4_legacy)
        triple_present? = Enum.any?([@t4_start, @t4_step, @t4_max], &Map.has_key?(values, &1))

        cond do
          legacy_present? and triple_present? ->
            {:error, :t4_dual_rule}

          legacy_present? ->
            if is_integer(legacy) and legacy > 0, do: :ok, else: {:error, :t4_malformed}

          match?(
            [start, step, max]
            when is_integer(start) and is_integer(step) and is_integer(max),
            triple
          ) ->
            [start, step, max] = triple

            if start >= 1 and step >= 1 and step <= max and max >= start and max <= 50 do
              :ok
            else
              {:error, :t4_malformed}
            end

          true ->
            {:error, :t4_malformed}
        end

      _other ->
        {:error, :t4_malformed}
    end
  end

  # The one permitted merge exception (Jay-signed
  # 2026-12-18): a single-use, content-hash-bound merge of
  # exactly tests/test_guard_convergence.py to
  # recastroom-studio main. The permitted values are
  # pinned here, not read from the envelope: an envelope
  # claiming any other exception shape is malformed, even
  # if Jay's signature covered it — widening the exception
  # requires a code change and a new amendment together.
  @merge_exception_keys ~w(authorization_source claim_protocol conditions
                           covered_operations execution_boundary_checks file_bytes
                           file_content_sha256 file_lines max_merges operation
                           parent_binding paths_exactly purpose repo repo_path_glob
                           single_use target_branch)
  @merge_exception_content_hash "sha256:70b9f1c7a156eb35587a97b3f279796c56d621a586adae737b20eb7f8d35ec5a"

  defp check_merge_exception(envelope) do
    case Map.get(envelope, "merge_exception") do
      nil -> :ok
      %{} = exception -> validate_merge_exception(envelope, exception)
      _other -> {:error, :merge_exception_malformed}
    end
  end

  defp validate_merge_exception(envelope, exception) do
    covered = Map.get(exception, "covered_operations")
    conditions = Map.get(exception, "conditions")
    boundary_checks = Map.get(exception, "execution_boundary_checks")

    cond do
      Enum.sort(Map.keys(exception)) != Enum.sort(@merge_exception_keys) ->
        {:error, :merge_exception_malformed}

      exception["operation"] != "merge" ->
        {:error, :merge_exception_malformed}

      exception["max_merges"] != 1 ->
        {:error, :merge_exception_malformed}

      exception["single_use"] != true ->
        {:error, :merge_exception_malformed}

      exception["repo"] != "jmanhype/recastroom-studio" ->
        {:error, :merge_exception_malformed}

      exception["target_branch"] != "main" ->
        {:error, :merge_exception_malformed}

      exception["paths_exactly"] != ["tests/test_guard_convergence.py"] ->
        {:error, :merge_exception_malformed}

      exception["file_content_sha256"] != @merge_exception_content_hash ->
        {:error, :merge_exception_malformed}

      exception["file_bytes"] != 3961 ->
        {:error, :merge_exception_malformed}

      exception["file_lines"] != 119 ->
        {:error, :merge_exception_malformed}

      exception["repo_path_glob"] != "recastroom-studio/**" ->
        {:error, :merge_exception_malformed}

      not merge_exception_glob_granted?(envelope, exception["repo_path_glob"]) ->
        {:error, :merge_exception_malformed}

      not covered_operations_exact?(covered) ->
        {:error, :merge_exception_malformed}

      not text_list?(conditions) ->
        {:error, :merge_exception_malformed}

      not text_list?(boundary_checks) ->
        {:error, :merge_exception_malformed}

      not non_empty_binary?(exception["claim_protocol"]) ->
        {:error, :merge_exception_malformed}

      not non_empty_binary?(exception["parent_binding"]) ->
        {:error, :merge_exception_malformed}

      not non_empty_binary?(exception["authorization_source"]) ->
        {:error, :merge_exception_malformed}

      not non_empty_binary?(exception["purpose"]) ->
        {:error, :merge_exception_malformed}

      true ->
        :ok
    end
  end

  # The exception's repo_path_glob must be one of the
  # envelope's own granted repos[] globs (cross-check, so
  # the exception can never name a repo the envelope does
  # not already govern).
  defp merge_exception_glob_granted?(envelope, glob) when is_binary(glob) do
    case envelope["repos"] do
      repos when is_list(repos) ->
        Enum.any?(repos, fn
          %{"path_glob" => ^glob} -> true
          _other -> false
        end)

      _other ->
        false
    end
  end

  defp merge_exception_glob_granted?(_envelope, _glob), do: false

  # Exactly the four enumerated covered operations:
  # one entry per operation, each *starting* with its
  # operation name (so one stuffed string cannot carry
  # two operations), and the update_ref entry must
  # carry the lease-bound push marker. Order is not
  # significant; the set is.
  defp covered_operations_exact?(covered) when is_list(covered) and length(covered) == 4 do
    prefixes = ["create_tree", "create_commit", "update_ref", "read-back"]

    Enum.all?(prefixes, fn prefix ->
      Enum.count(covered, &(is_binary(&1) and String.starts_with?(&1, prefix))) == 1
    end) and
      Enum.any?(covered, fn entry ->
        is_binary(entry) and String.starts_with?(entry, "update_ref") and
          String.contains?(entry, "--force-with-lease=refs/heads/main:")
      end)
  end

  defp covered_operations_exact?(_other), do: false

  defp text_list?(list) when is_list(list) and list != [] do
    Enum.all?(list, &non_empty_binary?/1)
  end

  defp text_list?(_other), do: false

  defp non_empty_binary?(value), do: is_binary(value) and value != ""

  defp check_expiry(envelope, now) do
    with {:ok, expiry} <- Date.from_iso8601(to_string(envelope["expiry_review_date"])),
         today = now |> DateTime.from_unix!() |> DateTime.to_date() do
      if Date.compare(today, expiry) == :gt,
        do: {:error, :envelope_expired},
        else: :ok
    else
      _ -> {:error, :invalid_expiry}
    end
  end

  defp check_hash(envelope) do
    claimed = Map.get(envelope, "full_coverage_hash")

    case full_coverage_hash(envelope) do
      {:ok, ^claimed} -> {:ok, claimed}
      {:ok, _other} -> {:error, :full_coverage_hash_mismatch}
      err -> err
    end
  end

  defp check_signature(%{"signature_alg" => "hmac-sha256"} = envelope, keys, hash, now) do
    keyring = Map.get(keys, :hmac_keyring, [])
    proof = %{key_id: envelope["key_id"], mac: envelope["signature"]}

    # AnchorHmac.verify/4 is anchor-shaped; reuse its keyring
    # lifecycle by verifying the MAC over the hash payload here
    # with the same rules (revoked/window/constant-time).
    with :ok <- AnchorHmac.validate_keyring(keyring),
         {:ok, entry} <- fetch_key(keyring, envelope["key_id"]),
         :ok <- check_key_usable(entry, now) do
      expected =
        :crypto.mac(:hmac, :sha256, entry.key, hash) |> Base.encode16(case: :lower)

      mac = proof.mac

      if is_binary(mac) and byte_size(mac) == byte_size(expected) and
           :crypto.hash_equals(expected, mac) do
        :ok
      else
        {:error, :signature_mismatch}
      end
    end
  end

  defp check_signature(%{"signature_alg" => "ed25519"} = envelope, keys, hash, _now) do
    pubkeys = Map.get(keys, :ed25519_public_keys, %{})

    with {:ok, pub} <- fetch_pubkey(pubkeys, envelope["key_id"]),
         {:ok, sig} <- decode_signature(envelope["signature"]) do
      if :crypto.verify(:eddsa, :none, hash, sig, [pub, :ed25519]) do
        :ok
      else
        {:error, :signature_mismatch}
      end
    end
  end

  defp fetch_key(keyring, key_id) do
    case Enum.find(keyring, &(&1.key_id == key_id)) do
      nil -> {:error, :unknown_key_id}
      entry -> {:ok, entry}
    end
  end

  defp check_key_usable(%{status: :revoked}, _now), do: {:error, :key_revoked}

  defp check_key_usable(entry, now) do
    nb = Map.get(entry, :not_before)
    na = Map.get(entry, :not_after)

    cond do
      is_integer(nb) and now < nb -> {:error, :key_not_yet_valid}
      is_integer(na) and now > na -> {:error, :key_expired}
      true -> :ok
    end
  end

  defp fetch_pubkey(pubkeys, key_id) do
    case Map.get(pubkeys, key_id) do
      pub when is_binary(pub) and byte_size(pub) == 32 -> {:ok, pub}
      nil -> {:error, :unknown_key_id}
      _other -> {:error, :invalid_public_key}
    end
  end

  defp decode_signature(sig) when is_binary(sig) do
    case Base.decode64(sig) do
      {:ok, decoded} when byte_size(decoded) == 64 -> {:ok, decoded}
      _ -> {:error, :malformed_signature}
    end
  end

  defp decode_signature(_other), do: {:error, :malformed_signature}
end
