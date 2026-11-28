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
  """
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.{DSL, Pipeline}

  def handle_message(operation, payload, meta) do
    # Wrap in telemetry span for dynamic tracing
    :telemetry.span(
      [:cybernetic, :archeology, :span],
      %{system: :s5, operation: operation},
      fn ->
        Logger.debug("System5 received #{operation}: #{inspect(payload)}")

        result = do_handle_message(operation, payload, meta)

        {result, %{payload_size: byte_size(inspect(payload))}}
      end
    )
  end

  defp do_handle_message(operation, payload, meta) do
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
  rescue
    error ->
      Logger.error("Error in System5 message handler: #{inspect(error)}")
      {:error, error}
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
end
