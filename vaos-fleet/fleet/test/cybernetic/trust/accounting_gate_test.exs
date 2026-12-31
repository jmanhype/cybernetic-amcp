defmodule Cybernetic.Trust.AccountingGateTest do
  @moduledoc """
  Stream F: real accounting behind the trust loop's budget
  gate, gate state preserved on every outcome, and one
  explicitly-enabled loop run over real accounting + the
  real bundled ledger + a fake kernel transport (kernel
  HTTP verify is the parallel kernel stream).
  """

  use ExUnit.Case, async: false

  alias Cybernetic.Trust.{AccountingGate, Event, Evidence, FakeKernel, Intent, Loop}
  alias Cybernetic.Trust.Ledger.Library
  alias Cybernetic.VSM.Node.{Accounting, Mandate}

  @day "2026-12-10"
  @at "2026-12-10T14:00:00Z"
  @now ~U[2026-12-10 14:00:00Z]
  @budget "sdlc/alpha:2026-12-10"

  defp ledger(overrides \\ %{}) do
    attrs =
      Map.merge(
        %{node_id: "sdlc/alpha", day: @day, at: @at, coder_task_cap: 2, token_ceiling: 1_000},
        overrides
      )

    {:ok, ledger, _record} = AccountingGate.initialize_daily(attrs)
    ledger
  end

  defp request(overrides \\ %{}) do
    Map.merge(%{budget_id: @budget, path: :event, tokens: 100, at: @at}, overrides)
  end

  defp mandate(kind \\ :coder) do
    {:ok, mandate} =
      Mandate.new(%{
        node_id: "owner/repo:#{kind}",
        item_id: 7,
        kind: kind,
        repo: "owner/repo",
        strength: :explicit
      })

    mandate
  end

  defp reserve!(ledger, id, attrs) do
    {:ok, ledger, _record} =
      Accounting.reserve(ledger, Map.merge(request(%{kind: :coder}), Map.put(attrs, :id, id)))

    ledger
  end

  test "within ceiling passes with gate state preserved; kind comes from the mandate" do
    gate = AccountingGate.callback(ledger(), request(%{kind: :reviewer}))
    assert {:ok, state} = gate.(mandate(:coder))
    assert state.known
    assert state.budget_id == @budget
    assert state.coder_task_cap == 2
    assert state.token_ceiling == 1_000
    assert state.day == @day
  end

  test "at coder cap is refused with gate state preserved" do
    ledger =
      ledger(%{coder_task_cap: 1})
      |> reserve!("r1", %{})

    assert {:error, :coder_cap_reached, state} =
             AccountingGate.callback(ledger, request()).(mandate(:coder))

    assert state.coder_tasks_remaining == 0
    # A reviewer mandate is not charged a coder task.
    assert {:ok, _state} = AccountingGate.callback(ledger, request()).(mandate(:reviewer))
  end

  test "exhausted token ceiling is refused with gate state preserved" do
    ledger =
      ledger()
      |> reserve!("r1", %{kind: :reviewer, tokens: 1_000})

    assert {:error, :token_ceiling_reached, state} =
             AccountingGate.callback(ledger, request(%{tokens: 1})).(mandate(:coder))

    assert state.tokens_remaining == 0
  end

  test "unknown balance is unspendable and never fabricated" do
    assert {:error, :unknown_balance, %{known: false, budget_id: @budget}} =
             AccountingGate.callback({:unknown, :not_found}, request()).(mandate())

    assert {:error, :unknown_balance} =
             AccountingGate.install_daily({:unknown, :not_found}, %{
               node_id: "sdlc/alpha",
               day: @day,
               at: @at
             })
  end

  test "explicit daily initialization and next-day install" do
    assert {:ok, ledger, %{type: :budget_installed}} =
             AccountingGate.initialize_daily(%{node_id: "sdlc/alpha", day: @day, at: @at})

    assert {:ok, _ledger, _record} =
             AccountingGate.install_daily(ledger, %{
               node_id: "sdlc/alpha",
               day: "2026-12-11",
               at: "2026-12-11T00:00:00Z"
             })
  end

  test "enabled loop: real accounting + real bundled ledger + fake kernel" do
    name = :"loop_ledger_#{System.unique_integer([:positive])}"

    path =
      Path.join(System.tmp_dir!(), "vaos_loop_#{System.unique_integer([:positive])}.json")

    start_supervised!({Vaos.Ledger.Epistemic.Ledger, path: path, name: name})

    on_exit(fn ->
      for suffix <- ["", ".gen1", ".gen2", ".gen3"], do: File.rm(path <> suffix)
    end)

    {:ok, client} = Library.new(%{server: name})
    {:ok, kernel} = FakeKernel.start_link(now: @now)

    {:ok, intent} =
      Intent.new(%{
        agent_id: "vaos-fleet",
        action: "github.issue.comment",
        resource: "owner/repo",
        parameters: %{"issue" => "7"},
        description: "Post the bounded review finding"
      })

    event = %Event{
      identity: "fleet:v1:owner/repo:issues:7:v1",
      repo: "owner/repo",
      sender: "owner",
      title: "Guard leaks home paths",
      statement: "The marker set lacks /home/.",
      intent: intent,
      mandate: mandate(:coder),
      evidence: [%Evidence{summary: "Probe supported it", direction: :support, strength: 1.0}]
    }

    opts = [
      enabled: true,
      kernel: {FakeKernel, kernel},
      ledger: {Library, client},
      owner: "owner",
      global_stop: false,
      now: @now
    ]

    # Within ceiling: authorized, gate state in result and record.
    assert {:ok, result} =
             Loop.run(
               event,
               Keyword.put(opts, :budget_gate, AccountingGate.callback(ledger(), request()))
             )

    assert result.action_record.status == :authorized_unperformed
    assert result.action_record.promotion == :human_only
    assert result.action_record.auto_merge == false
    assert result.budget_gate_state.budget_id == @budget
    assert result.action_record.budget_gate_state == result.budget_gate_state
    assert [entry] = result.digest.proposes
    assert entry.status == :supported

    # Unknown balance: blocked before the kernel, state preserved.
    {:ok, kernel2} = FakeKernel.start_link(now: @now)

    assert {:blocked, block} =
             Loop.run(
               %{event | title: "Second claim"},
               opts
               |> Keyword.put(:kernel, {FakeKernel, kernel2})
               |> Keyword.put(
                 :budget_gate,
                 AccountingGate.callback({:unknown, :not_found}, request())
               )
             )

    assert block.reason == {:budget_gate, :unknown_balance}
    assert block.budget_gate_state.known == false
    assert FakeKernel.calls(kernel2) == []
  end
end
