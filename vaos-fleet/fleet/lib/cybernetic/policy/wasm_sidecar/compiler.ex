defmodule Cybernetic.Policy.WasmSidecar.Compiler do
  @moduledoc """
  Compiles the supported subset of the native policy DSL
  (`Cybernetic.Intelligence.Policy.DSL`) into a signed-ready,
  EXECUTABLE WASM policy module: `vaos.policy` custom section (rule
  JSON for the stub evaluator) plus real code — exported
  `memory` (1 page, max 1) and `decide(auth, tenant_ptr, tenant_len,
  check_ptr, check_len, roles_ptr, roles_len) -> 1 allow | 0 deny`,
  no imports. The Node/V8 sidecar (`:wasm_node` mode) executes this
  bytecode; the stub sidecar evaluates the same rules from JSON.
  Differential tests pin both against the native oracle.

  Supported AST rules — anything else is `{:error, {:unsupported, rule}}`,
  never silently dropped (fail closed at compile time):

  - `{:require, :authenticated}`
  - `{:require, {:any_role, roles}}` / `{:require, {:role, role}}`
  - `{:deny, {:in, [:context, :tenant_id], tenants}}`
  - `{:allow, {:in, [:resource, :check], checks}}`

  Role names are lowercased at compile time to match the native
  runtime's case-insensitive `role_match?/2`; the stub evaluator
  lowercases held roles the same way, so differential parity holds.
  """

  alias Cybernetic.Policy.WasmSidecar.StubVerifier

  @spec compile_policy(map()) :: {:ok, binary(), String.t()} | {:error, term()}
  def compile_policy(%{ast: {:policy, rules}}) when is_list(rules) do
    with {:ok, compiled} <- compile_rules(rules) do
      module = build_executable_module(compiled)
      {:ok, module, StubVerifier.module_hash(module)}
    end
  end

  def compile_policy(_), do: {:error, :invalid_policy}

  @spec compile_rules([term()]) :: {:ok, [map()]} | {:error, term()}
  def compile_rules(rules) when is_list(rules) do
    Enum.reduce_while(rules, {:ok, []}, fn rule, {:ok, acc} ->
      case compile_rule(rule) do
        {:ok, compiled} -> {:cont, {:ok, acc ++ [compiled]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp compile_rule({:require, :authenticated}), do: {:ok, %{"require" => "authenticated"}}

  defp compile_rule({:require, {:any_role, roles}}) when is_list(roles) do
    with {:ok, roles} <- string_values(roles),
         :ok <- valid_roles(roles) do
      {:ok, %{"require_role_in" => Enum.map(roles, &String.downcase/1)}}
    end
  end

  defp compile_rule({:require, {:role, role}}) do
    with {:ok, [role]} <- string_values([role]),
         :ok <- valid_roles([role]) do
      {:ok, %{"require_role_in" => [String.downcase(role)]}}
    end
  end

  # Roles are newline-joined in the WASM ABI: control chars or
  # non-ASCII (JS vs Elixir downcase divergence) would break parity.
  defp valid_roles(roles) do
    if Enum.all?(roles, &Regex.match?(~r/\A[\x21-\x7E]+\z/, &1)),
      do: :ok,
      else: {:error, {:unsupported_roles, roles}}
  end

  # Native oracle stringifies nil/true/false and reads root-first
  # lists as paths; refuse those literals at compile time.
  defp valid_values(values) do
    cond do
      hd(values) in ["context", "resource", "action", "environment"] ->
        {:error, {:unsupported_values, values}}

      Enum.any?(values, &(&1 in ["nil", "true", "false"])) ->
        {:error, {:unsupported_values, values}}

      true ->
        :ok
    end
  end

  defp compile_rule({:deny, {:in, path, values}}) do
    if tenant_path?(path) do
      with {:ok, values} <- string_values(values), :ok <- valid_values(values), do: {:ok, %{"deny_tenant_in" => values}}
    else
      {:error, {:unsupported, {:deny, {:in, path, values}}}}
    end
  end

  defp compile_rule({:allow, {:in, path, values}}) do
    if check_path?(path) do
      with {:ok, values} <- string_values(values), :ok <- valid_values(values), do: {:ok, %{"allow_check_in" => values}}
    else
      {:error, {:unsupported, {:allow, {:in, path, values}}}}
    end
  end

  defp compile_rule(rule), do: {:error, {:unsupported, rule}}

  defp tenant_path?(path),
    do: path in [[:context, :tenant_id], ["context", "tenant_id"], [:context, "tenant_id"]]

  defp check_path?(path),
    do: path in [[:resource, :check], ["resource", "check"], [:resource, "check"]]

  defp string_values(values) when is_list(values) and values != [] do
    valid? = fn
      v when is_binary(v) -> v != ""
      v when is_atom(v) and not is_boolean(v) and not is_nil(v) -> true
      _ -> false
    end

    if Enum.all?(values, valid?) do
      {:ok, Enum.map(values, &to_string/1)}
    else
      {:error, {:unsupported_values, values}}
    end
  end

  defp string_values(values), do: {:error, {:unsupported_values, values}}

  # --- executable WASM emission ---
  # Data segment at 1024 holds rule strings; the sidecar writes the
  # request at tenant=0, check=256, roles-blob=512 (caps in sidecar).
  @data_base 1024

  @doc "Build executable module (custom rule section + code) from compiled rules."
  @spec build_executable_module([map()]) :: binary()
  def build_executable_module(rules) when is_list(rules) do
    {data, offsets} = layout_strings(rules)
    custom = StubVerifier.build_module(Jason.encode!(%{"rules" => rules}))
    # build_module = header + custom section; append executable sections.
    custom <>
      section(1, vec([<<0x60, 4, 0x7F, 0x7F, 0x7F, 0x7F, 1, 0x7F>>, <<0x60, 7, 0x7F, 0x7F, 0x7F, 0x7F, 0x7F, 0x7F, 0x7F, 1, 0x7F>>])) <>
      section(3, vec([<<0>>, <<0>>, <<1>>])) <>
      section(5, vec([<<1, 1, 1>>])) <>
      section(7, vec([export_entry("memory", 2, 0), export_entry("decide", 0, 2)])) <>
      section(10, vec([func_body(cmp_body()), func_body(contains_body()), func_body(decide_body(rules, offsets))])) <>
      section(11, vec([<<0>> <> i32_const(@data_base) <> <<0x0B>> <> vec_bytes(data)]))
  end

  defp layout_strings(rules) do
    strings =
      Enum.flat_map(rules, fn
        %{"require_role_in" => roles} -> Enum.map(roles, &("\n" <> &1 <> "\n"))
        %{"deny_tenant_in" => vals} -> vals
        %{"allow_check_in" => vals} -> vals
        _ -> []
      end)

    {data, offsets, _next} =
      Enum.reduce(strings, {"", %{}, @data_base}, fn s, {data, offsets, next} ->
        {data <> s, Map.put_new(offsets, s, {next, byte_size(s)}), next + byte_size(s)}
      end)

    {data, offsets}
  end

  # cmp(a_ptr,a_len,b_ptr,b_len) -> i32 ; local 4 = i
  defp cmp_body do
    <<1, 1, 0x7F>> <>
      # if a_len != b_len return 0
      local_get(1) <> local_get(3) <> <<0x47, 0x04, 0x40>> <> i32_const(0) <> <<0x0F, 0x0B>> <>
      # loop
      <<0x03, 0x40>> <>
      local_get(4) <> local_get(1) <> <<0x4E, 0x04, 0x40>> <> i32_const(1) <> <<0x0F, 0x0B>> <>
      local_get(0) <> local_get(4) <> <<0x6A, 0x2D, 0, 0>> <>
      local_get(2) <> local_get(4) <> <<0x6A, 0x2D, 0, 0, 0x47, 0x04, 0x40>> <>
      i32_const(0) <> <<0x0F, 0x0B>> <>
      local_get(4) <> i32_const(1) <> <<0x6A, 0x21, 4, 0x0C, 0, 0x0B>> <>
      i32_const(0)
  end

  # contains(hay_ptr,hay_len,needle_ptr,needle_len) -> i32 ; local 4 = i
  defp contains_body do
    <<1, 1, 0x7F>> <>
      local_get(3) <> local_get(1) <> <<0x4B, 0x04, 0x40>> <> i32_const(0) <> <<0x0F, 0x0B>> <>
      <<0x03, 0x40>> <>
      # if i > hay_len - needle_len return 0
      local_get(4) <> local_get(1) <> local_get(3) <> <<0x6B, 0x4B, 0x04, 0x40>> <>
      i32_const(0) <> <<0x0F, 0x0B>> <>
      # if cmp(hay+i, needle_len, needle, needle_len) return 1
      local_get(0) <> local_get(4) <> <<0x6A>> <> local_get(3) <> local_get(2) <> local_get(3) <>
      <<0x10, 0, 0x04, 0x40>> <> i32_const(1) <> <<0x0F, 0x0B>> <>
      local_get(4) <> i32_const(1) <> <<0x6A, 0x21, 4, 0x0C, 0, 0x0B>> <>
      i32_const(0)
  end

  # decide(auth, tenant_ptr, tenant_len, check_ptr, check_len, roles_ptr, roles_len)
  defp decide_body(rules, offsets) do
    body =
      Enum.map_join(rules, fn
        %{"require" => "authenticated"} ->
          local_get(0) <> <<0x45, 0x04, 0x40>> <> i32_const(0) <> <<0x0F, 0x0B>>

        %{"require_role_in" => roles} ->
          any =
            Enum.map_join(roles, fn role ->
              {ptr, len} = Map.fetch!(offsets, "\n" <> role <> "\n")
              local_get(5) <> local_get(6) <> i32_const(ptr) <> i32_const(len) <> <<0x10, 1>>
            end)

          ors = String.duplicate(<<0x72>>, max(length(roles) - 1, 0))
          any <> ors <> <<0x45, 0x04, 0x40>> <> i32_const(0) <> <<0x0F, 0x0B>>

        %{"deny_tenant_in" => vals} ->
          any_cmp(vals, offsets, 1, 2) <> <<0x04, 0x40>> <> i32_const(0) <> <<0x0F, 0x0B>>

        %{"allow_check_in" => vals} ->
          any_cmp(vals, offsets, 3, 4) <> <<0x04, 0x40>> <> i32_const(1) <> <<0x0F, 0x0B>>
      end)

    <<0>> <> body <> i32_const(0)
  end

  defp any_cmp(vals, offsets, ptr_local, len_local) do
    calls =
      Enum.map_join(vals, fn v ->
        {ptr, len} = Map.fetch!(offsets, v)
        local_get(ptr_local) <> local_get(len_local) <> i32_const(ptr) <> i32_const(len) <> <<0x10, 0>>
      end)

    calls <> String.duplicate(<<0x72>>, max(length(vals) - 1, 0))
  end

  defp local_get(i), do: <<0x20, i>>
  defp i32_const(n), do: <<0x41>> <> sleb128(n)

  defp sleb128(n) when n >= 0 and n < 64, do: <<n>>

  defp sleb128(n) when n >= 0 do
    <<Bitwise.bor(Bitwise.band(n, 0x7F), 0x80)>> <> sleb128(Bitwise.bsr(n, 7))
  end

  defp uleb128(n) when n < 128, do: <<n>>
  defp uleb128(n), do: <<Bitwise.bor(Bitwise.band(n, 0x7F), 0x80)>> <> uleb128(Bitwise.bsr(n, 7))

  defp section(id, payload), do: <<id>> <> uleb128(byte_size(payload)) <> payload
  defp vec(items), do: uleb128(length(items)) <> Enum.join(items)
  defp vec_bytes(bytes), do: uleb128(byte_size(bytes)) <> bytes
  defp func_body(body), do: uleb128(byte_size(body) + 1) <> body <> <<0x0B>>
  defp export_entry(name, kind, idx), do: vec_bytes(name) <> <<kind, idx>>
end
