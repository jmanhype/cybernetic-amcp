defmodule Cybernetic.Policy.WasmSidecar.StubVerifier do
  @moduledoc """
  Module verification + stub evaluation for the WASM policy sidecar (#20).

  ## What is real

  - The policy module is a **valid WASM binary**: magic + version 1 +
    well-formed sections (LEB128 sizes, section ids 0..13, no trailing
    garbage). `build_module/1` emits header + one custom section named
    `"vaos.policy"` carrying the rule-table JSON; `wasm-validate`
    (wabt) accepts the result.
  - Host-side binary verification (`verify_binary/2`): size cap, magic,
    version, section structure, SHA-256 hash pin, optional HMAC-SHA256
    signature (constant-time compare). This is mode-independent and is
    what `WasmSidecar.decide/2` runs before spawning any sidecar, so a
    real Wasmtime module is never rejected for not being stub JSON
    (Neon blocker 6 fix).
  - Stub rule parsing/evaluation (`verify_module/2`, `evaluate/2`):
    parses the `vaos.policy` custom section and evaluates the small
    documented rule set. This is the STUB evaluator — pure Elixir, no
    bytecode execution, no fuel/memory isolation. A real Wasmtime
    sidecar must provide execution + isolation; see
    `WasmSidecar` moduledoc for the exact host blocker.

  ## Rule set (exactly one key per rule, extra keys rejected)

  - `%{"require" => "authenticated"}`
  - `%{"require_role_in" => ["admin", ...]}`
  - `%{"deny_tenant_in" => ["blocked-tenant"]}`
  - `%{"allow_check_in" => ["mix test", ...]}`

  First decisive rule wins; no rule deciding means deny. Unknown rules
  are rejected at verification and deny at evaluation (fail closed).
  """

  @wasm_magic <<0x00, 0x61, 0x73, 0x6D>>
  @wasm_version <<0x01, 0x00, 0x00, 0x00>>
  @max_module_bytes 1_048_576
  @policy_section_name "vaos.policy"

  @doc "Always `true`: the evaluator is a stub, never real Wasmtime execution."
  @spec stub?() :: true
  def stub?, do: true

  def wasm_magic, do: @wasm_magic
  def wasm_version, do: @wasm_version
  def max_module_bytes, do: @max_module_bytes
  def policy_section_name, do: @policy_section_name

  @doc """
  Build a valid WASM module carrying `rule_table_json` in a
  `vaos.policy` custom section.
  """
  @spec build_module(String.t()) :: binary()
  def build_module(rule_table_json) when is_binary(rule_table_json) do
    name = @policy_section_name
    payload = <<byte_size(name)::unsigned-8>> <> name <> rule_table_json
    section = <<0>> <> leb128(byte_size(payload)) <> payload
    @wasm_magic <> @wasm_version <> section
  end

  defp leb128(n) when n < 128, do: <<n>>
  defp leb128(n), do: <<Bitwise.bor(Bitwise.band(n, 0x7F), 0x80)>> <> leb128(Bitwise.bsr(n, 7))

  @doc "SHA-256 hex (lowercase) of module bytes."
  def module_hash(bytes) when is_binary(bytes) do
    :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  end

  @doc "HMAC-SHA256 hex (lowercase) of module bytes under `key`."
  def sign(bytes, key) when is_binary(bytes) and is_binary(key) and key != "" do
    :crypto.mac(:hmac, :sha256, key, bytes) |> Base.encode16(case: :lower)
  end

  @doc """
  Host-side binary verification, mode-independent: binary, size cap,
  magic/version, section structure, hash pin, signature. Does NOT
  parse stub rules. Returns `{:ok, %{hash: hash}}` or `{:error, atom}`.
  """
  @spec verify_binary(term(), keyword()) :: {:ok, %{hash: String.t()}} | {:error, atom()}
  def verify_binary(bytes, opts \\ []) when is_list(opts) do
    with {:ok, bytes} <- check_binary(bytes),
         :ok <- check_size(bytes),
         {:ok, hash} <- check_hash(bytes, opts),
         :ok <- check_signature(bytes, opts),
         {:ok, sections} <- parse_sections(bytes),
         :ok <- check_policy_section_count(sections) do
      {:ok, %{hash: hash}}
    end
  end

  @doc """
  Full stub verification: `verify_binary/2` + parse the `vaos.policy`
  custom section into validated rules.
  """
  @spec verify_module(term(), keyword()) ::
          {:ok, %{hash: String.t(), rules: [map()]}} | {:error, atom()}
  def verify_module(bytes, opts \\ []) when is_list(opts) do
    with {:ok, %{hash: hash}} <- verify_binary(bytes, opts),
         {:ok, sections} <- parse_sections(bytes),
         {:ok, payload} <- policy_payload(sections),
         {:ok, rules} <- parse_rules(payload) do
      {:ok, %{hash: hash, rules: rules}}
    end
  end

  @doc "Evaluate verified stub rules. Total; unknown rule denies."
  @spec evaluate([map()], map()) :: {:allow | :deny, [String.t()]}
  def evaluate(rules, request) when is_list(rules) and is_map(request) do
    outcome =
      Enum.reduce_while(rules, [], fn rule, reasons ->
        case apply_rule(rule, request) do
          {:decide, verdict, reason} -> {:halt, {verdict, reasons ++ [reason]}}
          {:pass, reason} -> {:cont, reasons ++ [reason]}
        end
      end)

    case outcome do
      {verdict, reasons} when is_atom(verdict) -> {verdict, reasons}
      reasons -> {:deny, reasons ++ ["default deny: no rule allowed the request"]}
    end
  end

  # --- binary / section parsing ---

  defp check_binary(bytes) when is_binary(bytes), do: {:ok, bytes}
  defp check_binary(_), do: {:error, :not_binary}

  defp check_size(bytes) do
    if byte_size(bytes) <= @max_module_bytes, do: :ok, else: {:error, :module_too_large}
  end

  # Returns {:ok, [{section_id, payload}]} | {:error, reason}
  defp parse_sections(<<@wasm_magic, @wasm_version, rest::binary>>) do
    parse_section_list(rest, [])
  end

  defp parse_sections(<<@wasm_magic, _v::binary-size(4), _::binary>>),
    do: {:error, :unsupported_version}

  defp parse_sections(_), do: {:error, :bad_magic}

  defp parse_section_list(<<>>, acc), do: {:ok, Enum.reverse(acc)}

  defp parse_section_list(<<id, rest::binary>>, acc) when id <= 13 do
    with {:ok, size, rest} <- read_leb128(rest),
         true <- byte_size(rest) >= size,
         <<payload::binary-size(size), tail::binary>> <- rest do
      parse_section_list(tail, [{id, payload} | acc])
    else
      _ -> {:error, :bad_section}
    end
  end

  defp parse_section_list(_, _), do: {:error, :bad_section}

  # Unsigned LEB128, max 5 bytes (u32), no overflow past 32 bits.
  defp read_leb128(bin), do: read_leb128(bin, 0, 0)
  defp read_leb128(<<>>, _acc, _shift), do: :error

  defp read_leb128(<<byte, rest::binary>>, acc, shift) when shift < 35 do
    value = Bitwise.bor(acc, Bitwise.bsl(Bitwise.band(byte, 0x7F), shift))

    cond do
      value > 0xFFFF_FFFF -> :error
      Bitwise.band(byte, 0x80) == 0 -> {:ok, value, rest}
      true -> read_leb128(rest, value, shift + 7)
    end
  end

  defp read_leb128(_, _, _), do: :error

  defp policy_sections(sections) do
    Enum.filter(sections, fn
      {0, payload} -> custom_section_name(payload) == @policy_section_name
      _ -> false
    end)
  end

  defp custom_section_name(payload) do
    with {:ok, len, rest} <- read_leb128(payload),
         true <- byte_size(rest) >= len,
         <<name::binary-size(len), _::binary>> <- rest,
         true <- String.valid?(name) do
      name
    else
      _ -> nil
    end
  end

  defp check_policy_section_count(sections) do
    case policy_sections(sections) do
      [_one] -> :ok
      [] -> {:error, :missing_policy_section}
      _ -> {:error, :duplicate_policy_section}
    end
  end

  defp policy_payload(sections) do
    case policy_sections(sections) do
      [{0, payload}] ->
        {:ok, len, rest} = read_leb128(payload)
        <<_name::binary-size(len), json::binary>> = rest
        {:ok, json}

      [] ->
        {:error, :missing_policy_section}

      _ ->
        {:error, :duplicate_policy_section}
    end
  end

  # --- hash / signature ---

  defp check_hash(bytes, opts) do
    case Keyword.get(opts, :expected_hash) do
      expected when is_binary(expected) and expected != "" ->
        hash = module_hash(bytes)
        if constant_time_equal?(hash, expected), do: {:ok, hash}, else: {:error, :hash_mismatch}

      _ ->
        {:error, :no_pinned_hash}
    end
  end

  defp check_signature(bytes, opts) do
    require_signature? = Keyword.get(opts, :require_signature, false)
    key = Keyword.get(opts, :hmac_key)
    signature = Keyword.get(opts, :signature)

    cond do
      # Malformed types fail closed (Neon blocker 4).
      not is_nil(key) and not (is_binary(key) and key != "") ->
        {:error, :bad_signature}

      not is_nil(signature) and not is_binary(signature) ->
        {:error, :bad_signature}

      not is_boolean(require_signature?) ->
        {:error, :bad_signature}

      is_binary(key) and is_binary(signature) ->
        if constant_time_equal?(sign(bytes, key), signature),
          do: :ok,
          else: {:error, :bad_signature}

      is_binary(key) ->
        {:error, :signature_required}

      is_binary(signature) ->
        {:error, :bad_signature}

      require_signature? ->
        {:error, :signature_required}

      true ->
        :ok
    end
  end

  defp constant_time_equal?(a, b) when is_binary(a) and is_binary(b) do
    byte_size(a) == byte_size(b) and :crypto.hash_equals(a, b)
  end

  # --- rules ---

  defp parse_rules(payload) do
    case Jason.decode(payload) do
      {:ok, %{"rules" => rules} = table} when is_list(rules) and map_size(table) == 1 ->
        if Enum.all?(rules, &valid_rule?/1),
          do: {:ok, rules},
          else: {:error, :unsupported_rule}

      _ ->
        {:error, :bad_payload}
    end
  end

  defp valid_rule?(%{"require" => "authenticated"} = rule), do: map_size(rule) == 1

  defp valid_rule?(%{"require_role_in" => roles} = rule),
    do: map_size(rule) == 1 and string_list?(roles)

  defp valid_rule?(%{"allow_check_in" => checks} = rule),
    do: map_size(rule) == 1 and string_list?(checks)

  defp valid_rule?(%{"deny_tenant_in" => tenants} = rule),
    do: map_size(rule) == 1 and string_list?(tenants)

  defp valid_rule?(_), do: false

  defp string_list?(list),
    do: is_list(list) and list != [] and Enum.all?(list, &(is_binary(&1) and &1 != ""))

  defp subject(request) do
    case Map.get(request, "subject") do
      subject when is_map(subject) -> subject
      _ -> %{}
    end
  end

  defp apply_rule(%{"require" => "authenticated"} = rule, request) when map_size(rule) == 1 do
    if subject(request)["authenticated"] == true do
      {:pass, "require authenticated: satisfied"}
    else
      {:decide, :deny, "require authenticated: failed"}
    end
  end

  defp apply_rule(%{"require_role_in" => roles} = rule, request) when map_size(rule) == 1 do
    held = subject(request)["roles"]
    held = if is_list(held), do: held, else: []
    # Native runtime role_match?/2 is case-insensitive; mirror it.
    required = Enum.map(roles, &String.downcase/1)

    if Enum.any?(held, &(is_binary(&1) and String.downcase(&1) in required)) do
      {:pass, "require role in #{inspect(roles)}: satisfied"}
    else
      {:decide, :deny, "require role in #{inspect(roles)}: failed"}
    end
  end

  defp apply_rule(%{"deny_tenant_in" => tenants} = rule, request) when map_size(rule) == 1 do
    if Map.get(request, "tenant") in tenants do
      {:decide, :deny, "deny tenant in #{inspect(tenants)}: matched"}
    else
      {:pass, "deny tenant in #{inspect(tenants)}: no match"}
    end
  end

  defp apply_rule(%{"allow_check_in" => checks} = rule, request) when map_size(rule) == 1 do
    if Map.get(request, "check") in checks do
      {:decide, :allow, "allow check in #{inspect(checks)}: matched"}
    else
      {:pass, "allow check in #{inspect(checks)}: no match"}
    end
  end

  defp apply_rule(_rule, _request), do: {:decide, :deny, "unknown rule: fail closed"}
end
