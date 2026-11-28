defmodule Cybernetic.Intelligence.Policy.PipelineTest do
  @moduledoc """
  Phase 3 design-consequence rewrite: registration is born
  `:draft` (replacing the old auto-activation in
  add_policy_to_ets), so the pre-Phase-3 flows in this file —
  register → evaluate, register → set_active_version — no longer
  exist as written. Evaluation semantics are exercised through
  `evaluate_version/4` (the §6.4.1 ¶5 direct read); the gated
  lifecycle itself (shadow → promote → rollback) is barred in
  policy_artifacts_test.exs.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.Policy.Pipeline

  @eval_context %{
    context: %{authenticated: true, roles: [:editor], user_id: "user_123"},
    resource: %{owner_id: "user_123", status: :draft},
    action: :edit,
    environment: %{}
  }

  setup do
    start_supervised!(Pipeline)
    :ok
  end

  test "registers a draft and evaluates it by version" do
    policy_id = "p_" <> Integer.to_string(System.unique_integer([:positive]))

    assert {:ok, 1} = Pipeline.register(policy_id, "require :authenticated\nallow")

    # Born draft: the active-version evaluation path sees nothing.
    assert {:error, :policy_not_found} = Pipeline.evaluate(policy_id, @eval_context)
    assert {:error, :not_found} = Pipeline.get_active_version(policy_id)

    # Evaluation by version is the direct read (¶5).
    assert :allow = Pipeline.evaluate_version(policy_id, 1, @eval_context)

    context = put_in(@eval_context[:context][:authenticated], false)
    assert :deny = Pipeline.evaluate_version(policy_id, 1, context)

    # The envelope carries the artifact discipline.
    assert {:ok, artifact} = Pipeline.get_artifact(policy_id, 1)
    assert artifact.status == :draft
    assert artifact.kind == :access
    assert artifact.content_hash == Pipeline.content_hash(artifact.source)
  end

  test "rollback refuses versions that were never active" do
    policy_id = "p_" <> Integer.to_string(System.unique_integer([:positive]))

    assert {:ok, 1} = Pipeline.register(policy_id, "allow")
    assert {:ok, 2} = Pipeline.register(policy_id, "deny")

    # First activation is set_status/3's gated transition, not the
    # rollback pointer: neither version has ever been active.
    assert {:error, :never_active} = Pipeline.set_active_version(policy_id, 1)
    assert {:error, :never_active} = Pipeline.set_active_version(policy_id, 2)

    assert :allow = Pipeline.evaluate_version(policy_id, 1, @eval_context)
    assert :deny = Pipeline.evaluate_version(policy_id, 2, @eval_context)
  end

  test "lists versions and preserves old versions" do
    policy_id = "p_" <> Integer.to_string(System.unique_integer([:positive]))

    assert {:ok, 1} = Pipeline.register(policy_id, "allow")
    assert {:ok, 2} = Pipeline.register(policy_id, "deny")

    # New registrations always create a new version (not overwrite v2)
    assert {:ok, 3} = Pipeline.register(policy_id, "allow")

    assert Pipeline.list_versions(policy_id) == [1, 2, 3]
    assert policy_id in Pipeline.list_policies()

    # Every version remains evaluable by version.
    assert :allow = Pipeline.evaluate_version(policy_id, 1, @eval_context)
    assert :deny = Pipeline.evaluate_version(policy_id, 2, @eval_context)
    assert :allow = Pipeline.evaluate_version(policy_id, 3, @eval_context)
  end
end
