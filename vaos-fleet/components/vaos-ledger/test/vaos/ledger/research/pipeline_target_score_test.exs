defmodule Vaos.Ledger.Research.PipelineTargetScoreTest do
  use ExUnit.Case

  alias Vaos.Ledger.Research.{Paper, Pipeline}
  alias Vaos.Ledger.Epistemic.Ledger

  setup do
    if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
    path = Path.join(System.tmp_dir!(), "pipeline_ts_#{:rand.uniform(999_999)}.json")
    {:ok, _pid} = Ledger.start_link(path: path)

    on_exit(fn ->
      try do
        if pid = GenServer.whereis(Ledger), do: GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end

      File.rm(path)
    end)

    :ok
  end

  # LLM whose paper has an empty Results section (6 of 7 sections filled).
  defp incomplete_llm do
    fn prompt ->
      cond do
        String.contains?(prompt, "title and abstract") ->
          {:ok, "TITLE: T\n\nABSTRACT: A"}

        String.contains?(prompt, "Write the Results section") ->
          {:ok, ""}

        true ->
          {:ok, "TITLE: T\n\nIDEA: idea\n\nRATIONALE: r"}
      end
    end
  end

  defp complete_llm do
    fn _prompt -> {:ok, "TITLE: T\n\nIDEA: idea\n\nRATIONALE: r"} end
  end

  describe "quality_score/1" do
    test "is 1.0 for a fully populated paper and 0.0 for no paper" do
      full = %Paper{
        title: "t",
        abstract: "a",
        introduction: "i",
        methods: "m",
        results: "r",
        conclusions: "c",
        keywords: "k"
      }

      assert Pipeline.quality_score(%{research: %{paper: full}}) == 1.0
      assert Pipeline.quality_score(%{research: %{paper: nil}}) == 0.0
    end

    test "counts only non-empty sections" do
      partial = %Paper{title: "t", abstract: "a", introduction: "i", methods: "m"}
      score = Pipeline.quality_score(%{research: %{paper: partial}})
      assert score == 4 / 7
    end
  end

  describe "target_score early stop" do
    test "complete paper at target stops after a single pass" do
      {:ok, state} =
        Pipeline.run(
          ledger: Ledger,
          llm_fn: complete_llm(),
          input: "topic",
          max_iterations: 100,
          target_score: 0.8
        )

      assert state.status == :completed
      # one full pass = 4 stage increments
      assert state.iteration == 4
    end

    test "incomplete paper below target does not stop early" do
      {:ok, state} =
        Pipeline.run(
          ledger: Ledger,
          llm_fn: incomplete_llm(),
          input: "topic",
          max_iterations: 8,
          target_score: 0.99
        )

      assert state.status == :completed
      assert state.iteration == 8
    end

    test "incomplete paper stops once its score reaches a lower target" do
      {:ok, state} =
        Pipeline.run(
          ledger: Ledger,
          llm_fn: incomplete_llm(),
          input: "topic",
          max_iterations: 100,
          target_score: 0.5
        )

      assert state.iteration == 4
    end

    test "nil target_score disables the early stop" do
      {:ok, state} =
        Pipeline.run(
          ledger: Ledger,
          llm_fn: complete_llm(),
          input: "topic",
          max_iterations: 8,
          target_score: nil
        )

      assert state.iteration == 8
    end
  end
end
