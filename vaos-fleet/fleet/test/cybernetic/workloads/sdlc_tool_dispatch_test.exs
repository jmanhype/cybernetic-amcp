defmodule Cybernetic.Workloads.SDLCToolDispatchTest do
  @moduledoc """
  Track B (Magg factory hookup): the SDLC factory's tool
  invocation path.

  A queue item carrying a `:tool` hint is dispatched as the
  `:tool` worker kind under its mandate, and the worker's
  invocation goes through the governance gate
  (`Cybernetic.VSM.Node.ToolAccess`) against the node's
  live ChildS5 envelope:

  - an aggregated backend tool is the default ceiling — a
    node invokes it with no special grant;
  - a Magg management tool (adding/enabling a server is
    self-widening) is refused unless the node's grant
    carries the tool-acquisition allowance, and the
    refusal is audit-recorded with the tool never invoked;
  - a governed acquisition succeeds and is recorded with
    the authorizing grant.

  The registry tools here are fakes registered under real
  Magg-shaped names (`magg_<backend>_echo`,
  `magg_magg_add_server`), so the cycle exercises the true
  registry + gate path hermetically; the real sidecar is
  proven by the labeled live proof. The `:tool` kind is
  also still a worker kind: a node whose envelope does not
  allow `:tool` denies the dispatch before any of this.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Core.MCP.Hermes.Registry
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.VSM.Recursive.Supervisor, as: RecursiveSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 120_000

  defmodule FakeTools do
    @moduledoc "Registry-handler fakes shaped like Magg's aggregated tools."

    @spec echo(map(), map()) :: map()
    def echo(params, _context) do
      text = params["text"] || params[:text] || ""

      %{"content" => [%{"type" => "text", "text" => "echo-backend: #{text}"}]}
    end

    @spec add_server(map(), map()) :: map()
    def add_server(params, _context) do
      Agent.update(__MODULE__.Counter, &(&1 + 1))
      %{"content" => [%{"type" => "text", "text" => "added #{params["name"]}"}]}
    end
  end

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_tool_dispatch_test_#{suffix}")
    File.mkdir_p!(dir)
    clock_agent = start_supervised!({Agent, fn -> 0 end})

    start_supervised!(
      {Log,
       dir: dir,
       name: Log,
       clock: fn ->
         DateTime.add(DateTime.utc_now(), Agent.get(clock_agent, & &1), :second)
       end}
    )

    start_supervised!(RecursiveSupervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)

    start_supervised!(%{
      id: FakeTools.Counter,
      start: {Agent, :start_link, [fn -> 0 end, [name: FakeTools.Counter]]}
    })

    {registry_pid, registry_started?} =
      case Registry.start_link([]) do
        {:ok, pid} -> {pid, true}
        {:error, {:already_started, pid}} -> {pid, false}
      end

    :ok = Registry.await_ready(2_000)

    if registry_started? do
      on_exit(fn ->
        if Process.alive?(registry_pid), do: GenServer.stop(registry_pid)
      end)
    end

    {:ok, _} =
      Registry.register_tool(
        "magg_echo999_echo",
        "fake aggregated echo backend",
        %{},
        {FakeTools, :echo}
      )

    {:ok, _} =
      Registry.register_tool(
        "magg_magg_add_server",
        "fake Magg management tool",
        %{},
        {FakeTools, :add_server}
      )

    :ok
  end

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  defp spawn_sdlc(node_id, worker_kinds, tool_acquisition, feed_items) do
    snapshot = %{
      demand: length(feed_items),
      quota_headroom: 0.9,
      items: CycleGate.hints(feed_items)
    }

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: worker_kinds,
      tool_acquisition: tool_acquisition,
      target: %{repo: "test/sandbox", feed: fn -> {:ok, snapshot} end}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  defp tool_item(id, name, params) do
    %{
      id: id,
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: [],
      tool: %{name: name, params: params}
    }
  end

  test "a node invokes an aggregated backend tool in a cycle with no acquisition grant" do
    items = [tool_item("tool-1", "magg_echo999_echo", %{"text" => "hello factory"})]
    workload = spawn_sdlc("sdlc/tool-backend", [:tool], false, items)

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1
    assert report.denied == 0

    calls = audit_entries(:s1_tool_call, "sdlc/tool-backend")
    assert length(calls) == 1
    assert hd(calls)["payload"]["tool"] == "magg_echo999_echo"
    assert hd(calls)["payload"]["outcome"] == "ok"
    assert hd(calls)["payload"]["result_text"] =~ "echo-backend: hello factory"

    invocations = audit_entries(:tool_invocation, "sdlc/tool-backend")
    assert length(invocations) == 1
    assert hd(invocations)["payload"]["class"] == "backend"
    assert audit_entries(:tool_acquisition, "sdlc/tool-backend") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-backend")
  end

  test "an ungoverned node's management attempt is refused, recorded, and never invoked" do
    items = [tool_item("tool-2", "magg_magg_add_server", %{"name" => "sneaky"})]
    workload = spawn_sdlc("sdlc/tool-ungoverned", [:tool], false, items)

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    calls = audit_entries(:s1_tool_call, "sdlc/tool-ungoverned")
    assert length(calls) == 1
    assert hd(calls)["payload"]["outcome"] == "refused"

    refused = audit_entries(:tool_invocation_refused, "sdlc/tool-ungoverned")
    assert length(refused) == 1
    assert hd(refused)["payload"]["tool"] == "magg_magg_add_server"
    assert hd(refused)["payload"]["reason"] =~ "tool_acquisition_not_granted"

    # The management tool itself was never invoked.
    assert Agent.get(FakeTools.Counter, & &1) == 0
    assert audit_entries(:tool_acquisition, "sdlc/tool-ungoverned") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-ungoverned")
  end

  test "a governed node's acquisition succeeds and is recorded with its grant" do
    items = [tool_item("tool-3", "magg_magg_add_server", %{"name" => "echo999"})]
    workload = spawn_sdlc("sdlc/tool-governed", [:tool], true, items)

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    calls = audit_entries(:s1_tool_call, "sdlc/tool-governed")
    assert length(calls) == 1
    assert hd(calls)["payload"]["outcome"] == "ok"

    assert Agent.get(FakeTools.Counter, & &1) == 1

    acquisitions = audit_entries(:tool_acquisition, "sdlc/tool-governed")
    assert length(acquisitions) == 1
    assert hd(acquisitions)["payload"]["server"] == "echo999"
    assert hd(acquisitions)["payload"]["grant"]["tool_acquisition"] == true

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-governed")
  end

  test "the kind allowance still gates the dispatch: no :tool kind, no invocation" do
    items = [tool_item("tool-4", "magg_echo999_echo", %{"text" => "hi"})]
    workload = spawn_sdlc("sdlc/tool-kind-denied", [:triage], true, items)

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 0
    assert report.denied == 1

    denied = audit_entries(:s1_task_denied, "sdlc/tool-kind-denied")
    assert length(denied) == 1
    assert hd(denied)["payload"]["kind"] == "tool"

    assert audit_entries(:s1_tool_call, "sdlc/tool-kind-denied") == []
    assert audit_entries(:tool_invocation, "sdlc/tool-kind-denied") == []

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-kind-denied")
  end

  test "the allowance can be widened onto a live node through the amendment path" do
    items = [tool_item("tool-5", "magg_magg_add_server", %{"name" => "late"})]
    workload = spawn_sdlc("sdlc/tool-amended", [:tool], false, items)

    # Before the amendment the same attempt would be
    # refused; the amendment — not a config edit — is what
    # grants acquisition, and it is in force when it returns.
    assert {:ok, envelope} =
             RecursiveSupervisor.scale_child("sdlc/tool-amended", %{tool_acquisition: true})

    assert envelope.tool_acquisition == true

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1
    assert Agent.get(FakeTools.Counter, & &1) == 1
    assert length(audit_entries(:tool_acquisition, "sdlc/tool-amended")) == 1

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-amended")
  end

  test "a tightening may not smuggle the allowance in (tighten is narrowing-only)" do
    items = [tool_item("tool-6", "magg_echo999_echo", %{"text" => "hi"})]
    _workload = spawn_sdlc("sdlc/tool-tighten", [:tool], false, items)

    s5 = RecursiveSupervisor.whereis("sdlc/tool-tighten", :s5)

    assert {:error, :amendment_refused, :would_widen} =
             Cybernetic.VSM.Recursive.ChildS5.tighten(s5, %{tool_acquisition: true})

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-tighten")
  end

  test "the allowance can never be self-granted: the cohesion frame budgets no tool dimension" do
    items = [tool_item("tool-7", "magg_magg_add_server", %{"name" => "selfish"})]
    _workload = spawn_sdlc("sdlc/tool-self-amend", [:tool], false, items)

    # Pedram-route step 1 integration: the child's own S5
    # may widen inside its cohesion ceiling, but the
    # ceiling's vocabulary (numeric bounds, cohesion
    # kinds) denominates no tool acquisition — the flip
    # is refused as beyond the frame, and the envelope is
    # unchanged.
    assert {:error, :amendment_refused, :exceeds_cohesion_ceiling} =
             RecursiveSupervisor.self_scale_child("sdlc/tool-self-amend", %{
               tool_acquisition: true
             })

    s5 = RecursiveSupervisor.whereis("sdlc/tool-self-amend", :s5)
    refute Cybernetic.VSM.Recursive.ChildS5.metrics(s5).envelope[:tool_acquisition]

    assert :ok = NodeSupervisor.retire_node("sdlc/tool-self-amend")
  end
end
