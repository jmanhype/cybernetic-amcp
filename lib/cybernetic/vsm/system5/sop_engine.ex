defmodule Cybernetic.VSM.System5.SOPEngine do
  @moduledoc """
  Append-only SOP registry + gated executor (Phase 3, IP-37/§3/§4).

  Data model (ETS, private to this process):
    :sop_store      -> {sop_id, current_version, meta}
    :sop_versions   -> {sop_id, version, sop_map, inserted_at}
    :sop_exec_log   -> {exec_id, sop_id, version, input, result, ts, dry_run, caller}

  ## Lifecycle (the closure, §4 as amended by WC G4)

  An SOP is born `"draft"` — `create/1` forces the status server-side
  and drops any caller-supplied `"status"`. Drafts are inert: they
  execute nothing. The only path to `"approved"` is `promote/2`, which
  refuses unless the SOP is a draft whose *current version* has at
  least one recorded dry-run execution (§6.3's floors, SOP form).
  `update/2` refuses status patches (`{:error, :status_via_promotion}`)
  and step patches on approved SOPs (`{:error, :approved_immutable}`):
  changing an approved procedure means drafting a new SOP and
  promoting it, so what executes is always what was reviewed and
  dry-run. A step edit creates a new version and resets the dry-run
  floor for that SOP.

  ## Execution (§3)

  Only `approved` SOPs execute live; `execute/3` on anything else
  returns `{:error, :not_approved}`. With `dry_run: true`, runners run
  in record-only mode (a `publish` step records its would-be message
  instead of sending) — the SOP shadow analogue, available to drafts.

  Steps run through the bounded runner vocabulary in
  `Cybernetic.VSM.System5.SOPEngine.Runners` (`tag`, `publish`,
  `audit_note`, `sop`, `workflow`). A failed step halts the SOP.
  Every execution — success or failure, live or dry-run — is written
  to the audit log as `:sop_execution` with the step-results digest;
  the ETS exec log is a local cache of the same record.

  Callers identify themselves (`caller:` option): `:operator`,
  `:review_loop`, `:workflow_hook`. (The legacy `:s4_direct` caller is
  gone with the §4 reroute: S4-originated SOPs now arrive only as
  drafts via `Cybernetic.VSM.System5.SOPShim`.)
  """
  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.System5.SOPEngine.Runners

  @telemetry [:cybernetic, :s5, :sop]
  @max_sop_depth 3

  # Public API

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Creates an SOP. The stored status is always `"draft"`; a
  caller-supplied `"status"` key is dropped, never honored (§4).
  """
  def create(attrs), do: GenServer.call(__MODULE__, {:create, attrs})

  @doc """
  Patches an SOP, creating a new version. Refuses status patches and
  step patches on approved SOPs (§4 closure hardening).
  """
  def update(sop_id, patch), do: GenServer.call(__MODULE__, {:update, sop_id, patch})

  def get(sop_id), do: GenServer.call(__MODULE__, {:get, sop_id})

  @doc "Lists the current version of every stored SOP."
  def list, do: GenServer.call(__MODULE__, :list)

  def history(sop_id), do: GenServer.call(__MODULE__, {:history, sop_id})

  @doc """
  The only path to `"approved"` (§6.3 floors, SOP form). Refuses with
  `{:error, :not_found}`, `{:error, :not_draft}`, or
  `{:error, :no_dry_run}` (the current version has no recorded
  dry-run execution). On success a new version carrying
  `"status" => "approved"` becomes current and a `:sop_mode_changed`
  audit entry records the operator and the dry-run exec ids.
  """
  def promote(sop_id, opts \\ []), do: GenServer.call(__MODULE__, {:promote, sop_id, opts})

  @doc """
  Executes an SOP. Options: `caller:` (default `:operator`),
  `dry_run:` (default `false`). Live execution requires the SOP to be
  `"approved"`; anything else returns `{:error, :not_approved}`.
  """
  def execute(sop_id, input, opts \\ []),
    do: GenServer.call(__MODULE__, {:execute, sop_id, input, opts})

  @impl true
  def init(_opts) do
    # P1 Security: ETS tables are private to the SOPEngine process.
    # All access goes through the GenServer API.
    :ets.new(:sop_store, [:named_table, :private, read_concurrency: true])
    :ets.new(:sop_versions, [:named_table, :private, read_concurrency: true])
    :ets.new(:sop_exec_log, [:named_table, :private, read_concurrency: true])
    {:ok, %{}}
  end

  @impl true
  def handle_call({:create, attrs}, _from, state) do
    sop_id = attrs["id"] || generate_id()
    version = 1
    now = System.system_time(:millisecond)
    # §4 closure hardening: status is forced server-side. Approval is
    # never data the submitter supplies.
    stored = Map.put(attrs, "status", "draft")
    :ets.insert(:sop_store, {sop_id, version, Map.drop(stored, ["steps"])})
    :ets.insert(:sop_versions, {sop_id, version, stored, now})
    {:reply, {:ok, %{id: sop_id, version: version}}, state}
  end

  def handle_call({:update, sop_id, patch}, _from, state) do
    cond do
      Map.has_key?(patch, "status") ->
        {:reply, {:error, :status_via_promotion}, state}

      true ->
        case :ets.lookup(:sop_store, sop_id) do
          [{^sop_id, cur, meta}] ->
            current = load_version!(sop_id, cur)

            if Map.has_key?(patch, "steps") and status_of(current) == "approved" do
              {:reply, {:error, :approved_immutable}, state}
            else
              newv = cur + 1
              now = System.system_time(:millisecond)
              merged = Map.merge(current, patch)
              :ets.insert(:sop_versions, {sop_id, newv, merged, now})
              :ets.insert(:sop_store, {sop_id, newv, Map.drop(merged, ["steps"])})

              :telemetry.execute(@telemetry ++ [:create], %{count: 1}, %{
                op: :update,
                id: sop_id
              })

              {:reply, {:ok, %{id: sop_id, version: newv}}, state}
            end

          [] ->
            {:reply, {:error, :not_found}, state}
        end
    end
  end

  def handle_call({:get, sop_id}, _from, state) do
    reply =
      case :ets.lookup(:sop_store, sop_id) do
        [{^sop_id, v, _}] -> {:ok, load_version!(sop_id, v)}
        [] -> {:error, :not_found}
      end

    {:reply, reply, state}
  end

  def handle_call(:list, _from, state) do
    sops =
      :sop_store
      |> :ets.tab2list()
      |> Enum.map(fn {sop_id, v, _meta} -> load_version!(sop_id, v) end)
      |> Enum.sort_by(fn sop -> sop["id"] end)

    {:reply, {:ok, sops}, state}
  end

  def handle_call({:history, sop_id}, _from, state) do
    rows =
      :ets.match_object(:sop_versions, {sop_id, :_, :_, :_})
      |> Enum.sort_by(fn {_, v, _, _} -> v end)

    {:reply, {:ok, rows}, state}
  end

  def handle_call({:promote, sop_id, opts}, _from, state) do
    case :ets.lookup(:sop_store, sop_id) do
      [] ->
        {:reply, {:error, :not_found}, state}

      [{^sop_id, cur, _meta}] ->
        current = load_version!(sop_id, cur)
        dry_run_ids = dry_run_exec_ids(sop_id, cur)

        cond do
          status_of(current) != "draft" ->
            {:reply, {:error, :not_draft}, state}

          dry_run_ids == [] ->
            {:reply, {:error, :no_dry_run}, state}

          true ->
            newv = cur + 1
            now = System.system_time(:millisecond)
            approved = Map.put(current, "status", "approved")
            :ets.insert(:sop_versions, {sop_id, newv, approved, now})
            :ets.insert(:sop_store, {sop_id, newv, Map.drop(approved, ["steps"])})

            Log.record(:sop_mode_changed, %{
              sop_id: sop_id,
              from_version: cur,
              to_version: newv,
              from_status: "draft",
              to_status: "approved",
              operator: opts |> Keyword.get(:operator, :operator) |> to_string(),
              dry_run_exec_ids: dry_run_ids
            })

            :telemetry.execute(@telemetry ++ [:create], %{count: 1}, %{
              op: :promote,
              id: sop_id
            })

            {:reply, {:ok, %{id: sop_id, version: newv, status: "approved"}}, state}
        end
    end
  end

  def handle_call({:execute, sop_id, input, opts}, _from, state) do
    ctx = %{
      caller: Keyword.get(opts, :caller, :operator),
      dry_run: Keyword.get(opts, :dry_run, false),
      depth: 0,
      stack: [sop_id]
    }

    case execute_internal(sop_id, input, ctx) do
      {:ok, %{exec_id: exec_id, result: result}} ->
        {:reply, {:ok, %{exec_id: exec_id, result: result}}, state}

      {:error, reason} = error ->
        if reason not in [:not_found, :not_approved] do
          :telemetry.execute(@telemetry ++ [:error], %{count: 1}, %{
            reason: inspect(reason),
            id: sop_id
          })
        end

        {:reply, error, state}
    end
  end

  # Internal execution path. Runs inside the SOPEngine process (called
  # from handle_call and, recursively, from the `sop` runner) — never
  # through the public API, so nested SOP invocation cannot self-call.
  @doc false
  def execute_internal(sop_id, input, ctx) do
    cond do
      sop_id in tl(ctx.stack) ->
        {:error, {:sop_cycle, sop_id}}

      ctx.depth > @max_sop_depth ->
        {:error, :max_sop_depth}

      true ->
        case :ets.lookup(:sop_store, sop_id) do
          [] ->
            {:error, :not_found}

          [{^sop_id, v, _meta}] ->
            sop = load_version!(sop_id, v)

            if status_of(sop) == "approved" or ctx.dry_run do
              run_and_record(sop_id, v, sop, input, ctx)
            else
              {:error, :not_approved}
            end
        end
    end
  end

  defp run_and_record(sop_id, v, sop, input, ctx) do
    steps = sop["steps"] || []
    exec_id = generate_id()

    {outcome, result, step_results} =
      case Runners.run_steps(steps, input, Map.merge(ctx, %{sop_id: sop_id, version: v})) do
        {:ok, result, step_results} -> {:ok, result, step_results}
        {:error, reason, step_results} -> {{:error, reason}, {:error, reason}, step_results}
      end

    :ets.insert(
      :sop_exec_log,
      {exec_id, sop_id, v, input, result, System.system_time(:millisecond), ctx.dry_run,
       ctx.caller}
    )

    Log.record(:sop_execution, %{
      exec_id: exec_id,
      sop_id: sop_id,
      version: v,
      caller: to_string(ctx.caller),
      dry_run: ctx.dry_run,
      depth: ctx.depth,
      outcome: if(match?({:error, _}, outcome), do: "error", else: "ok"),
      steps: step_results,
      steps_digest: steps_digest(step_results)
    })

    case outcome do
      :ok ->
        :telemetry.execute(@telemetry ++ [:execute], %{count: 1}, %{id: sop_id, version: v})
        {:ok, %{exec_id: exec_id, result: result}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp dry_run_exec_ids(sop_id, version) do
    :sop_exec_log
    |> :ets.match_object({:_, sop_id, version, :_, :_, :_, true, :_})
    |> Enum.map(fn {exec_id, _, _, _, _, _, _, _} -> exec_id end)
  end

  # SOPs stored before the Phase 3 lifecycle carry no status; a missing
  # status is a draft (fail-closed: not approved, cannot execute).
  defp status_of(sop), do: sop["status"] || "draft"

  defp steps_digest(step_results) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary(step_results))
    |> Base.encode16(case: :lower)
  end

  defp load_version!(sop_id, v) do
    case :ets.match_object(:sop_versions, {sop_id, v, :_, :_}) do
      [{^sop_id, ^v, sop, _}] -> sop
      [] -> raise "Version not found: #{sop_id}@#{v}"
    end
  end

  defp generate_id do
    :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
  end
end
