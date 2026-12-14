defmodule Cybernetic.VSM.Node.AccountingTest do
  @moduledoc """
  Stream A: the budget authority and its Phase 2 gate
  proof (PROACTIVITY-SPEC §7.3). A category containing
  coder work cannot pass the gate when the balance is
  unknown or exhausted, passes within the ceiling on
  either path against one shared count, restart restore
  preserves spent amounts exactly, and corrupted state
  is refused and unspendable, never silently zeroed.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.VSM.Node.Accounting
  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config

  @server :node_accounting_test
  @day "2026-12-09"
  @at "2026-12-09T21:00:00Z"
  @budget "sdlc/alpha:2026-12-09"

  setup do
    start_supervised!({BeliefSet, [name: @server, node_id: "accounting-test"]})
    :ok
  end

  defp opts, do: [server: @server]

  defp config do
    %Config{
      node_id: "sdlc/alpha",
      parent_id: "root",
      workload: Cybernetic.Workloads.SDLC,
      purpose: "sdlc:alpha"
    }
  end

  defp ledger_with_budget(overrides \\ %{}) do
    attrs =
      Map.merge(
        %{node_id: "sdlc/alpha", day: @day, at: @at, coder_task_cap: 2, token_ceiling: 1_000},
        overrides
      )

    {:ok, ledger, _record} = Accounting.install_budget(Accounting.new(), attrs)
    ledger
  end

  defp coder_request(overrides \\ %{}) do
    Map.merge(
      %{budget_id: @budget, kind: :coder, path: :event, tokens: 100, at: @at},
      overrides
    )
  end

  defp category_request(overrides \\ %{}) do
    Map.merge(
      %{budget_id: @budget, kinds: [:triage, :coder], path: :event, tokens: 100, at: @at},
      overrides
    )
  end

  defp reserve!(ledger, id, overrides \\ %{}) do
    {:ok, ledger, _record} =
      Accounting.reserve(ledger, Map.merge(coder_request(), Map.put(overrides, :id, id)))

    ledger
  end

  describe "budgets as first-class records" do
    test "default posture is 10 coder tasks and 10M tokens per node per day" do
      {:ok, ledger, record} =
        Accounting.install_budget(Accounting.new(), %{
          node_id: "sdlc/alpha",
          day: @day,
          at: @at
        })

      assert record.type == :budget_installed
      assert {:ok, balance} = Accounting.balance(ledger, @budget)
      assert balance.coder_task_cap == 10
      assert balance.token_ceiling == 10_000_000
      assert balance.day == @day
    end

    test "duplicate budget id and duplicate node-and-day are refused" do
      ledger = ledger_with_budget()

      assert {:error, :duplicate_budget} =
               Accounting.install_budget(ledger, %{node_id: "sdlc/alpha", day: @day, at: @at})

      assert {:error, :duplicate_budget} =
               Accounting.install_budget(ledger, %{
                 id: "other-id",
                 node_id: "sdlc/alpha",
                 day: @day,
                 at: @at
               })
    end

    test "an unknown ledger accepts no budget" do
      assert {:error, :unknown_balance} =
               Accounting.install_budget({:unknown, :not_found}, %{
                 node_id: "sdlc/alpha",
                 day: @day,
                 at: @at
               })
    end
  end

  describe "reserve -> meter -> settle" do
    test "metered settlement charges the coder task and the measured tokens" do
      ledger = ledger_with_budget() |> reserve!("r1")
      {:ok, ledger, _} = Accounting.meter(ledger, "r1", %{tokens: 40, at: @at})
      {:ok, ledger, _} = Accounting.meter(ledger, "r1", %{tokens: 25, at: @at})
      {:ok, ledger, record} = Accounting.settle(ledger, "r1", %{at: @at})

      assert record == %{
               seq: 5,
               type: :settled,
               at: @at,
               budget_id: @budget,
               reservation_id: "r1",
               coder_tasks: 1,
               tokens: 65
             }

      assert {:ok, balance} = Accounting.balance(ledger, @budget)
      assert balance.coder_tasks_spent == 1
      assert balance.tokens_spent == 65
      assert balance.coder_tasks_remaining == 1
      assert balance.tokens_remaining == 935

      assert Enum.map(ledger.audit, & &1.type) == [
               :budget_installed,
               :reserved,
               :metered,
               :metered,
               :settled
             ]
    end

    test "unmetered settlement charges the full reservation" do
      ledger = ledger_with_budget() |> reserve!("r1", %{tokens: 300})
      {:ok, ledger, _} = Accounting.settle(ledger, "r1", %{at: @at})
      assert {:ok, %{tokens_spent: 300}} = Accounting.balance(ledger, @budget)
    end

    test "duplicate reservations, over-metering, and double settlement are refused" do
      ledger = ledger_with_budget() |> reserve!("r1")

      assert {:error, :duplicate_reservation} =
               Accounting.reserve(ledger, Map.put(coder_request(), :id, "r1"))

      assert {:error, :exceeds_reservation} =
               Accounting.meter(ledger, "r1", %{tokens: 101, at: @at})

      {:ok, ledger, _} = Accounting.settle(ledger, "r1", %{at: @at})
      assert {:error, :already_settled} = Accounting.settle(ledger, "r1", %{at: @at})
      assert {:error, :already_settled} = Accounting.meter(ledger, "r1", %{tokens: 1, at: @at})

      assert {:error, :duplicate_reservation} =
               Accounting.reserve(ledger, Map.put(coder_request(), :id, "r1"))
    end

    test "caller fields cannot zero the coder count or the token request" do
      ledger = ledger_with_budget()

      {:ok, ledger, record} =
        Accounting.reserve(
          ledger,
          coder_request() |> Map.put(:id, "r1") |> Map.put(:coder_tasks, 0)
        )

      assert record.coder_tasks == 1

      assert {:error, :invalid_request} =
               Accounting.reserve(ledger, Map.merge(coder_request(%{tokens: 0}), %{id: "r2"}))
    end

    test "yesterday's budget cannot fund today's work" do
      ledger = ledger_with_budget()

      assert {:error, :budget_day_mismatch, _state} =
               Accounting.gate(ledger, coder_request(%{at: "2026-12-10T00:00:01Z"}))
    end
  end

  describe "Phase 2 gate proof (§7.3)" do
    test "a coder category cannot pass when the balance is unknown" do
      for state <- [{:unknown, :not_found}, {:unknown, :corrupted_ledger}, %{}, nil] do
        assert {:error, :unknown_balance, %{known: false}} =
                 Accounting.category_gate(state, category_request())

        refute Accounting.spendable?(state, coder_request())
      end
    end

    test "a coder category passes within the ceiling and the state is recordable" do
      ledger = ledger_with_budget()

      assert {:ok, gate_state} = Accounting.category_gate(ledger, category_request())
      assert gate_state.known
      assert gate_state.coder_task_cap == 2
      assert gate_state.coder_tasks_remaining == 2
      assert gate_state.token_ceiling == 1_000
      assert gate_state.day == @day
    end

    test "event and backstop draw on one count: the cap closes both paths" do
      ledger =
        ledger_with_budget()
        |> reserve!("event-1", %{path: :event})
        |> reserve!("backstop-1", %{path: :backstop})

      for path <- [:event, :backstop] do
        assert {:error, :coder_cap_reached, %{coder_tasks_remaining: 0}} =
                 Accounting.category_gate(ledger, category_request(%{path: path}))

        assert {:error, :coder_cap_reached} =
                 Accounting.reserve(
                   ledger,
                   Map.merge(coder_request(%{path: path}), %{id: "one-too-many"})
                 )
      end
    end

    test "an exhausted token ceiling closes the gate even with coder tasks left" do
      ledger = ledger_with_budget() |> reserve!("r1", %{tokens: 1_000})

      assert {:error, :token_ceiling_reached, %{tokens_remaining: 0}} =
               Accounting.category_gate(ledger, category_request(%{tokens: 1}))

      assert {:error, :invalid_request, _state} =
               Accounting.category_gate(ledger, category_request(%{tokens: 0}))
    end

    test "non-coder work spends tokens but not the coder count" do
      ledger = ledger_with_budget() |> reserve!("t1", %{kind: :triage, tokens: 900})

      assert {:ok, %{coder_tasks_remaining: 2, tokens_remaining: 100}} =
               Accounting.balance(ledger, @budget)

      assert {:error, :token_ceiling_reached, _state} =
               Accounting.category_gate(ledger, category_request(%{tokens: 101}))
    end

    test "a missing budget is refused, never treated as full ceilings" do
      assert {:error, :unknown_budget, _state} =
               Accounting.category_gate(Accounting.new(), category_request())
    end
  end

  describe "persistence: exact-or-refused, unknown is unspendable" do
    test "restart restore preserves spent and reserved amounts exactly" do
      ledger = ledger_with_budget() |> reserve!("r1", %{tokens: 300})
      {:ok, ledger, _} = Accounting.meter(ledger, "r1", %{tokens: 123, at: @at})
      {:ok, ledger, _} = Accounting.settle(ledger, "r1", %{at: @at})
      ledger = reserve!(ledger, "r2", %{path: :backstop, tokens: 200})

      assert :ok = Accounting.persist(config(), ledger, opts())
      restored = Accounting.restore(config(), opts())

      assert restored == ledger

      assert {:ok, balance} = Accounting.balance(restored, @budget)
      assert balance.coder_tasks_spent == 1
      assert balance.tokens_spent == 123
      assert balance.coder_tasks_reserved == 1
      assert balance.tokens_reserved == 200

      assert {:error, :coder_cap_reached, _state} =
               Accounting.category_gate(restored, category_request())
    end

    test "a missing belief restores unknown, not zeroed" do
      assert {:unknown, :not_found} = Accounting.restore(config(), opts())
    end

    test "corrupted or incomplete state is refused and unspendable" do
      ledger = ledger_with_budget() |> reserve!("r1", %{tokens: 300})
      {:ok, ledger, _} = Accounting.settle(ledger, "r1", %{at: @at})

      corrupted = [
        "garbage",
        %{},
        Map.delete(ledger, :audit),
        put_in(ledger, [:budgets, @budget, :tokens_spent], 0),
        put_in(ledger, [:budgets, @budget, :coder_tasks_spent], 0),
        put_in(ledger, [:budgets, @budget, :coder_task_cap], 99),
        %{ledger | audit: []},
        %{ledger | audit: tl(ledger.audit)},
        put_in(ledger, [:reservations, "r1", :coder_tasks], 0),
        Map.put(ledger, :extra, true)
      ]

      for value <- corrupted do
        assert :ok = Beliefs.put(config(), Accounting.belief_key(), value, opts())
        assert {:unknown, :corrupted_ledger} = state = Accounting.restore(config(), opts())

        assert {:error, :unknown_balance, %{known: false}} =
                 Accounting.category_gate(state, category_request())

        assert {:error, :unknown_balance} =
                 Accounting.reserve(state, Map.put(coder_request(), :id, "r2"))

        assert {:error, :unknown_balance} = Accounting.balance(state, @budget)
        assert {:error, :unknown_balance} = Accounting.persist(config(), state, opts())
      end
    end

    test "the ledger lives under the accounting: prefix in the node namespace" do
      assert :ok = Accounting.persist(config(), ledger_with_budget(), opts())

      assert {:ok, %{value: %{version: 1}}} =
               BeliefSet.get("sdlc/alpha:accounting:ledger", server: @server)
    end
  end
end
