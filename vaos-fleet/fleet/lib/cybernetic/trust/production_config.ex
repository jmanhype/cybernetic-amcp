defmodule Cybernetic.Trust.ProductionConfig do
  @moduledoc """
  Production construction for the default-off admission and
  trust clients, from deployment environment only.

  `config/runtime.exs` cannot rely on application modules
  being loaded in a release, so it stores the raw named
  values -- and only when an enable flag is neither unset
  nor `"false"`. This module runs at application boot,
  before any child is built: disabled is a no-op (no secret
  read by runtime config, no client, no ledger or network
  contact); enabled either installs one validated kernel
  client, one ledger client, and the same ledger path for
  supervision, or refuses the boot with a typed,
  secret-free error naming only the environment variable
  and a reason atom. Crashing an explicitly enabled but
  malformed deployment is deliberate: silently degrading
  to observe, or running enabled-but-untrusted, would hide
  exactly the misconfiguration the operator must fix.
  Disabled observe is untouched.

  Both `VAOS_FLEET_ADMISSION_ENABLED` and
  `VAOS_FLEET_TRUST_LOOP_ENABLED` must be `"true"`; one
  alone is partial configuration and is refused. No
  Category accept mode is read or changed here, so the
  observe clamps stand, and nothing registers an agent or
  initializes a budget at construction. The kernel secret
  lives only inside `Cybernetic.Trust.Kernel.HTTP`, whose
  `Inspect` excludes it; the raw runtime map is deleted
  after a successful install. There is no dev fallback,
  empty secret, guessed URL or path, insecure-TLS switch,
  or proxy setting: Req/Finch defaults (verified TLS, no
  environment proxy) plus explicit connect/receive
  timeouts are the whole transport policy.
  """

  alias Cybernetic.Trust.Kernel.HTTP, as: KernelHTTP
  alias Cybernetic.Trust.Ledger.Library

  @admission_flag "VAOS_FLEET_ADMISSION_ENABLED"
  @trust_flag "VAOS_FLEET_TRUST_LOOP_ENABLED"
  @ledger_name Vaos.Ledger.Epistemic.Ledger
  @loopback ["127.0.0.1", "::1", "localhost"]

  defstruct [:admission, :trust_loop]

  @type t :: %__MODULE__{admission: keyword(), trust_loop: keyword()}
  @type error :: {:invalid_production_admission_config, String.t(), atom()}

  @doc """
  Build validated `:admission` and `:trust_loop` keyword
  config from an explicit environment map (string keys).
  `:disabled` when both enable flags are unset or
  `"false"`, whatever else the map holds. Constructs
  client structs only; contacts neither kernel nor ledger.
  """
  @spec from_env(%{optional(String.t()) => String.t() | nil}) ::
          :disabled | {:ok, t()} | {:error, error()}
  def from_env(env) when is_map(env) do
    with {:ok, admission?} <- flag(env, @admission_flag),
         {:ok, trust?} <- flag(env, @trust_flag) do
      cond do
        not admission? and not trust? -> :disabled
        admission? and trust? -> build(env)
        true -> error(@admission_flag, :admission_and_trust_must_both_be_enabled)
      end
    end
  end

  @doc """
  Install the runtime-stored production config, if any,
  into the `:admission` and `:trust_loop` application env.
  Called before supervision children are built, so the
  ledger client and `Cybernetic.Trust.Ledger.Supervision`
  read the one validated path and name.
  """
  @spec install() :: :disabled | :ok | {:error, error()}
  def install do
    case Application.get_env(:cybernetic, :admission_production_env) do
      nil ->
        :disabled

      %{} = env ->
        case from_env(env) do
          :disabled -> :disabled
          {:ok, built} -> apply_built(built)
          {:error, _reason} = failure -> failure
        end
    end
  end

  @doc """
  `install/0`, raising a secret-free `ArgumentError` on an
  enabled-but-malformed deployment so the application
  refuses to boot rather than admit work untrusted.
  """
  @spec install!() :: :disabled | :ok
  def install! do
    case install() do
      {:error, {:invalid_production_admission_config, name, reason}} ->
        raise ArgumentError,
              "production admission config invalid: #{name} (#{reason}); " <>
                "refusing to boot enabled-but-untrusted"

      result ->
        result
    end
  end

  defp apply_built(built) do
    Application.put_env(:cybernetic, :trust_loop, built.trust_loop)
    Application.put_env(:cybernetic, :admission, built.admission)
    # The secret now lives only in the redacted client struct.
    Application.delete_env(:cybernetic, :admission_production_env)
    :ok
  end

  defp build(env) do
    with {:ok, base_url, inet6?} <- kernel_url(env),
         {:ok, secret} <- secret(env),
         {:ok, ledger_path} <- ledger_path(env),
         {:ok, owner} <-
           identity(env, "VAOS_FLEET_OWNER", ~r/^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$/),
         {:ok, agent_id} <-
           identity(env, "VAOS_FLEET_AGENT_ID", ~r/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/),
         {:ok, receive} <- timeout(env, "VAOS_KERNEL_RECEIVE_TIMEOUT_MS", 5_000),
         {:ok, connect} <- timeout(env, "VAOS_KERNEL_CONNECT_TIMEOUT_MS", 5_000),
         {:ok, initialize_nodes} <- initialize_nodes(env),
         {:ok, auto_ceiling} <- auto_ceiling(env),
         {:ok, auto_coder} <- auto_coder(env),
         {:ok, kernel} <- kernel_client(base_url, secret, receive, connect, inet6?),
         {:ok, ledger} <- ledger_client() do
      {:ok,
       %__MODULE__{
         admission:
           [
             enabled: true,
             owner: owner,
             agent_id: agent_id,
             kernel: {KernelHTTP, kernel},
             ledger: {Library, ledger},
             initialize_nodes: initialize_nodes
           ] ++ auto_ceiling ++ auto_coder,
         trust_loop: [enabled: true, ledger_path: ledger_path, ledger_name: @ledger_name]
       }}
    end
  end

  defp kernel_client(base_url, secret, receive, connect, inet6?) do
    options = [connect_options: [timeout: connect]]
    options = if inet6?, do: Keyword.put(options, :inet6, true), else: options

    case KernelHTTP.new(%{
           base_url: base_url,
           api_secret: secret,
           receive_timeout: receive,
           req_options: options
         }) do
      {:ok, client} -> {:ok, client}
      {:error, _reason} -> error("VAOS_KERNEL_BASE_URL", :kernel_client_refused)
    end
  end

  defp ledger_client do
    case Library.new(%{server: @ledger_name}) do
      {:ok, client} -> {:ok, client}
      {:error, _reason} -> error("VAOS_FLEET_LEDGER_STORE_PATH", :vaos_ledger_not_bundled)
    end
  end

  defp flag(env, name) do
    case Map.get(env, name) do
      nil -> {:ok, false}
      "false" -> {:ok, false}
      "true" -> {:ok, true}
      _other -> error(name, :must_be_true_or_false)
    end
  end

  defp required(env, name) do
    case Map.get(env, name) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _missing -> error(name, :required)
    end
  end

  # HTTPS for any remote kernel; plaintext only for an
  # exact loopback host. No userinfo, query, fragment, or
  # path prefix: the kernel's routes live at the root, and
  # a stranger shape is a misconfiguration, not a guess.
  defp kernel_url(env) do
    name = "VAOS_KERNEL_BASE_URL"

    with {:ok, raw} <- required(env, name),
         :ok <- no_whitespace(raw, name),
         %URI{} = uri <- URI.parse(raw),
         :ok <- url_shape(uri, name),
         :ok <- url_authority(uri, name),
         :ok <- url_scheme(uri, name) do
      {:ok, uri.scheme <> "://" <> String.downcase(uri.authority),
       String.contains?(uri.host, ":")}
    end
  end

  defp url_shape(uri, name) do
    cond do
      uri.scheme not in ["http", "https"] -> error(name, :scheme_must_be_http_or_https)
      not is_binary(uri.host) or uri.host == "" -> error(name, :host_required)
      Cybernetic.Placeholders.reserved_host?(uri.host) -> error(name, :shipped_placeholder)
      not is_integer(uri.port) or uri.port not in 1..65_535 -> error(name, :invalid_port)
      true -> url_extras(uri, name)
    end
  end

  defp url_extras(uri, name) do
    cond do
      uri.userinfo != nil -> error(name, :userinfo_not_allowed)
      uri.query != nil -> error(name, :query_not_allowed)
      uri.fragment != nil -> error(name, :fragment_not_allowed)
      uri.path not in [nil, "", "/"] -> error(name, :path_prefix_not_allowed)
      true -> :ok
    end
  end

  defp url_authority(uri, name) do
    authority = ~r/^(\[[0-9A-Fa-f:]+\]|[A-Za-z0-9.-]+)(:\d{1,5})?$/

    cond do
      not Regex.match?(authority, uri.authority || "") ->
        error(name, :invalid_authority)

      String.contains?(uri.host, ":") ->
        case :inet.parse_address(String.to_charlist(uri.host)) do
          {:ok, _address} -> :ok
          {:error, _reason} -> error(name, :invalid_host)
        end

      not Regex.match?(
        ~r/^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$/,
        uri.host
      ) ->
        error(name, :invalid_host)

      true ->
        :ok
    end
  end

  defp url_scheme(%URI{scheme: "https"}, _name), do: :ok

  defp url_scheme(%URI{scheme: "http", host: host}, name) do
    if String.downcase(host) in @loopback do
      :ok
    else
      error(name, :plaintext_http_loopback_only)
    end
  end

  defp secret(env) do
    name = "VAOS_API_SECRET"

    with {:ok, value} <- required(env, name),
         :ok <- no_whitespace(value, name) do
      if byte_size(value) >= 32, do: {:ok, value}, else: error(name, :at_least_32_bytes)
    end
  end

  # The bundled ledger's store is one JSON file. The path
  # must be absolute and already normalized, its parent
  # must exist (construction creates nothing), and it must
  # not name a directory. This is the store path, distinct
  # from the build-time `VAOS_LEDGER_PATH` dependency path.
  defp ledger_path(env) do
    name = "VAOS_FLEET_LEDGER_STORE_PATH"

    with {:ok, path} <- required(env, name),
         :ok <- no_whitespace(path, name) do
      cond do
        Path.type(path) != :absolute -> error(name, :must_be_absolute)
        Path.expand(path) != path -> error(name, :must_be_normalized)
        Path.extname(path) != ".json" -> error(name, :must_be_a_json_file)
        not File.dir?(Path.dirname(path)) -> error(name, :parent_directory_missing)
        File.dir?(path) -> error(name, :must_be_a_json_file)
        true -> {:ok, path}
      end
    end
  end

  defp identity(env, name, pattern) do
    with {:ok, value} <- required(env, name) do
      cond do
        name == "VAOS_FLEET_OWNER" and Cybernetic.Placeholders.login?(value) ->
          error(name, :shipped_placeholder)

        Regex.match?(pattern, value) ->
          {:ok, value}

        true ->
          error(name, :invalid_identity)
      end
    end
  end

  defp timeout(env, name, default) do
    case Map.get(env, name) do
      nil ->
        {:ok, default}

      raw when is_binary(raw) ->
        case Integer.parse(raw) do
          {value, ""} when value in 100..15_000 -> {:ok, value}
          _other -> error(name, :must_be_100_to_15000_ms)
        end

      _other ->
        error(name, :must_be_100_to_15000_ms)
    end
  end

  # Named first budget initialization only: comma-separated
  # node ids (for example `sdlc/example-repo`), consumed
  # by the Fleet's existing boot-intake/live-pass call to
  # `Admission.initialize/2`. Remove the variable after that
  # boot; a known ledger is a no-op, never a refill.
  defp initialize_nodes(env) do
    name = "VAOS_FLEET_INITIALIZE_NODES"

    case Map.get(env, name) do
      nil ->
        {:ok, []}

      raw when is_binary(raw) and raw != "" ->
        nodes = raw |> String.split(",") |> Enum.map(&String.trim/1)

        cond do
          Enum.any?(nodes, &(not Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9._\/-]*$/, &1))) ->
            error(name, :invalid_node_id)

          Enum.uniq(nodes) != nodes ->
            error(name, :duplicate_node_id)

          true ->
            {:ok, nodes}
        end

      _other ->
        error(name, :invalid_node_id)
    end
  end

  # Standing auto-raise envelope (default off): all of
  # VAOS_FLEET_AUTO_CEILING_MAX_TOKENS (hard daily cap,
  # 1..100,000,000) and VAOS_FLEET_AUTO_CEILING_REF (whose
  # standing word authorized it) or neither; step optional
  # (default 2,000,000, must not exceed the max). Partial or
  # malformed envelope refuses boot -- never a guessed cap.
  defp auto_ceiling(env) do
    max_name = "VAOS_FLEET_AUTO_CEILING_MAX_TOKENS"
    step_name = "VAOS_FLEET_AUTO_CEILING_STEP_TOKENS"
    ref_name = "VAOS_FLEET_AUTO_CEILING_REF"
    max = Map.get(env, max_name)
    step = Map.get(env, step_name)
    ref = Map.get(env, ref_name)

    cond do
      is_nil(max) and is_nil(step) and is_nil(ref) ->
        {:ok, []}

      is_nil(max) ->
        error(max_name, :required_with_auto_ceiling)

      not (is_binary(ref) and Regex.match?(~r/^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/, ref)) ->
        error(ref_name, :invalid_instruction_ref)

      true ->
        with {:ok, max} <- bounded_tokens(max, max_name, 100_000_000),
             {:ok, step} <- auto_ceiling_step(step, step_name, max) do
          {:ok,
           [
             auto_ceiling_max_tokens: max,
             auto_ceiling_step_tokens: step,
             auto_ceiling_ref: ref
           ]}
        end
    end
  end

  # Standing auto-coder envelope (default off; coder-cap
  # amendment draft 2026-12-17): all of
  # VAOS_FLEET_AUTO_CODER_MAX (hard daily cap, 1..50) and
  # VAOS_FLEET_AUTO_CODER_REF (whose standing word
  # authorized it) or neither; step optional (default 10,
  # must not exceed the max). Partial or malformed refuses
  # boot -- never a guessed cap. Unset is the posture under
  # the signed never-auto-widens envelope; the environment
  # is set only at the newly signed envelope's deploy.
  defp auto_coder(env) do
    max_name = "VAOS_FLEET_AUTO_CODER_MAX"
    step_name = "VAOS_FLEET_AUTO_CODER_STEP"
    ref_name = "VAOS_FLEET_AUTO_CODER_REF"
    file_name = "VAOS_FLEET_AUTO_CODER_ENVELOPE_FILE"
    attestation_name = "VAOS_FLEET_AUTO_CODER_ATTESTATION_FILE"
    max = Map.get(env, max_name)
    step = Map.get(env, step_name)
    ref = Map.get(env, ref_name)
    file = Map.get(env, file_name)
    attestation = Map.get(env, attestation_name)

    cond do
      is_nil(max) and is_nil(step) and is_nil(ref) and is_nil(file) and is_nil(attestation) ->
        {:ok, []}

      is_nil(max) ->
        error(max_name, :required_with_auto_coder)

      ref !=
          "jay-coder-cap-sha256-485ec42541897a219d6cf86ed69a9134d4df4baef1cb2b9f166eff19f8824696" ->
        # Bound to the exact amendment Jay signs; any other
        # ref (legacy-era or generic) refuses boot.
        error(ref_name, :ref_not_bound_to_signed_amendment)

      not (is_binary(file) and Path.type(file) == :absolute) ->
        error(file_name, :must_be_absolute_signed_envelope_path)

      not (is_binary(attestation) and Path.type(attestation) == :absolute) ->
        error(attestation_name, :must_be_absolute_attestation_path)

      true ->
        with {:ok, max} <- bounded_tokens(max, max_name, 50),
             {:ok, step} <- auto_coder_step(step, step_name, max) do
          {:ok,
           [
             auto_coder_max: max,
             auto_coder_step: step,
             auto_coder_ref: ref,
             auto_coder_envelope_file: file,
             auto_coder_attestation_file: attestation
           ]}
        end
    end
  end

  defp auto_coder_step(nil, _name, max), do: {:ok, min(10, max)}
  defp auto_coder_step(raw, name, max), do: bounded_tokens(raw, name, max)

  defp auto_ceiling_step(nil, _name, _max), do: {:ok, 2_000_000}
  defp auto_ceiling_step(raw, name, max), do: bounded_tokens(raw, name, max)

  defp bounded_tokens(raw, name, limit) when is_binary(raw) do
    case Integer.parse(raw) do
      {value, ""} when value > 0 and value <= limit -> {:ok, value}
      _other -> error(name, :must_be_positive_tokens_within_cap)
    end
  end

  defp bounded_tokens(_raw, name, _limit), do: error(name, :must_be_positive_tokens_within_cap)

  defp no_whitespace(value, name) do
    if Regex.match?(~r/[\s\x00-\x1f\x7f\\]/, value) do
      error(name, :invalid_characters)
    else
      :ok
    end
  end

  defp error(name, reason), do: {:error, {:invalid_production_admission_config, name, reason}}
end
