defmodule Cybernetic.Workloads.SDLC.OTELSpansTest do
  @moduledoc """
  Track F, part 2: the SDLC cycle path is spanned —
  `sdlc.cycle` over a whole work cycle, `sdlc.settle`
  over the ChildS3 settlement, `sdlc.worker` over each
  admitted worker run, and `sdlc.gates` over the 5-gate
  evaluation of a coder candidate.

  Same harness pattern as OTELWithSpanTest: the test
  env configures the OTel SDK with `traces_exporter:
  :none`, so this module temporarily reconfigures the
  SDK with a pid exporter to a collector process,
  restarts :opentelemetry, and restores the stock
  config on exit. Assertions are on captured span
  records — the tracer is never mocked.
  """
  use ExUnit.Case, async: false

  require Record

  Record.defrecord(:span, Record.extract(:span, from_lib: "opentelemetry/include/otel_span.hrl"))

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 120_000

  defmodule Collector do
    @moduledoc false
    use GenServer

    def start_link(_arg), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)
    def spans, do: GenServer.call(__MODULE__, :spans)
    def clear, do: GenServer.call(__MODULE__, :clear)

    @impl true
    def init(state), do: {:ok, state}

    @impl true
    def handle_call(:spans, _from, state), do: {:reply, Enum.reverse(state), state}
    def handle_call(:clear, _from, _state), do: {:reply, :ok, []}

    @impl true
    def handle_info({:span, span}, state), do: {:noreply, [span | state]}
    def handle_info(_other, state), do: {:noreply, state}
  end

  setup_all do
    {:ok, collector} = Collector.start_link([])

    Application.put_env(:opentelemetry, :traces_exporter, {:otel_exporter_pid, collector})

    Application.put_env(:opentelemetry, :processors, [
      {:otel_batch_processor, %{scheduled_delay_ms: 50}}
    ])

    restart_opentelemetry()

    on_exit(fn ->
      Application.put_env(:opentelemetry, :traces_exporter, :none)
      Application.delete_env(:opentelemetry, :processors)
      restart_opentelemetry()
      if Process.alive?(collector), do: GenServer.stop(collector)
    end)

    :ok
  end

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/sandbox")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    Collector.clear()

    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_otel_test_#{suffix}")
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

    start_supervised!(Cybernetic.VSM.Recursive.Supervisor)
    start_supervised!(PlanBoard)
    start_supervised!(Engine)
    start_supervised!({Cybernetic.Intelligence.CRDT.BeliefSet, node_id: "otel-test"})
    :ok
  end

  defp restart_opentelemetry do
    case Application.stop(:opentelemetry) do
      :ok -> :ok
      {:error, _} -> :ok
    end

    {:ok, _apps} = Application.ensure_all_started(:opentelemetry)
    :ok
  end

  defp spawn_sdlc(node_id, worker_kinds, feed_items, target_extra) do
    snapshot = %{
      demand: length(feed_items),
      quota_headroom: 0.9,
      items: CycleGate.hints(feed_items)
    }

    target =
      Map.merge(
        %{repo: "test/sandbox", feed: fn -> {:ok, snapshot} end},
        target_extra
      )

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      worker_kinds: worker_kinds,
      target: target
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    NodeSupervisor.whereis(node_id, :workload)
  end

  test "a triage cycle emits sdlc.cycle, sdlc.settle and sdlc.worker spans" do
    items = [%{id: "issue-1", kind: :issue, number: 1, age_days: 5, labels: ["bug"]}]
    workload = spawn_sdlc("sdlc/otel-triage", [:triage], items, %{})

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    [cycle_span] = wait_for_spans("sdlc.cycle", "sdlc/otel-triage", 1)
    [settle_span] = wait_for_spans("sdlc.settle", "sdlc/otel-triage", 1)
    [worker_span] = wait_for_spans("sdlc.worker", "sdlc/otel-triage", 1)

    # The settlement runs synchronously inside the cycle,
    # in the workload process: same trace, direct parent.
    assert span(settle_span, :trace_id) == span(cycle_span, :trace_id)
    assert span(settle_span, :parent_span_id) == span(cycle_span, :span_id)

    cycle_attrs = attrs_map(span(cycle_span, :attributes))
    assert Map.get(cycle_attrs, "node_id") == "sdlc/otel-triage"

    worker_attrs = attrs_map(span(worker_span, :attributes))
    assert Map.get(worker_attrs, "kind") == "triage"
    assert Map.get(worker_attrs, "item_id") == "issue-1"

    assert :ok = NodeSupervisor.retire_node("sdlc/otel-triage")
  end

  test "a coder cycle emits an sdlc.gates span over the gate evaluation" do
    repo = fixture_repo()
    patch = make_patch(repo, [{"answer.txt", "fixed\n"}])

    executor = fn _mandate, _job ->
      {:ok, %{patch: patch, files_changed: ["answer.txt"], turns: 1, status: :complete}}
    end

    workload =
      spawn_sdlc("sdlc/otel-coder", [:coder], [coder_item()], %{
        executor: executor,
        repo_path: repo,
        runner: &Cybernetic.TestSupport.HostShellRunner.run/2
      })

    assert {:ok, report} = SDLC.run_cycle(workload)
    assert report.admitted == 1

    [gates_span] = wait_for_spans("sdlc.gates", "sdlc/otel-coder", 1)
    gates_attrs = attrs_map(span(gates_span, :attributes))
    assert Map.get(gates_attrs, "node_id") == "sdlc/otel-coder"
    assert Map.get(gates_attrs, "item_id") == "issue-1"

    assert :ok = NodeSupervisor.retire_node("sdlc/otel-coder")
  end

  # -- coder fixture (the SDLCDispatchTest pattern) ----

  defp coder_item do
    %{
      id: "issue-1",
      kind: :issue,
      number: 1,
      age_days: 1,
      labels: ["bug"],
      work: :coder,
      title: "Fix the answer",
      body: "answer.txt must say fixed.",
      reproduction: "grep -q fixed answer.txt",
      acceptance: %{tests: ["true"], commands: ["true"]},
      scope: %{paths: ["answer.txt", "test/"], max_files: nil}
    }
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp fixture_repo do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    repo = Path.join(System.tmp_dir!(), "sdlc_otel_fixture_#{suffix}")
    File.mkdir_p!(Path.join(repo, "lib"))
    File.mkdir_p!(Path.join(repo, "test"))
    File.write!(Path.join(repo, "answer.txt"), "wrong\n")
    File.write!(Path.join(repo, "lib/code.txt"), "original\n")
    File.write!(Path.join(repo, "test/check_test.sh"), "true\n")
    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    repo
  end

  defp make_patch(repo, edits) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    copy = Path.join(System.tmp_dir!(), "sdlc_otel_patch_#{suffix}")
    {:ok, _} = File.cp_r(repo, copy)

    for {path, content} <- edits do
      full = Path.join(copy, path)
      File.mkdir_p!(Path.dirname(full))
      File.write!(full, content)
    end

    git!(copy, ["add", "-A"])
    {patch, 0} = System.cmd("git", ["diff", "--cached"], cd: copy, stderr_to_stdout: true)
    File.rm_rf(copy)
    patch
  end

  # -- span helpers (the OTELWithSpanTest pattern) -----

  # Filtered by node_id as well as name: the collector
  # is shared across this module's tests and the batch
  # processor flushes asynchronously, so a sibling
  # test's spans can land after this test's clear.
  defp wait_for_spans(name, node_id, count, attempts \\ 100) do
    spans =
      Collector.spans()
      |> Enum.filter(fn s ->
        span(s, :name) == name and attrs_map(span(s, :attributes))["node_id"] == node_id
      end)

    cond do
      length(spans) >= count ->
        Enum.take(spans, count)

      attempts <= 0 ->
        flunk("expected #{count} span(s) named #{name}, got: #{inspect(Collector.spans())}")

      true ->
        Process.sleep(20)
        wait_for_spans(name, node_id, count, attempts - 1)
    end
  end

  defp attrs_map(attrs) when is_map(attrs), do: attrs

  defp attrs_map(attrs) when is_tuple(attrs) do
    attrs |> Tuple.to_list() |> Enum.find(&is_map/1) || %{}
  end

  defp attrs_map(_other), do: %{}
end
