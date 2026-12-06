defmodule Cybernetic.VSM.Node.ToolAccessTest do
  @moduledoc """
  Track B (Magg factory hookup): the governance gate for
  Magg-mediated tool use.

  Magg's own tools are capability surface, not work surface:
  a node adding or enabling an MCP server is widening
  itself, so management invocations require the node's
  grant to carry the tool-acquisition allowance
  (`tool_acquisition`), exactly as worker kinds require the
  kind allowance. Backend tools Magg already aggregates are
  the default ceiling — any node may use them. Every
  decision the gate makes is audit-recorded; acquisitions
  are recorded with the authorizing grant.

  These tests are hermetic: the policy functions are pure,
  and `invoke/4` is exercised with an injected envelope and
  an injected invoker, so no Magg sidecar runs here. The
  live sidecar path is proven in the SDLC tool dispatch
  tests (fake registry tools) and the labeled throwaway
  proof.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.ToolAccess
  alias Cybernetic.VSM.Recursive.ChildS5

  @moduletag timeout: 60_000

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "tool_access_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    :ok
  end

  defp entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  # Audit recording is a cast; poll briefly for the entries
  # a synchronous invoke should have produced.
  defp wait_entries(type, node_id, count) do
    deadline = System.monotonic_time(:millisecond) + 2_000
    poll_entries(type, node_id, count, deadline)
  end

  defp poll_entries(type, node_id, count, deadline) do
    found = entries(type, node_id)

    if length(found) >= count or System.monotonic_time(:millisecond) >= deadline do
      found
    else
      Process.sleep(25)
      poll_entries(type, node_id, count, deadline)
    end
  end

  describe "classify/1" do
    test "Magg's own tools (remote name carries the magg_ self-prefix) are management" do
      assert ToolAccess.classify("magg_magg_add_server") == :management
      assert ToolAccess.classify("magg_magg_status") == :management
      assert ToolAccess.classify("magg_magg_list_servers") == :management
    end

    test "aggregated backend tools are backend" do
      assert ToolAccess.classify("magg_echo15426_echo") == :backend
      assert ToolAccess.classify("magg_somebackend_some_tool") == :backend
    end

    test "non-Magg registry tools are outside the gate's jurisdiction" do
      assert ToolAccess.classify("code_analysis") == :other
      assert ToolAccess.classify("eos_board") == :other
    end
  end

  describe "acquisition?/1" do
    test "adding, enabling, kit-loading, reconfiguring are acquisitions" do
      assert ToolAccess.acquisition?("magg_magg_add_server")
      assert ToolAccess.acquisition?("magg_magg_enable_server")
      assert ToolAccess.acquisition?("magg_magg_load_kit")
      assert ToolAccess.acquisition?("magg_magg_reload_config")
      assert ToolAccess.acquisition?("magg_magg_smart_configure")
    end

    test "reads and narrowings are management but not acquisitions" do
      refute ToolAccess.acquisition?("magg_magg_status")
      refute ToolAccess.acquisition?("magg_magg_list_servers")
      refute ToolAccess.acquisition?("magg_magg_remove_server")
      refute ToolAccess.acquisition?("magg_magg_disable_server")
    end

    test "backend tools are never acquisitions" do
      refute ToolAccess.acquisition?("magg_echo15426_echo")
    end
  end

  describe "authorize/2" do
    test "backend tools are the default ceiling: allowed with no grant at all" do
      assert :ok = ToolAccess.authorize(%{}, "magg_echo15426_echo")
      assert :ok = ToolAccess.authorize(%{workers: 10}, "magg_echo15426_echo")
    end

    test "management tools are refused without the tool-acquisition allowance" do
      assert {:error, {:tool_access_denied, :tool_acquisition_not_granted}} =
               ToolAccess.authorize(%{}, "magg_magg_add_server")

      assert {:error, {:tool_access_denied, :tool_acquisition_not_granted}} =
               ToolAccess.authorize(%{tool_acquisition: false}, "magg_magg_status")
    end

    test "management tools are allowed when the grant carries the allowance" do
      assert :ok =
               ToolAccess.authorize(%{tool_acquisition: true}, "magg_magg_add_server")
    end

    test "the cohesion ceiling is not an envelope input: the grant alone governs" do
      # The Step 1 ceiling lives in ChildS5 state beside the
      # envelope and binds self-amendment; it never rides
      # the envelope, so it cannot widen or narrow the
      # gate's decision. (The self-amendment refusal that
      # keeps the allowance un-self-grantable is proven in
      # the SDLC dispatch suite, against a live node.)
      assert :ok =
               ToolAccess.authorize(%{tool_acquisition: true}, "magg_magg_add_server")

      assert {:error, {:tool_access_denied, :tool_acquisition_not_granted}} =
               ToolAccess.authorize(%{}, "magg_magg_add_server")
    end

    test "non-Magg tools pass regardless of the envelope" do
      assert :ok = ToolAccess.authorize(%{}, "code_analysis")
    end
  end

  describe "invoke/4" do
    test "a backend invocation flows through and is recorded" do
      invoker = fn name, params, _ctx ->
        {:ok, %{"echoed" => params["text"], "via" => name}}
      end

      assert {:ok, %{"echoed" => "hi"}} =
               ToolAccess.invoke("node/backend", "magg_echo15426_echo", %{"text" => "hi"},
                 envelope: %{},
                 invoker: invoker
               )

      recorded = wait_entries(:tool_invocation, "node/backend", 1)
      assert length(recorded) == 1
      assert hd(recorded)["payload"]["tool"] == "magg_echo15426_echo"
      assert hd(recorded)["payload"]["class"] == "backend"
      assert hd(recorded)["payload"]["outcome"] == "ok"
      assert entries(:tool_acquisition, "node/backend") == []
    end

    test "an ungoverned node's management attempt is refused before the invoker and recorded" do
      test_pid = self()

      invoker = fn _name, _params, _ctx ->
        send(test_pid, :invoker_called)
        {:ok, %{}}
      end

      assert {:error, {:tool_access_denied, :tool_acquisition_not_granted}} =
               ToolAccess.invoke("node/ungoverned", "magg_magg_add_server", %{"name" => "x"},
                 envelope: %{},
                 invoker: invoker
               )

      refute_received :invoker_called

      refused = wait_entries(:tool_invocation_refused, "node/ungoverned", 1)
      assert length(refused) == 1
      assert hd(refused)["payload"]["tool"] == "magg_magg_add_server"
      assert hd(refused)["payload"]["reason"] =~ "tool_acquisition_not_granted"
      assert entries(:tool_invocation, "node/ungoverned") == []
    end

    test "a governed acquisition is recorded with the authorizing grant" do
      invoker = fn _name, _params, _ctx -> {:ok, %{"status" => "added"}} end

      assert {:ok, _} =
               ToolAccess.invoke(
                 "node/governed",
                 "magg_magg_add_server",
                 %{"name" => "echo999"},
                 envelope: %{tool_acquisition: true},
                 invoker: invoker
               )

      acquisitions = wait_entries(:tool_acquisition, "node/governed", 1)
      assert length(acquisitions) == 1
      payload = hd(acquisitions)["payload"]
      assert payload["tool"] == "magg_magg_add_server"
      assert payload["server"] == "echo999"
      assert payload["grant"]["tool_acquisition"] == true

      assert length(wait_entries(:tool_invocation, "node/governed", 1)) == 1
    end

    test "an acquisition record carries the cohesion ceiling the node stood in" do
      invoker = fn _name, _params, _ctx -> {:ok, %{"status" => "added"}} end
      ceiling = %{workers: 40, rate_limit: 200, memory_mb: 512}

      assert {:ok, _} =
               ToolAccess.invoke(
                 "node/framed",
                 "magg_magg_add_server",
                 %{"name" => "echo888"},
                 envelope: %{tool_acquisition: true},
                 cohesion_ceiling: ceiling,
                 invoker: invoker
               )

      acquisitions = wait_entries(:tool_acquisition, "node/framed", 1)
      grant = hd(acquisitions)["payload"]["grant"]
      assert grant["tool_acquisition"] == true
      assert grant["cohesion_ceiling"]["workers"] == 40
      assert grant["cohesion_ceiling"]["memory_mb"] == 512
    end

    test "a governed non-acquisition management call records no acquisition" do
      invoker = fn _name, _params, _ctx -> {:ok, %{"status" => "ok"}} end

      assert {:ok, _} =
               ToolAccess.invoke("node/reader", "magg_magg_status", %{},
                 envelope: %{tool_acquisition: true},
                 invoker: invoker
               )

      assert length(wait_entries(:tool_invocation, "node/reader", 1)) == 1
      assert entries(:tool_acquisition, "node/reader") == []
    end

    test "an invoker error propagates and is recorded as an error outcome" do
      invoker = fn _name, _params, _ctx -> {:error, "sidecar down"} end

      assert {:error, "sidecar down"} =
               ToolAccess.invoke("node/err", "magg_echo15426_echo", %{},
                 envelope: %{},
                 invoker: invoker
               )

      recorded = wait_entries(:tool_invocation, "node/err", 1)
      assert hd(recorded)["payload"]["outcome"] == "error"
      assert entries(:tool_acquisition, "node/err") == []
    end

    test "with no injected envelope and no live ChildS5, invocation fails closed" do
      invoker = fn _name, _params, _ctx -> {:ok, %{}} end

      assert {:error, :envelope_unavailable} =
               ToolAccess.invoke("node/ghost", "magg_echo15426_echo", %{}, invoker: invoker)

      refused = wait_entries(:tool_invocation_refused, "node/ghost", 1)
      assert hd(refused)["payload"]["reason"] =~ "envelope_unavailable"
    end
  end

  describe "the grant plumbing" do
    test "Config validation refuses a non-boolean tool_acquisition" do
      config = %Config{
        node_id: "node/bad",
        parent_id: "root",
        workload: Cybernetic.Workloads.SDLC,
        purpose: "test",
        tool_acquisition: "yes"
      }

      assert {:error, {:invalid_config, :invalid_tool_acquisition}} = Config.validate(config)
    end

    test "ChildS5 grant validation refuses a non-boolean tool_acquisition" do
      grant = %{
        purpose: "test",
        policies: [],
        limits: %{workers: 1, rate_limit: 1, memory_mb: 64},
        tool_acquisition: "yes"
      }

      assert {:error, :invalid_tool_acquisition} = ChildS5.validate_grant(grant)
    end

    test "ChildS5 grant validation accepts the allowance and its absence alike" do
      base = %{
        purpose: "test",
        policies: [],
        limits: %{workers: 1, rate_limit: 1, memory_mb: 64}
      }

      assert :ok = ChildS5.validate_grant(Map.put(base, :tool_acquisition, true))
      assert :ok = ChildS5.validate_grant(Map.put(base, :tool_acquisition, false))
      assert :ok = ChildS5.validate_grant(base)
    end
  end
end
