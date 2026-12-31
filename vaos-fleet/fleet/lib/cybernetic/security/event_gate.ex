defmodule Cybernetic.Security.EventGate do
  @moduledoc """
  Signed-event gate with persisted nonce store (B3 UNI-c52l,
  staged 2026-12-16 swarm leg I; design proof in
  `vaos-b3-opening-2026-12-16/slice/`, 8/0 isolated).

  DEFAULT-OFF: `config :cybernetic, :event_gate, enabled: false`.
  `admit/4` — the only entry a future event path may call —
  refuses with `:event_gate_disabled` unless an owner ruling
  enables it AND supplies secret + nonce path. Enabling, the
  GitHub App, and shadow→live cutover (UNI-asy3) are Jay-gated;
  nothing in this module enables itself, starts a process, or
  touches the poll intake path.

  Shape (unchanged from the proven slice): HMAC-SHA256 verify
  (constant-time `:crypto.hash_equals`) over
  `nonce.timestamp.payload`, 900s signed-timestamp window,
  nonce persisted append+fsync BEFORE the dispatch decision,
  replay refused from disk after restart, bad signature does
  not consume the nonce, unwritable store refuses dispatch.
  Fail-closed everywhere; decision record carries payload
  SHA-256, never the secret.

  Audit (B3 UNI-c52l, Leg BE 2026-12-20): every decision this
  module makes — admission and every refusal, including the
  disabled and unconfigured refusals at `admit/4` — is itself
  appended to the fleet audit chain through
  `Cybernetic.Audit.Log.record_sync/3` (type
  `:event_gate_decision`; payload carries the decision, the
  refusal reason, and the payload SHA-256) BEFORE the result
  is returned, so a refusal is a durable, hash-chained audit
  record and not merely a returned data structure. The
  append's outcome never changes the returned decision: the
  caller contract is exactly the pre-audit one, and when the
  audit log is not running (minimal test mode) the decision
  stands unaudited rather than the gate crashing on the
  audit path — in the daemon the log is a root supervised
  child, so decisions there are recorded. A failed append
  logs a warning (the decision itself carries no audit
  fields, so the log line is the only trace), and sender
  input that is not already bounded — a nonce that fails
  validation, a non-integer timestamp — is recorded only as
  its SHA-256, so sender input cannot grow the chain
  unbounded.

  Integration hardening over the slice:
    * nonce charset/length validated (no newline injection
      into the line-based store, max 128 bytes);
    * nonce claim serialized per store path via
      `:global.trans` (same lock pattern as spawn gate /
      commit executor), so concurrent identical events
      cannot both pass the read-check-append window;
    * parent directory fsynced best-effort after append so
      the claim survives a crash, not just a restart.
  """

  alias Cybernetic.Audit.Log

  require Logger

  @window_seconds 900
  @max_nonce_bytes 128

  @doc "True only when config explicitly enables the gate."
  def enabled? do
    :cybernetic
    |> Application.get_env(:event_gate, [])
    |> Keyword.get(:enabled, false)
    |> Kernel.==(true)
  end

  @doc """
  Gated entry point for a future event path. Refuses while
  disabled (the shipped default) regardless of event validity.
  Options: `:secret` and `:nonce_path` (required when enabled;
  supplied by owner runtime config, never shipped), `:now`
  (unix seconds, test injection).
  """
  def admit(event, signature, opts \\ []) do
    if enabled?() do
      secret = Keyword.get(opts, :secret)
      nonce_path = Keyword.get(opts, :nonce_path)
      now = Keyword.get(opts, :now, System.system_time(:second))

      if is_binary(secret) and secret != "" and is_binary(nonce_path) and nonce_path != "" do
        verify(event, signature, secret, nonce_path, now)
      else
        audit_decision(event, {:error, :event_gate_unconfigured}, now)
        {:error, :event_gate_unconfigured}
      end
    else
      now = Keyword.get(opts, :now, System.system_time(:second))
      audit_decision(event, {:error, :event_gate_disabled}, now)
      {:error, :event_gate_disabled}
    end
  end

  @doc """
  Verify one signed event. `event` is a map with string keys:
  "nonce", "timestamp" (unix seconds, inside signed body),
  "payload" (binary). `signature` is lowercase hex HMAC-SHA256
  over nonce <> "." <> timestamp <> "." <> payload.
  Returns {:ok, decision} | {:error, reason}.
  """
  def verify(event, signature, secret, nonce_path, now \\ System.system_time(:second))

  def verify(
        %{"nonce" => nonce, "timestamp" => ts, "payload" => payload} = event,
        signature,
        secret,
        nonce_path,
        now
      )
      when is_binary(nonce) and is_integer(ts) and is_binary(payload) and
             is_binary(signature) and is_binary(secret) and secret != "" and
             is_binary(nonce_path) do
    outcome =
      cond do
        not valid_nonce?(nonce) ->
          {:error, :malformed_event}

        abs(now - ts) > @window_seconds ->
          {:error, :stale_timestamp}

        not valid_signature?(nonce, ts, payload, signature, secret) ->
          {:error, :bad_signature}

        true ->
          case claim_nonce(nonce_path, nonce) do
            :ok ->
              {:ok,
               %{
                 disposition: :dispatch_candidate,
                 nonce: nonce,
                 timestamp: ts,
                 payload_sha256: Base.encode16(:crypto.hash(:sha256, payload), case: :lower),
                 decided_at: now
               }}

            {:error, reason} ->
              {:error, reason}
          end
      end

    audit_decision(event, outcome, now)
    outcome
  end

  def verify(event, _signature, _secret, _nonce_path, now) do
    audit_decision(event, {:error, :malformed_event}, now)
    {:error, :malformed_event}
  end

  def sign(nonce, ts, payload, secret) do
    :crypto.mac(
      :hmac,
      :sha256,
      secret,
      nonce <> "." <> Integer.to_string(ts) <> "." <> payload
    )
    |> Base.encode16(case: :lower)
  end

  defp valid_nonce?(nonce) do
    byte_size(nonce) in 1..@max_nonce_bytes and
      not String.contains?(nonce, ["\n", "\r", "\t", " "])
  end

  defp valid_signature?(nonce, ts, payload, signature, secret) do
    expected = sign(nonce, ts, payload, secret)
    byte_size(expected) == byte_size(signature) and :crypto.hash_equals(expected, signature)
  end

  # Append this decision to the fleet audit chain (see the
  # moduledoc's Audit paragraph). Synchronous, so when the
  # caller sees the decision the record has landed (fsynced,
  # chained, checkpointed by the log). The result is
  # deliberately discarded: the audit path never changes the
  # decision the gate returns. The secret and the signature
  # are never recorded; the payload appears only as its
  # SHA-256.
  defp audit_decision(event, outcome, now) do
    {decision, reason, payload_sha256} =
      case outcome do
        {:ok, decision_record} ->
          {:admitted, nil, decision_record.payload_sha256}

        {:error, refusal} ->
          {:refused, refusal, payload_sha256_of(event)}
      end

    result =
      safe_record_sync(:event_gate_decision, %{
        decision: decision,
        reason: reason_text(reason),
        nonce: recorded_nonce(event),
        event_timestamp: recorded_timestamp(event),
        payload_sha256: payload_sha256,
        decided_at: now
      })

    case result do
      {:ok, _seq} ->
        :ok

      _other ->
        Logger.warning(
          "event_gate decision not audited: #{inspect(result)} " <>
            "(decision #{decision}, reason #{reason_text(reason)})"
        )
    end

    :ok
  end

  # The recorded event timestamp: an integer (the only shape
  # a verifiable event carries) is recorded as-is; anything
  # else is sender input on the malformed path and is
  # recorded only as its SHA-256, like the nonce.
  defp recorded_timestamp(event) do
    case event_field(event, "timestamp") do
      ts when is_integer(ts) -> ts
      ts when is_binary(ts) -> "sha256:" <> Base.encode16(:crypto.hash(:sha256, ts), case: :lower)
      _other -> nil
    end
  end

  # The recorded nonce: a nonce that passes validation is a
  # bounded identifier and is recorded as-is. Anything else
  # (the malformed path takes arbitrary sender input) is
  # recorded only as its SHA-256, so an unauthenticated
  # sender cannot grow the audit chain with oversize nonces.
  defp recorded_nonce(event) do
    case event_field(event, "nonce") do
      nonce when is_binary(nonce) ->
        if valid_nonce?(nonce),
          do: nonce,
          else: "sha256:" <> Base.encode16(:crypto.hash(:sha256, nonce), case: :lower)

      other ->
        other
    end
  end

  # An audit-process crash mid-call must not kill the gate;
  # it is an unavailable audit, and the decision stands (the
  # shadow-widening seam's posture). `record_sync/3` itself
  # already turns a queue timeout into
  # `{:error, :timeout_may_have_landed}`.
  defp safe_record_sync(type, payload) do
    Log.record_sync(type, payload)
  catch
    :exit, _ -> {:error, :not_running}
  end

  defp payload_sha256_of(%{"payload" => payload}) when is_binary(payload),
    do: Base.encode16(:crypto.hash(:sha256, payload), case: :lower)

  defp payload_sha256_of(_event), do: nil

  defp event_field(%{} = event, key) do
    case Map.get(event, key) do
      value when is_binary(value) or is_integer(value) -> value
      _other -> nil
    end
  end

  defp event_field(_event, _key), do: nil

  defp reason_text(nil), do: nil
  defp reason_text(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_text(reason), do: inspect(reason)

  # Persist-before-dispatch, serialized per store path:
  # append + fsync inside the lock, so the read-check-append
  # window cannot admit the same nonce twice concurrently.
  defp claim_nonce(path, nonce) do
    :global.trans({{:vaos_event_gate, path}, self()}, fn ->
      seen =
        case File.read(path) do
          {:ok, contents} -> contents |> String.split("\n", trim: true) |> MapSet.new()
          {:error, :enoent} -> MapSet.new()
          {:error, reason} -> {:error, {:nonce_store_unreadable, reason}}
        end

      cond do
        match?({:error, _}, seen) ->
          seen

        MapSet.member?(seen, nonce) ->
          {:error, :replay_refused}

        true ->
          with {:ok, io} <- File.open(path, [:append]),
               :ok <- IO.write(io, nonce <> "\n"),
               :ok <- :file.sync(io),
               :ok <- File.close(io) do
            sync_dir(path)
            :ok
          else
            {:error, reason} -> {:error, {:nonce_store_unwritable, reason}}
          end
      end
    end)
  end

  # Best-effort: some filesystems refuse directory fsync;
  # the file fsync above is the load-bearing one.
  defp sync_dir(path) do
    case :file.open(String.to_charlist(Path.dirname(path)), [:read]) do
      {:ok, io} ->
        _ = :file.sync(io)
        _ = :file.close(io)
        :ok

      _ ->
        :ok
    end
  end
end
