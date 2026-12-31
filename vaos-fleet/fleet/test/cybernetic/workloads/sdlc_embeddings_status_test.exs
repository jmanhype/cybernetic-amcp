defmodule Cybernetic.Workloads.SDLCEmbeddingsStatusTest do
  @moduledoc """
  Dogfood gap G4: a fleet run must be able to prove its own
  embeddings leg. The SDLC cycle path records the embeddings
  layer's status (`Cybernetic.Intelligence.Embeddings.status/0`)
  as an `:embeddings_status` audit entry in a cycle with eligible admissions (observe cycles never probe) —
  recording only: the cycle's behavior is unchanged whether
  the layer is up, down, or misconfigured.

  The provider here is the embeddings module seam: a
  deterministic in-test provider module, so the recorded
  status is exact (no network, no Ollama).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Capabilities.PlanBoard
  alias Cybernetic.Goldrush.Engine
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.VSM.Node.Supervisor, as: NodeSupervisor
  alias Cybernetic.Workloads.SDLC
  alias Cybernetic.TestSupport.CycleGate

  @moduletag timeout: 120_000

  defmodule UpProvider do
    @moduledoc "Embeddings provider seam double: always answers a 768-dim vector."
    @spec embed(String.t(), keyword()) :: {:ok, [float()]}
    def embed(_text, _opts), do: {:ok, List.duplicate(0.1, 768)}
  end

  defmodule DownProvider do
    @moduledoc "Embeddings provider seam double: always down."
    @spec embed(String.t(), keyword()) :: {:error, :down}
    def embed(_text, _opts), do: {:error, :down}
  end

  setup do
    previous = CycleGate.snapshot()
    CycleGate.auto!("test/embeddings")
    on_exit(fn -> CycleGate.restore(previous) end)
    :ok
  end

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "sdlc_embeddings_status_#{suffix}")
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

    previous = Application.get_env(:cybernetic, :embeddings)

    on_exit(fn ->
      if previous do
        Application.put_env(:cybernetic, :embeddings, previous)
      else
        Application.delete_env(:cybernetic, :embeddings)
      end
    end)

    :ok
  end

  defp audit_entries(type, node_id) do
    Log.entries_between()
    |> Enum.filter(fn e ->
      e["type"] == Atom.to_string(type) and e["payload"]["node_id"] == node_id
    end)
  end

  defp run_one_cycle(node_id) do
    snapshot = %{
      demand: 1,
      quota_headroom: 0.9,
      items: [CycleGate.hint(%{id: "issue-1", kind: :issue, number: 1, labels: []})]
    }

    config = %Config{
      node_id: node_id,
      parent_id: "root",
      workload: SDLC,
      purpose: "sdlc:#{node_id}",
      target: %{repo: "test/embeddings", feed: fn -> {:ok, snapshot} end}
    }

    assert {:ok, _pid, ^node_id} = NodeSupervisor.spawn_node(CycleGate.enabled(config))
    workload = NodeSupervisor.whereis(node_id, :workload)
    assert is_pid(workload)
    assert {:ok, _report} = SDLC.run_cycle(workload)
    :ok
  end

  test "a cycle records the embeddings status, available when the provider answers" do
    Application.put_env(:cybernetic, :embeddings,
      provider: UpProvider,
      model: "fake-embed",
      dimensions: 768
    )

    assert :ok = run_one_cycle("sdlc/emb-up")

    assert [entry] = audit_entries(:embeddings_status, "sdlc/emb-up")
    payload = entry["payload"]
    assert payload["cycle"] == 1
    assert payload["available"] == true
    assert payload["probe"] == "ok"
    assert payload["model"] == "fake-embed"
    assert payload["dimensions"] == 768
    assert payload["provider"] =~ "UpProvider"

    assert :ok = NodeSupervisor.retire_node("sdlc/emb-up")
  end

  test "a down provider records available: false and the cycle still completes" do
    Application.put_env(:cybernetic, :embeddings, provider: DownProvider, dimensions: 768)

    assert :ok = run_one_cycle("sdlc/emb-down")

    assert [entry] = audit_entries(:embeddings_status, "sdlc/emb-down")
    assert entry["payload"]["available"] == false
    assert entry["payload"]["probe"] =~ "down"

    assert :ok = NodeSupervisor.retire_node("sdlc/emb-down")
  end
end
