defmodule Cybernetic.Trust.ProductionConfigTest do
  @moduledoc """
  Production client construction: default-off, validated
  deployment env, secret-free refusal. Explicit env maps
  only -- the process environment is never read here.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.Trust.Kernel.HTTP, as: KernelHTTP
  alias Cybernetic.Trust.Ledger.{Library, Supervision}
  alias Cybernetic.Trust.ProductionConfig
  alias Cybernetic.VSM.Node.{Accounting, Beliefs, Config}
  alias Cybernetic.Workloads.SDLC.Admission

  setup do
    dir =
      Path.join(
        System.tmp_dir!(),
        "production_config_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    previous =
      Map.new([:admission, :trust_loop, :admission_production_env], fn key ->
        {key, Application.get_env(:cybernetic, key)}
      end)

    on_exit(fn ->
      File.rm_rf!(dir)

      Enum.each(previous, fn
        {key, nil} -> Application.delete_env(:cybernetic, key)
        {key, value} -> Application.put_env(:cybernetic, key, value)
      end)
    end)

    secret = Base.url_encode64(:crypto.strong_rand_bytes(36), padding: false)
    {:ok, dir: dir, secret: secret}
  end

  defp valid(ctx, overrides \\ %{}) do
    Map.merge(
      %{
        "VAOS_FLEET_ADMISSION_ENABLED" => "true",
        "VAOS_FLEET_TRUST_LOOP_ENABLED" => "true",
        "VAOS_KERNEL_BASE_URL" => "https://kernel.fleet-ops.co",
        "VAOS_API_SECRET" => ctx.secret,
        "VAOS_FLEET_LEDGER_STORE_PATH" => Path.join(ctx.dir, "ledger.json"),
        "VAOS_FLEET_OWNER" => "acme-ops",
        "VAOS_FLEET_AGENT_ID" => "vaos-fleet"
      },
      overrides
    )
  end

  test "disabled needs no env and ignores everything else", ctx do
    assert ProductionConfig.from_env(%{}) == :disabled

    assert ProductionConfig.from_env(%{
             "VAOS_FLEET_ADMISSION_ENABLED" => "false",
             "VAOS_API_SECRET" => "garbage",
             "VAOS_KERNEL_BASE_URL" => "not a url"
           }) == :disabled

    Application.delete_env(:cybernetic, :admission_production_env)
    before = Application.get_env(:cybernetic, :admission)
    assert ProductionConfig.install!() == :disabled
    assert Application.get_env(:cybernetic, :admission) == before
    assert ctx.secret
  end

  test "valid env builds exact DI tuples, one ledger path, redacted", ctx do
    env =
      valid(ctx, %{
        "VAOS_KERNEL_RECEIVE_TIMEOUT_MS" => "4000",
        "VAOS_KERNEL_CONNECT_TIMEOUT_MS" => "1500",
        "VAOS_FLEET_INITIALIZE_NODES" => "sdlc/one, sdlc/two",
        "VAOS_FLEET_AUTO_CEILING_MAX_TOKENS" => "16000000",
        "VAOS_FLEET_AUTO_CEILING_REF" => "jay-standing-auto-ceiling-2026-12-14"
      })

    assert {:ok, built} = ProductionConfig.from_env(env)
    assert built.admission[:enabled] == true
    assert built.admission[:owner] == "acme-ops"
    assert built.admission[:agent_id] == "vaos-fleet"
    assert built.admission[:initialize_nodes] == ["sdlc/one", "sdlc/two"]
    assert built.admission[:auto_ceiling_max_tokens] == 16_000_000
    assert built.admission[:auto_ceiling_step_tokens] == 2_000_000
    assert built.admission[:auto_ceiling_ref] == "jay-standing-auto-ceiling-2026-12-14"
    assert {KernelHTTP, %KernelHTTP{} = kernel} = built.admission[:kernel]
    assert kernel.base_url == "https://kernel.fleet-ops.co"
    assert kernel.receive_timeout == 4000
    assert kernel.req_options == [connect_options: [timeout: 1500]]
    assert {Library, %Library{server: Vaos.Ledger.Epistemic.Ledger}} = built.admission[:ledger]

    path = Path.join(ctx.dir, "ledger.json")

    assert built.trust_loop == [
             enabled: true,
             ledger_path: path,
             ledger_name: Vaos.Ledger.Epistemic.Ledger
           ]

    assert [spec] = Supervision.children(built.trust_loop)
    assert {Supervision, :start_link, [^path, _name]} = spec.start
    refute inspect(built) =~ ctx.secret
    refute inspect(kernel) =~ ctx.secret
    refute File.exists?(path)
  end

  test "auto-coder envelope: all-or-none, max bounded 50, step default 10", ctx do
    env =
      valid(ctx, %{
        "VAOS_FLEET_AUTO_CODER_MAX" => "50",
        "VAOS_FLEET_AUTO_CODER_REF" =>
          "jay-coder-cap-sha256-485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696",
        "VAOS_FLEET_AUTO_CODER_ENVELOPE_FILE" => "/tmp/signed-envelope.json",
        "VAOS_FLEET_AUTO_CODER_ATTESTATION_FILE" => "/tmp/attestation.json"
      })

    assert {:ok, built} = ProductionConfig.from_env(env)
    assert built.admission[:auto_coder_max] == 50
    assert built.admission[:auto_coder_step] == 10

    assert built.admission[:auto_coder_ref] ==
             "jay-coder-cap-sha256-485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696"

    small =
      valid(ctx, %{
        "VAOS_FLEET_AUTO_CODER_MAX" => "5",
        "VAOS_FLEET_AUTO_CODER_REF" =>
          "jay-coder-cap-sha256-485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696",
        "VAOS_FLEET_AUTO_CODER_ENVELOPE_FILE" => "/tmp/signed-envelope.json",
        "VAOS_FLEET_AUTO_CODER_ATTESTATION_FILE" => "/tmp/attestation.json"
      })

    assert {:ok, built} = ProductionConfig.from_env(small)
    assert built.admission[:auto_coder_step] == 5

    for overrides <- [
          %{"VAOS_FLEET_AUTO_CODER_MAX" => "50"},
          %{"VAOS_FLEET_AUTO_CODER_REF" => "jay-coder-cap-2026-12-17"},
          %{"VAOS_FLEET_AUTO_CODER_STEP" => "10"},
          %{
            "VAOS_FLEET_AUTO_CODER_MAX" => "51",
            "VAOS_FLEET_AUTO_CODER_REF" => "jay-coder-cap-2026-12-17"
          },
          %{
            "VAOS_FLEET_AUTO_CODER_MAX" => "50",
            "VAOS_FLEET_AUTO_CODER_STEP" => "60",
            "VAOS_FLEET_AUTO_CODER_REF" => "jay-coder-cap-2026-12-17"
          },
          %{
            "VAOS_FLEET_AUTO_CODER_MAX" => "0",
            "VAOS_FLEET_AUTO_CODER_REF" => "jay-coder-cap-2026-12-17"
          }
        ] do
      assert {:error, {:invalid_production_admission_config, _name, _reason}} =
               ProductionConfig.from_env(valid(ctx, overrides))
    end
  end

  test "partial, missing, and malformed enabled config fails closed, secret-free", ctx do
    for env <- [
          valid(ctx, %{"VAOS_FLEET_TRUST_LOOP_ENABLED" => "false"}),
          valid(ctx, %{"VAOS_FLEET_ADMISSION_ENABLED" => "false"}),
          valid(ctx, %{"VAOS_FLEET_ADMISSION_ENABLED" => "yes"}),
          valid(ctx, %{"VAOS_API_SECRET" => "short"}),
          valid(ctx, %{"VAOS_FLEET_OWNER" => "not an owner"}),
          valid(ctx, %{"VAOS_FLEET_AGENT_ID" => "../x"}),
          valid(ctx, %{"VAOS_KERNEL_RECEIVE_TIMEOUT_MS" => "0"}),
          valid(ctx, %{"VAOS_KERNEL_CONNECT_TIMEOUT_MS" => "soon"}),
          valid(ctx, %{"VAOS_FLEET_INITIALIZE_NODES" => "sdlc/a,sdlc/a"}),
          valid(ctx, %{"VAOS_FLEET_INITIALIZE_NODES" => ""}),
          valid(ctx, %{"VAOS_FLEET_AUTO_CEILING_MAX_TOKENS" => "16000000"}),
          valid(ctx, %{"VAOS_FLEET_AUTO_CEILING_REF" => "jay-standing-2026-12-14"}),
          valid(ctx, %{
            "VAOS_FLEET_AUTO_CEILING_MAX_TOKENS" => "999999999",
            "VAOS_FLEET_AUTO_CEILING_REF" => "jay-standing-2026-12-14"
          }),
          valid(ctx, %{
            "VAOS_FLEET_AUTO_CEILING_MAX_TOKENS" => "16000000",
            "VAOS_FLEET_AUTO_CEILING_STEP_TOKENS" => "20000000",
            "VAOS_FLEET_AUTO_CEILING_REF" => "jay-standing-2026-12-14"
          })
        ] do
      assert {:error, {:invalid_production_admission_config, _name, _reason}} =
               result =
               ProductionConfig.from_env(env)

      refute inspect(result) =~ ctx.secret
    end

    for name <- [
          "VAOS_KERNEL_BASE_URL",
          "VAOS_API_SECRET",
          "VAOS_FLEET_LEDGER_STORE_PATH",
          "VAOS_FLEET_OWNER",
          "VAOS_FLEET_AGENT_ID"
        ] do
      assert {:error, {:invalid_production_admission_config, ^name, :required}} =
               ProductionConfig.from_env(Map.delete(valid(ctx), name))
    end
  end

  test "URL policy: remote HTTPS, plaintext exact loopback only, no stranger shapes", ctx do
    for url <- [
          "https://kernel.fleet-ops.co:8443/",
          "http://127.0.0.1:8080",
          "http://localhost:8080",
          "http://[::1]:8080"
        ] do
      assert {:ok, _built} =
               ProductionConfig.from_env(valid(ctx, %{"VAOS_KERNEL_BASE_URL" => url}))
    end

    for url <- [
          "http://kernel.example.com",
          "http://127.0.0.2:8080",
          "http://localhost.example.com",
          "ftp://kernel.example.com",
          "https://user@kernel.example.com",
          "https://kernel.example.com?x=1",
          "https://kernel.example.com#x",
          "https://kernel.example.com/api",
          "https://kernel.example.com:99999",
          "https://kernel.example.com:abc",
          "kernel.example.com",
          "https://kernel .example.com"
        ] do
      assert {:error, {:invalid_production_admission_config, "VAOS_KERNEL_BASE_URL", _}} =
               ProductionConfig.from_env(valid(ctx, %{"VAOS_KERNEL_BASE_URL" => url})),
             url
    end
  end

  test "ledger store path must be absolute normalized JSON under an existing parent", ctx do
    for path <- [
          "ledger.json",
          Path.join(ctx.dir, "../ledger.json"),
          Path.join(ctx.dir, "ledger.db"),
          Path.join([ctx.dir, "missing", "ledger.json"]),
          ctx.dir
        ] do
      assert {:error, {:invalid_production_admission_config, "VAOS_FLEET_LEDGER_STORE_PATH", _}} =
               ProductionConfig.from_env(valid(ctx, %{"VAOS_FLEET_LEDGER_STORE_PATH" => path})),
             path
    end
  end

  test "install sets both configs and drops the raw map; bad enabled config raises cleanly",
       ctx do
    Application.put_env(:cybernetic, :admission_production_env, valid(ctx))
    assert ProductionConfig.install!() == :ok
    assert Application.get_env(:cybernetic, :admission)[:enabled] == true
    assert Application.get_env(:cybernetic, :trust_loop)[:enabled] == true
    assert Application.get_env(:cybernetic, :admission_production_env) == nil

    Application.put_env(
      :cybernetic,
      :admission_production_env,
      valid(ctx, %{"VAOS_KERNEL_BASE_URL" => "http://kernel.example.com"})
    )

    error = assert_raise ArgumentError, fn -> ProductionConfig.install!() end
    assert error.message =~ "VAOS_KERNEL_BASE_URL"
    refute error.message =~ ctx.secret
  end

  test "shipped placeholders refused when enabled", ctx do
    for overrides <- [
          %{"VAOS_FLEET_OWNER" => "example-owner"},
          %{"VAOS_FLEET_OWNER" => "Owner-Login"},
          %{"VAOS_KERNEL_BASE_URL" => "https://kernel.example.com"},
          %{"VAOS_KERNEL_BASE_URL" => "https://example.org"}
        ] do
      assert {:error, {:invalid_production_admission_config, _name, :shipped_placeholder}} =
               ProductionConfig.from_env(valid(ctx, overrides))
    end
  end

  test "named first initialization: explicit, idempotent, corrupt refused, unnamed unknown",
       ctx do
    start_supervised!({Log, dir: ctx.dir, name: Log})
    start_supervised!({BeliefSet, node_id: "production-config-test"})
    node_id = "sdlc/prod-#{System.unique_integer([:positive])}"

    Application.put_env(
      :cybernetic,
      :admission_production_env,
      valid(ctx, %{"VAOS_FLEET_INITIALIZE_NODES" => node_id})
    )

    assert ProductionConfig.install!() == :ok
    config = bare_config(node_id)
    assert {:ok, settings} = Admission.settings(config)
    assert settings.initialize_nodes == [node_id]
    assert Admission.event_ready?(settings)
    assert Accounting.restore(config) == {:unknown, :not_found}
    assert :ok = Admission.initialize(config, settings)
    assert {:ok, :already_known} = Admission.initialize(config, settings)

    unnamed = bare_config(node_id <> "-other")
    assert Accounting.restore(unnamed) == {:unknown, :not_found}

    corrupt = bare_config(node_id <> "-corrupt")
    :ok = Beliefs.put(corrupt, Accounting.belief_key(), %{"bogus" => true})
    assert {:error, {:unknown_balance, _reason}} = Admission.initialize(corrupt, settings)
  end

  defp bare_config(node_id) do
    %Config{
      node_id: node_id,
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: [:triage, :coder],
      target: %{repo: "example-owner/example-repo"}
    }
  end
end
