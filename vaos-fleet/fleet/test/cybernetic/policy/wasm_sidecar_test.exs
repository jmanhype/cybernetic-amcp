defmodule Cybernetic.Policy.WasmSidecarTest do
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.Policy.DSL
  alias Cybernetic.Intelligence.Policy.Runtime
  alias Cybernetic.Policy.WasmSidecar
  alias Cybernetic.Policy.WasmSidecar.StubVerifier

  # The same small rule set in both forms: the stub module (sidecar) and
  # the DSL policy (native oracle). Parity between them is the point.
  @rule_table_json Jason.encode!(%{
                     "rules" => [
                       %{"require" => "authenticated"},
                       %{"require_role_in" => ["admin", "editor"]},
                       %{"deny_tenant_in" => ["blocked-tenant"]},
                       %{"allow_check_in" => ["mix test", "pytest"]}
                     ]
                   })

  @oracle_dsl """
  require :authenticated
  require role in [:admin, :editor]
  deny when: context.tenant_id in ["blocked-tenant"]
  allow when: resource.check in ["mix test", "pytest"]
  """

  @base_request %{
    "tenant" => "tenant-a",
    "repo" => "org/repo",
    "check" => "mix test",
    "limits" => %{"timeout_ms" => 5_000, "memory_mb" => 512},
    "mandate_id" => "m-1",
    "subject" => %{"authenticated" => true, "roles" => ["admin"]}
  }

  setup do
    Application.put_env(:cybernetic, :allow_wasm_sidecar_override, true)
    on_exit(fn -> Application.delete_env(:cybernetic, :allow_wasm_sidecar_override) end)
    module = StubVerifier.build_module(@rule_table_json)
    hash = StubVerifier.module_hash(module)
    {:ok, module: module, hash: hash}
  end

  defp decide_opts(module, hash, extra \\ []) do
    [module: module, expected_policy_hash: hash] ++ extra
  end

  defp sys_exe(name, fallback), do: System.find_executable(name) || fallback

  # --- canonical JSON ---

  test "canonical_json/1 sorts keys recursively and is deterministic" do
    assert WasmSidecar.canonical_json(%{
             "b" => 1,
             "a" => %{"d" => 4, "c" => 3},
             "z" => ["b", "a"]
           }) == "{\"a\":{\"c\":3,\"d\":4},\"b\":1,\"z\":[\"b\",\"a\"]}"
  end

  test "canonical_json/1 treats atom and string keys identically" do
    assert WasmSidecar.canonical_json(%{b: 1, a: 2}) ==
             WasmSidecar.canonical_json(%{"a" => 2, "b" => 1})
  end

  test "request_hash/1 is stable across key order" do
    a = %{"x" => 1, "y" => %{"m" => 2, "n" => 3}}
    b = %{"y" => %{"n" => 3, "m" => 2}, "x" => 1}
    assert WasmSidecar.request_hash(a) == WasmSidecar.request_hash(b)
    assert String.length(WasmSidecar.request_hash(a)) == 64
  end

  # --- happy paths through the real Port sidecar ---

  test "decide/2 allows a request matching the rules", %{module: module, hash: hash} do
    assert {:ok, %{verdict: :allow, reasons: reasons, policy_hash: ^hash, stub?: true}} =
             WasmSidecar.decide(@base_request, decide_opts(module, hash))

    assert is_list(reasons) and reasons != []
    assert Enum.all?(reasons, &is_binary/1)
  end

  test "decide/2 denies an unauthenticated subject", %{module: module, hash: hash} do
    request = put_in(@base_request["subject"]["authenticated"], false)

    assert {:ok, %{verdict: :deny, stub?: true}} =
             WasmSidecar.decide(request, decide_opts(module, hash, timeout_ms: 60_000))
  end

  test "decide/2 denies a tenant on the blocklist", %{module: module, hash: hash} do
    request = %{@base_request | "tenant" => "blocked-tenant"}

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(request, decide_opts(module, hash, timeout_ms: 60_000))

    assert Enum.any?(reasons, &String.contains?(&1, "deny tenant"))
  end

  test "decide/2 denies a check outside the allow list", %{module: module, hash: hash} do
    request = %{@base_request | "check" => "rm -rf /"}

    assert {:ok, %{verdict: :deny}} =
             WasmSidecar.decide(request, decide_opts(module, hash, timeout_ms: 60_000))
  end

  # --- fail-closed: module verification ---

  test "decide/2 denies a tampered module (hash mismatch)", %{module: module, hash: hash} do
    tampered = module <> "x"

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(tampered, hash))

    assert Enum.any?(reasons, &String.contains?(&1, "hash_mismatch"))
  end

  test "decide/2 denies when the pinned hash is wrong", %{module: module} do
    wrong_hash = String.duplicate("0", 64)

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(module, wrong_hash))

    assert Enum.any?(reasons, &String.contains?(&1, "hash_mismatch"))
  end

  test "decide/2 denies without a module or pinned hash", %{module: module, hash: hash} do
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, expected_policy_hash: hash)

    assert Enum.any?(reasons, &String.contains?(&1, "no_module"))

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, module: module)

    assert Enum.any?(reasons, &String.contains?(&1, "no_pinned_hash"))
  end

  test "decide/2 denies non-WASM bytes (bad magic)", %{module: module, hash: hash} do
    <<_magic::binary-size(4), rest::binary>> = module
    bad = "XXXX" <> rest

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(bad, StubVerifier.module_hash(bad)))

    assert Enum.any?(reasons, &String.contains?(&1, "bad_magic"))
  end

  test "decide/2 denies an unsupported WASM version", %{module: module, hash: hash} do
    <<magic::binary-size(4), _version::binary-size(4), rest::binary>> = module
    bad = magic <> <<2, 0, 0, 0>> <> rest

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(bad, StubVerifier.module_hash(bad)))

    assert Enum.any?(reasons, &String.contains?(&1, "unsupported_version"))
  end

  test "decide/2 denies an oversized module", %{hash: hash} do
    big = StubVerifier.build_module(String.duplicate(" ", 2_000_000))
    big_hash = StubVerifier.module_hash(big)

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(big, big_hash))

    assert Enum.any?(reasons, &String.contains?(&1, "module_too_large"))
    # sanity: the fixture really is over the cap
    assert byte_size(big) > StubVerifier.max_module_bytes()
    _ = hash
  end

  test "decide/2 denies a bad HMAC signature", %{module: module, hash: hash} do
    signature = StubVerifier.sign(module, "key-a")

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash, hmac_key: "key-b", signature: signature)
             )

    assert Enum.any?(reasons, &String.contains?(&1, "bad_signature"))
  end

  test "decide/2 denies a missing signature when one is required", %{
    module: module,
    hash: hash
  } do
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash, require_signature: true)
             )

    assert Enum.any?(reasons, &String.contains?(&1, "signature_required"))
  end

  test "decide/2 denies a key without a signature (fail closed)", %{
    module: module,
    hash: hash
  } do
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(module, hash, hmac_key: "key-a"))

    assert Enum.any?(reasons, &String.contains?(&1, "signature_required"))
  end

  test "decide/2 allows with a valid HMAC signature", %{module: module, hash: hash} do
    signature = StubVerifier.sign(module, "key-a")

    assert {:ok, %{verdict: :allow}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash, hmac_key: "key-a", signature: signature)
             )
  end

  test "decide/2 denies a module with an unsupported rule", %{hash: _hash} do
    bad_rules = Jason.encode!(%{"rules" => [%{"teleport" => true}]})
    module = StubVerifier.build_module(bad_rules)
    module_hash = StubVerifier.module_hash(module)

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(module, module_hash))

    assert Enum.any?(reasons, &String.contains?(&1, "unsupported_rule"))
  end

  # --- fail-closed: sidecar transport ---

  test "decide/2 denies on sidecar timeout", %{module: module, hash: hash} do
    sleep = sys_exe("sleep", "/usr/bin/sleep")

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash,
                 sidecar_executable: sleep,
                 sidecar_args: ["30"],
                 timeout_ms: 50
               )
             )

    assert Enum.any?(reasons, &String.contains?(&1, "timeout"))
  end

  test "decide/2 denies on sidecar crash", %{module: module, hash: hash} do
    false_exe = sys_exe("false", "/usr/bin/false")

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash, sidecar_executable: false_exe, sidecar_args: [])
             )

    assert Enum.any?(reasons, &String.contains?(&1, "sidecar_crash"))
  end

  test "decide/2 denies on malformed sidecar output", %{module: module, hash: hash} do
    cat = sys_exe("cat", "/bin/cat")

    # `cat` echoes the envelope back: valid JSON, but no verdict field.
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash, sidecar_executable: cat, sidecar_args: [])
             )

    assert Enum.any?(reasons, &String.contains?(&1, "bad_response"))

    echo = sys_exe("echo", "/usr/bin/echo")

    # `echo` prints non-JSON.
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash, sidecar_executable: echo, sidecar_args: ["garbage"])
             )

    assert Enum.any?(reasons, &String.contains?(&1, "bad_response"))
  end

  test "decide/2 denies when the sidecar executable is unavailable (no native fallback)",
       %{module: module, hash: hash} do
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash,
                 sidecar_executable: "/nonexistent/nope-xyz",
                 sidecar_args: []
               )
             )

    assert Enum.any?(reasons, &String.contains?(&1, "sidecar_unavailable"))
  end

  test "decide/2 denies an oversized sidecar response", %{module: module, hash: hash} do
    echo = sys_exe("echo", "/usr/bin/echo")

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               @base_request,
               decide_opts(module, hash,
                 sidecar_executable: echo,
                 sidecar_args: [String.duplicate("x", 100_000)],
                 max_response_bytes: 1_024
               )
             )

    assert Enum.any?(reasons, &String.contains?(&1, "response_too_large"))
  end

  test "decide/2 denies an oversized request", %{module: module, hash: hash} do
    request = Map.put(@base_request, "note", String.duplicate("x", 10_000))

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(
               request,
               decide_opts(module, hash, max_request_bytes: 100)
             )

    assert Enum.any?(reasons, &String.contains?(&1, "request_too_large"))
  end

  # --- stub labelling ---

  test "stub verifier is labelled a stub and wasmtime is not available here" do
    assert StubVerifier.stub?() == true
    assert is_boolean(WasmSidecar.real_wasmtime_available?())
    # No wasmtime binary on this VM; if one ever appears, the stub is
    # still the evaluator until the sidecar program is swapped.
    assert WasmSidecar.real_wasmtime_available?() == false
  end

  test "verify_module/2 rejects a missing pinned hash" do
    module = StubVerifier.build_module(@rule_table_json)
    assert StubVerifier.verify_module(module, []) == {:error, :no_pinned_hash}
  end

  # --- Neon fix-round tests ---

  test "timed-out child OS process is killed (no survivor)", %{module: module, hash: hash} do
    pidfile = Path.join(System.tmp_dir!(), "cust-a5-pid-#{System.unique_integer([:positive])}")
    sh = sys_exe("sh", "/bin/sh")
    script = "echo $$ > #{pidfile}; exec sleep 30"

    assert {:ok, %{verdict: :deny}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_executable: sh, sidecar_args: ["-c", script], timeout_ms: 300))

    pid = pidfile |> File.read!() |> String.trim()
    Process.sleep(200)
    refute File.exists?("/proc/#{pid}")
    File.rm(pidfile)
  end

  test "slow-drip sidecar hits total deadline", %{module: module, hash: hash} do
    sh = sys_exe("sh", "/bin/sh")
    script = "while true; do printf x; sleep 0.05; done"
    start = System.monotonic_time(:millisecond)

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_executable: sh, sidecar_args: ["-c", script], timeout_ms: 400))

    assert System.monotonic_time(:millisecond) - start < 2_000
    assert Enum.any?(reasons, &String.contains?(&1, "timeout"))
  end

  test "sidecar policy_hash mismatch denies", %{module: module, hash: hash} do
    echo = sys_exe("echo", "/usr/bin/echo")
    bad = Jason.encode!(%{"verdict" => "allow", "reasons" => [], "policy_hash" => "deadbeef", "stub" => true})

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_executable: echo, sidecar_args: [bad]))

    assert Enum.any?(reasons, &String.contains?(&1, "policy_hash_mismatch"))
  end

  test "malformed opts fail closed", %{module: module, hash: hash} do
    for extra <- [
          [max_request_bytes: nil],
          [max_response_bytes: nil],
          [timeout_ms: -1],
          [timeout_ms: :infinity],
          [hmac_key: 123],
          [hmac_key: ""],
          [signature: "abc"],
          [sidecar_args: ["x"]],
          [sidecar_mode: :bogus]
        ] do
      assert {:ok, %{verdict: :deny}} = WasmSidecar.decide(@base_request, decide_opts(module, hash, extra)),
             "expected deny for #{inspect(extra)}"
    end
  end

  test "override forbidden without config gate", %{module: module, hash: hash} do
    Application.delete_env(:cybernetic, :allow_wasm_sidecar_override)
    echo = sys_exe("echo", "/usr/bin/echo")

    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_executable: echo, sidecar_args: ["x"]))

    assert Enum.any?(reasons, &String.contains?(&1, "sidecar_override_forbidden"))
  end

  test "canonical JSON rejects collisions and structs", %{module: module, hash: hash} do
    assert_raise ArgumentError, fn -> WasmSidecar.canonical_json(%{"a" => 2, a: 1}) end
    assert_raise ArgumentError, fn -> WasmSidecar.canonical_json(%URI{}) end

    assert {:ok, %{verdict: :deny}} =
             WasmSidecar.decide(%{"a" => 2, a: 1}, decide_opts(module, hash))
  end

  test "rule maps with extra keys rejected; unknown rule denies" do
    bad = StubVerifier.build_module(Jason.encode!(%{"rules" => [%{"require" => "authenticated", "x" => 1}]}))
    assert {:error, :unsupported_rule} =
             StubVerifier.verify_module(bad, expected_hash: StubVerifier.module_hash(bad))

    assert {:deny, _} = StubVerifier.evaluate([%{"bogus" => 1}], @base_request)
  end

  test "built module is structurally valid WASM with one policy section", %{module: module, hash: hash} do
    assert {:ok, %{hash: ^hash}} = StubVerifier.verify_binary(module, expected_hash: hash)
    # Legacy JSON-after-header format is rejected.
    legacy = StubVerifier.wasm_magic() <> StubVerifier.wasm_version() <> @rule_table_json
    assert {:error, _} = StubVerifier.verify_binary(legacy, expected_hash: StubVerifier.module_hash(legacy))
    # Trailing garbage rejected.
    assert {:error, :bad_section} =
             StubVerifier.verify_binary(module <> <<99>>, expected_hash: StubVerifier.module_hash(module <> <<99>>))
  end

  test "wasmtime mode denies honestly when unavailable", %{module: module, hash: hash} do
    if not WasmSidecar.real_wasmtime_available?() do
      assert {:ok, %{verdict: :deny, reasons: reasons, stub?: false}} =
               WasmSidecar.decide(@base_request, decide_opts(module, hash, sidecar_mode: :wasmtime))

      assert Enum.any?(reasons, &String.contains?(&1, "wasmtime_unavailable"))
    end
  end

  test "compiler: DSL policy compiles to module with parity incl. role case" do
    {:ok, policy} = DSL.parse(@oracle_dsl, name: "compiled")
    assert {:ok, module, hash} = Cybernetic.Policy.WasmSidecar.Compiler.compile_policy(policy)

    request = put_in(@base_request["subject"]["roles"], ["ADMIN"])
    assert {:ok, %{verdict: :allow}} = WasmSidecar.decide(request, decide_opts(module, hash, timeout_ms: 60_000))
    assert Runtime.evaluate(policy, oracle_context(request)) == :allow

    {:ok, bad} = DSL.parse("allow when: resource.status in [:draft]", name: "bad")
    assert {:error, {:unsupported, _}} = Cybernetic.Policy.WasmSidecar.Compiler.compile_policy(bad)
  end

  test "differential fuzz: compiled module vs oracle over generated requests" do
    {:ok, policy} = DSL.parse(@oracle_dsl, name: "fuzz")
    {:ok, module, hash} = Cybernetic.Policy.WasmSidecar.Compiler.compile_policy(policy)
    {:ok, %{rules: rules}} = StubVerifier.verify_module(module, expected_hash: hash)

    tenants = ["tenant-a", "blocked-tenant", nil]
    checks = ["mix test", "pytest", "rm -rf /", nil]
    auths = [true, false, nil]
    rolesets = [["admin"], ["editor"], ["viewer"], [], ["Admin"]]

    for tenant <- tenants, check <- checks, auth <- auths, roles <- rolesets do
      request = %{
        "tenant" => tenant,
        "check" => check,
        "repo" => "org/repo",
        "limits" => %{"timeout_ms" => 100},
        "mandate_id" => "m",
        "subject" => %{"authenticated" => auth, "roles" => roles}
      }

      {stub_verdict, _} = StubVerifier.evaluate(rules, request)
      oracle = Runtime.evaluate(policy, oracle_context(request))
      assert stub_verdict == oracle, "parity mismatch for #{inspect(request)}"
    end
  end


  # --- real WASM execution (Node/V8 sidecar) ---

  defp compiled_module do
    {:ok, policy} = DSL.parse(@oracle_dsl, name: "node")
    {:ok, module, hash} = Cybernetic.Policy.WasmSidecar.Compiler.compile_policy(policy)
    {policy, module, hash}
  end

  test "wasm_node mode executes compiled bytecode: allow + deny paths" do
    {_policy, module, hash} = compiled_module()
    opts = decide_opts(module, hash, sidecar_mode: :wasm_node)
    assert {:ok, %{verdict: :allow, stub?: false}} = WasmSidecar.decide(@base_request, opts)
    assert {:ok, %{verdict: :deny, stub?: false}} =
             WasmSidecar.decide(put_in(@base_request["subject"]["roles"], ["viewer"]), opts)
    assert {:ok, %{verdict: :deny}} =
             WasmSidecar.decide(%{@base_request | "tenant" => "blocked-tenant"}, opts)
    assert {:ok, %{verdict: :allow}} =
             WasmSidecar.decide(put_in(@base_request["subject"]["roles"], ["ADMIN"]), opts)
  end

  test "wasm_node differential parity vs oracle over generated requests" do
    {policy, module, hash} = compiled_module()
    opts = decide_opts(module, hash, sidecar_mode: :wasm_node)

    for tenant <- ["tenant-a", "blocked-tenant", nil],
        check <- ["mix test", "rm -rf /", nil],
        auth <- [true, false],
        roles <- [["admin"], ["viewer"], []] do
      request = %{"tenant" => tenant, "check" => check, "repo" => "o/r",
                  "limits" => %{}, "mandate_id" => "m",
                  "subject" => %{"authenticated" => auth, "roles" => roles}}
      assert {:ok, %{verdict: wasm_verdict}} = WasmSidecar.decide(request, opts)
      assert wasm_verdict == Runtime.evaluate(policy, oracle_context(request)),
             "wasm parity mismatch for #{inspect(request)}"
    end
  end

  test "wasm_node denies tampered module and unsigned when signature required" do
    {_policy, module, hash} = compiled_module()
    tampered = module <> <<0>>
    assert {:ok, %{verdict: :deny}} =
             WasmSidecar.decide(@base_request, decide_opts(tampered, hash, sidecar_mode: :wasm_node))
    assert {:ok, %{verdict: :deny}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_mode: :wasm_node, require_signature: true))
    key = "test-key"
    sig = StubVerifier.sign(module, key)
    assert {:ok, %{verdict: :allow}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_mode: :wasm_node,
                 require_signature: true, hmac_key: key, signature: sig))
  end

  test "wasm_node looping module denies at deadline, no hang" do
    # decide body: loop { br 0 } ; i32.const 0
    module = raw_module(<<0x03, 0x40, 0x0C, 0x00, 0x0B, 0x41, 0x00>>, false)
    hash = StubVerifier.module_hash(module)
    start = System.monotonic_time(:millisecond)
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request,
               decide_opts(module, hash, sidecar_mode: :wasm_node, timeout_ms: 400))
    assert System.monotonic_time(:millisecond) - start < 3_000
    assert Enum.any?(reasons, &String.contains?(&1, "timeout"))
  end

  test "wasm_node importing module rejected" do
    module = raw_module(<<0x41, 0x01>>, true)
    hash = StubVerifier.module_hash(module)
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request, decide_opts(module, hash, sidecar_mode: :wasm_node))
    assert Enum.any?(reasons, &String.contains?(&1, "imports forbidden"))
  end

  # Minimal executable module: policy custom section + type/function/
  # memory/export/code; decide is function index (imports ? 1 : 0).
  defp raw_module(decide_instrs, with_import?) do
    custom = StubVerifier.build_module(@rule_table_json)
    type_sec = <<1, 5, 1, 0x60, 0, 1, 0x7F>>
    import_sec = if with_import?, do: <<2, 9, 1, 3, "env", 1, "f", 0, 0>>, else: ""
    func_sec = <<3, 2, 1, 0>>
    mem_sec = <<5, 4, 1, 1, 1, 1>>
    decide_idx = if with_import?, do: 1, else: 0
    export_sec = <<7, 19, 2, 6, "memory", 2, 0, 6, "decide", 0, decide_idx>>
    body = <<0>> <> decide_instrs <> <<0x0B>>
    code_sec = <<10, byte_size(body) + 2, 1, byte_size(body)>> <> body
    custom <> type_sec <> import_sec <> func_sec <> mem_sec <> export_sec <> code_sec
  end


  test "wasm_node newline-forged role denies (Opus H1), compiler rejects control roles" do
    {policy, module, hash} = compiled_module()
    opts = decide_opts(module, hash, sidecar_mode: :wasm_node)
    for roles <- [["viewer\nadmin"], ["admin\n"], ["\nadmin"], ["adm\u00efn"]] do
      request = put_in(@base_request["subject"]["roles"], roles)
      assert {:ok, %{verdict: :deny}} = WasmSidecar.decide(request, opts),
             "forged roles #{inspect(roles)} must deny"
      assert Runtime.evaluate(policy, oracle_context(request)) == :deny
    end
    bad = %{ast: {:policy, [{:require, {:any_role, ["a\nb"]}}]}}
    assert {:error, _} = Cybernetic.Policy.WasmSidecar.Compiler.compile_policy(bad)
  end

  test "large envelope + never-reading sidecar timeout: caller survives (Opus M1)" do
    {_policy, module, hash} = compiled_module()
    # Pad with a large custom section (~900KB) so envelope > pipe buffer.
    pad = String.duplicate("x", 900_000)
    payload = <<3>> <> "pad" <> pad
    section = <<0, 0xA4, 0xF7, 0x36>> <> payload
    big = module <> section
    big_hash = StubVerifier.module_hash(big)
    assert {:ok, %{hash: ^big_hash}} = StubVerifier.verify_binary(big, expected_hash: big_hash)
    sleep = sys_exe("sleep", "/usr/bin/sleep")
    assert {:ok, %{verdict: :deny, reasons: reasons}} =
             WasmSidecar.decide(@base_request,
               decide_opts(big, big_hash, sidecar_executable: sleep, sidecar_args: ["30"], timeout_ms: 300))
    assert Enum.any?(reasons, &String.contains?(&1, "timeout"))
    assert Process.alive?(self())
    _ = hash
  end

  test "decide/2 bad argument types deny instead of raising" do
    assert {:ok, %{verdict: :deny}} = WasmSidecar.decide("nope", [])
    assert {:ok, %{verdict: :deny}} = WasmSidecar.decide(%{}, "nope")
    assert {:ok, %{verdict: :deny}} = WasmSidecar.decide(%{}, [:not_keyword])
  end

  # --- differential tests: stub sidecar vs native DSL oracle ---

  defp oracle_context(request) do
    subject = Map.get(request, "subject", %{}) || %{}

    %{
      context: %{
        authenticated: Map.get(subject, "authenticated") == true,
        roles:
          (Map.get(subject, "roles") || [])
          |> Enum.map(&String.to_atom/1),
        tenant_id: Map.get(request, "tenant"),
        permissions: []
      },
      resource: %{check: Map.get(request, "check")},
      action: :execute,
      environment: %{}
    }
  end

  # Ten sequential sidecar round-trips, each budgeted
  # 60 s per call: the whole-test default (60 s) is the
  # binding constraint under full-suite load (hunt run 4,
  # 2026-12-25, timed this test out in collect_response).
  @tag timeout: 300_000
  test "differential parity: stub sidecar verdict matches the DSL oracle", %{
    module: module,
    hash: hash
  } do
    {:ok, oracle_policy} = DSL.parse(@oracle_dsl, name: "parity-oracle")

    cases = [
      {@base_request, :allow},
      {put_in(@base_request["subject"]["authenticated"], false), :deny},
      {put_in(@base_request["subject"]["roles"], ["viewer"]), :deny},
      {%{@base_request | "check" => "pytest"}
       |> put_in(["subject", "roles"], ["editor"]), :allow},
      {%{@base_request | "tenant" => "blocked-tenant"}, :deny},
      {%{@base_request | "check" => "rm -rf /"}, :deny},
      {put_in(@base_request["subject"]["roles"], []), :deny},
      {Map.delete(@base_request, "subject"), :deny},
      # Missing tenant: absent field, not a blocklist hit — both allow.
      {Map.delete(@base_request, "tenant"), :allow},
      # Missing check: no allow rule matches — both deny.
      {Map.delete(@base_request, "check"), :deny}
    ]

    for {request, expected} <- cases do
      assert {:ok, %{verdict: stub_verdict}} =
               WasmSidecar.decide(request, decide_opts(module, hash, timeout_ms: 60_000))

      oracle_verdict = Runtime.evaluate(oracle_policy, oracle_context(request))

      assert stub_verdict == expected,
             "stub verdict #{inspect(stub_verdict)} != expected #{inspect(expected)} " <>
               "for request #{inspect(request)}"

      assert oracle_verdict == expected,
             "oracle verdict #{inspect(oracle_verdict)} != expected #{inspect(expected)} " <>
               "for request #{inspect(request)}"

      assert stub_verdict == oracle_verdict,
             "parity mismatch for request #{inspect(request)}: " <>
               "stub=#{inspect(stub_verdict)} oracle=#{inspect(oracle_verdict)}"
    end
  end
end
