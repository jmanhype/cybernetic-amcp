defmodule Cybernetic.VSM.System5.MessageHandler do
  @moduledoc """
  Message handler for VSM System 5 (Policy/Identity).
  Handles policy enforcement and identity management messages.

  Phase 3 (§6.4.2): `permission_request` and `compliance_check`
  are shadow seams. Each request is evaluated against every
  `:shadow` `:access` artifact (via `Pipeline.evaluate_version/4`)
  and, for comparison, against the `:active` version (via
  `Pipeline.evaluate/3`); each would-be verdict is recorded as a
  `:policy_shadow_verdict`, and the handler **still returns `:ok`**
  — enforcement at the S5 message surface is not turned on in this
  phase. This gives the DSL chain its first real input stream and
  its shadow evidence, without pretending an authorization surface
  exists that the rest of the system consults.

  The evaluation context is built from the string-keyed message
  through a fixed field mapping (§6.4.1 ¶5): principal/user fields
  → `context.user_id`; `roles` and `action` are mapped through the
  DSL's atom allowlist, and a role or action outside the allowlist
  makes the evaluation `:unevaluable` — recorded as a verdict with
  the reason — rather than minting atoms from wire data.

  Mop-up (M7): algedonic arrivals are recognised at classification —
  a pre-case on the payload's `"type"` before operation dispatch —
  and witnessed through `Cybernetic.VSM.System5.AlgedonicWitness`
  into the same `:algedonic_signal` audit stream S3 writes, so
  ReviewCycle's storm derivation sees S5-addressed signals too.
  Recognition never intervenes and never touches policy state.
  """
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.{DSL, Pipeline}
  alias Cybernetic.VSM.System5.AlgedonicWitness

  def handle_message(operation, payload, meta) do
    # Wrap in telemetry span for dynamic tracing
    :telemetry.span(
      [:cybernetic, :archeology, :span],
      %{
        system: :s5,
        operation: operation,
        caller_info:
          {Atom.to_string(__MODULE__), Atom.to_string(:handle_message), 3, __ENV__.file,
           __ENV__.line}
      }
      |> Map.merge(trace_meta(meta)),
      fn ->
        Logger.debug("System5 received #{operation}: #{inspect(payload)}")

        result = do_handle_message(operation, payload, meta)

        {result, %{payload_size: byte_size(inspect(payload))}}
      end
    )
  end

  defp do_handle_message(operation, payload, meta) do
    case algedonic_arrival(operation, payload, meta) do
      {:ok, signal_type, intensity, source, signal_id} ->
        AlgedonicWitness.witness(signal_type, intensity, source, signal_id)

      :not_algedonic ->
        dispatch_operation(operation, payload, meta)
    end
  rescue
    error ->
      Logger.error("Error in System5 message handler: #{inspect(error)}")
      {:error, error}
  end

  defp dispatch_operation(operation, payload, meta) do
    case operation do
      "policy_update" ->
        handle_policy_update(payload, meta)

      "identity_check" ->
        handle_identity_check(payload, meta)

      "permission_request" ->
        handle_permission_request(payload, meta)

      "compliance_check" ->
        handle_compliance_check(payload, meta)

      "default" ->
        handle_default(payload, meta)

      _ ->
        Logger.warning("Unknown operation for System5: #{operation}")
        {:error, :unknown_operation}
    end
  end

  defp handle_policy_update(payload, _meta) do
    Logger.info("System5: Policy update - #{inspect(payload)}")
    :ok
  end

  defp handle_identity_check(payload, _meta) do
    Logger.debug("System5: Identity check - #{inspect(payload)}")
    :ok
  end

  defp handle_permission_request(payload, _meta) do
    Logger.info("System5: Permission request - #{inspect(payload)}")
    shadow_evaluate("s5_permission_request", payload)
    :ok
  end

  defp handle_compliance_check(payload, _meta) do
    Logger.debug("System5: Compliance check - #{inspect(payload)}")
    shadow_evaluate("s5_compliance_check", payload)
    :ok
  end

  defp handle_default(payload, _meta) do
    Logger.debug("System5: Default handler - #{inspect(payload)}")
    :ok
  end

  # Algedonic recognition at classification (mop-up M7, gate G8): a
  # pre-case on the payload's "type" BEFORE operation dispatch,
  # because both delivery paths funnel through handle_message/3 with
  # the payload intact and the algedonic identity survives only
  # there — on the AMQP consumer path the extracted operation for a
  # type-carrying message is "default"; on the System5.Policy path it
  # is "unknown". A clause in the operation case alone could never
  # fire on the broker path. An "algedonic" operation is also
  # recognised, for the in-process shape that carries it as one.
  #
  # Field extraction mirrors S3's dispatch discipline
  # (ControlSupervisor): the kind is named by the payload type, a
  # payload's signal_id is preserved, intensity is the explicit
  # number or the shared severity-level scale, and provenance is the
  # source_system whitelist. Recognition witnesses ONLY, through
  # AlgedonicWitness — it never calls S3's report_algedonic, never
  # intervenes or escalates, and never mutates policy state.
  defp algedonic_arrival(operation, payload, meta) when is_map(payload) do
    type = payload_field(payload, "type", :type)

    signal_type =
      cond do
        type == "algedonic.pain" -> :pain
        type == "algedonic.pleasure" -> :pleasure
        operation == "algedonic" -> algedonic_kind(payload)
        true -> nil
      end

    if signal_type do
      {:ok, signal_type, algedonic_intensity(payload, meta), algedonic_source(payload),
       payload_field(payload, "signal_id", :signal_id)}
    else
      :not_algedonic
    end
  end

  defp algedonic_arrival(_operation, _payload, _meta), do: :not_algedonic

  # The "algedonic" operation shape carries its kind in the payload's
  # signal_type field; absent one, the arrival is witnessed as :pain
  # — the override kind the operation names (FR5).
  defp algedonic_kind(payload) do
    case payload_field(payload, "signal_type", :signal_type) do
      kind when kind in ["pleasure", :pleasure] -> :pleasure
      _other -> :pain
    end
  end

  defp algedonic_intensity(payload, meta) do
    explicit = payload_field(payload, "intensity", :intensity)

    if is_number(explicit) do
      explicit * 1.0
    else
      data = payload_field(payload, "data", :data)
      data = if is_map(data), do: data, else: %{}

      level =
        payload_field(payload, "severity", :severity) ||
          explicit ||
          payload_field(data, "severity", :severity) ||
          payload_field(data, "intensity", :intensity) ||
          routing_key_level(meta)

      algedonic_level_intensity(level)
    end
  end

  defp routing_key_level(meta) when is_map(meta) do
    case Map.get(meta, :routing_key) || Map.get(meta, "routing_key") do
      key when is_binary(key) -> key |> String.split(".") |> List.last()
      _other -> nil
    end
  end

  defp routing_key_level(_meta), do: nil

  # The algedonic intensity scale shared with S3's ControlSupervisor,
  # S4's MessageHandler and the Goldrush TelemetryAlgedonic plugin.
  defp algedonic_level_intensity(level) do
    case level && to_string(level) do
      "critical" -> 0.95
      "euphoric" -> 0.95
      "severe" -> 0.85
      "high" -> 0.85
      "moderate" -> 0.75
      _other -> 0.5
    end
  end

  defp algedonic_source(payload) do
    case payload_field(payload, "source_system", :source_system) do
      "s1" ->
        :s1

      "s2" ->
        :s2

      "s3" ->
        :s3

      "s4" ->
        :s4

      "s5" ->
        :s5

      _other ->
        # Goldrush TelemetryAlgedonic signals carry metrics and no
        # source; anything else arrived with no provenance in it.
        if Map.has_key?(payload, "metrics") or Map.has_key?(payload, :metrics) do
          :goldrush_telemetry
        else
          :amqp_ingress
        end
    end
  end

  # Payloads arrive JSON-decoded (string keys) from AMQP, but
  # in-process senders may use atom keys; accept both (S3's field/3).
  defp payload_field(map, string_key, atom_key) when is_map(map) do
    Map.get(map, string_key) || Map.get(map, atom_key)
  end

  # The shadow evaluation (§6.4.2): verdicts are recorded for every
  # :shadow :access artifact; the response is :ok regardless. Any
  # failure in the shadow path is swallowed — a shadow seam must
  # never break the surface it shadows.
  defp shadow_evaluate(seam, payload) when is_map(payload) do
    shadow_artifacts = Pipeline.artifacts(kind: :access, status: :shadow)

    if shadow_artifacts != [] do
      case build_eval_context(payload) do
        {:ok, eval_context} ->
          Enum.each(shadow_artifacts, fn artifact ->
            record_verdict(seam, artifact, eval_context, payload)
          end)

        {:error, reason} ->
          Enum.each(shadow_artifacts, fn artifact ->
            Log.record(:policy_shadow_verdict, %{
              artifact_id: artifact.id,
              version: artifact.version,
              seam: seam,
              verdict: "unevaluable",
              reason: reason,
              input_digest: input_digest(payload),
              active_verdict: nil
            })
          end)
      end
    end

    :ok
  rescue
    _ -> :ok
  end

  defp shadow_evaluate(_seam, _payload), do: :ok

  defp record_verdict(seam, artifact, eval_context, payload) do
    verdict = Pipeline.evaluate_version(artifact.id, artifact.version, eval_context)

    active_verdict =
      case Pipeline.get_active_version(artifact.id) do
        {:ok, _active_version} -> Pipeline.evaluate(artifact.id, eval_context)
        {:error, _not_found} -> nil
      end

    Log.record(:policy_shadow_verdict, %{
      artifact_id: artifact.id,
      version: artifact.version,
      seam: seam,
      verdict: verdict_string(verdict),
      input_digest: input_digest(payload),
      active_verdict: verdict_string(active_verdict)
    })
  end

  defp verdict_string(:allow), do: "allow"
  defp verdict_string(:deny), do: "deny"
  defp verdict_string({:error, reason}), do: "error:#{inspect(reason)}"
  defp verdict_string(nil), do: nil
  defp verdict_string(other), do: inspect(other)

  defp input_digest(payload) do
    Pipeline.content_hash(Pipeline.canonical_json(payload))
  end

  # The ¶5 field mapping: a fixed translation from the string-keyed
  # message to Runtime's eval_context. Roles and action pass
  # through the DSL allowlist; anything off-list is :unevaluable.
  defp build_eval_context(payload) do
    user_id = payload["user_id"] || payload["principal"] || payload["user"]
    roles = payload["roles"] || []
    action = payload["action"]

    with {:ok, role_atoms} <- map_allowlisted(roles),
         {:ok, action_atom} <- map_action(action) do
      {:ok,
       %{
         context: %{user_id: user_id, roles: role_atoms},
         resource: payload["resource"],
         action: action_atom,
         environment: %{}
       }}
    end
  end

  defp map_allowlisted(roles) when is_list(roles) do
    result =
      Enum.reduce_while(roles, [], fn role, acc ->
        case DSL.allowlisted_atom(to_string(role)) do
          {:ok, atom} -> {:cont, [atom | acc]}
          :error -> {:halt, {:error, "role_not_allowlisted:#{role}"}}
        end
      end)

    case result do
      {:error, _reason} = error -> error
      atoms -> {:ok, Enum.reverse(atoms)}
    end
  end

  defp map_allowlisted(_other), do: {:error, "roles_not_a_list"}

  defp map_action(nil), do: {:ok, nil}

  defp map_action(action) do
    case DSL.allowlisted_atom(to_string(action)) do
      {:ok, atom} -> {:ok, atom}
      :error -> {:error, "action_not_allowlisted:#{action}"}
    end
  end

  # D2 (telemetry contract): thread a caller-supplied trace id from
  # the message meta into the span's start metadata, so the collector
  # can correlate spans across the S1 -> S2 transport hop. Only a
  # non-empty binary under :trace_id / "trace_id" is threaded.
  defp trace_meta(meta) when is_map(meta) do
    case Map.get(meta, :trace_id) || Map.get(meta, "trace_id") do
      trace_id when is_binary(trace_id) and trace_id != "" -> %{trace_id: trace_id}
      _ -> %{}
    end
  end

  defp trace_meta(_meta), do: %{}
end
