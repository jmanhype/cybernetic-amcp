defmodule Cybernetic.Workloads.SDLC.DefaultLLMTest do
  @moduledoc """
  Producing-S1 build, step 4.5: the shipped default brain
  for the SDLC worker kinds. It must be generate-backed —
  the provider's raw `generate/2` operation, whose result
  carries the model's reply under `:text` — because the
  analysis path (`analyze_episode`) forces a JSON payload
  that neither the reviewer's VERDICT line nor the
  coder's FILE-block protocol can survive (step 4's live
  findings). The provider is a scripted double shaped
  exactly like the real OpenAI provider result; no live
  model is called.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.TestSupport.GenerateProviderDouble
  alias Cybernetic.Workloads.SDLC.DefaultLLM

  setup do
    Application.put_env(:cybernetic, DefaultLLM, provider: GenerateProviderDouble)

    on_exit(fn ->
      Application.delete_env(:cybernetic, DefaultLLM)
      Application.delete_env(:cybernetic, GenerateProviderDouble)
    end)

    :ok
  end

  test "returns the provider result's :text, verbatim" do
    {:ok, _} =
      GenerateProviderDouble.script([
        GenerateProviderDouble.ok_result("VERDICT: approve\nRaw reply, not JSON.")
      ])

    assert {:ok, "VERDICT: approve\nRaw reply, not JSON."} =
             DefaultLLM.generate("review this")

    assert GenerateProviderDouble.prompts() == ["review this"]
  end

  test "a provider error propagates as an error, never a masked text" do
    {:ok, _} = GenerateProviderDouble.script([{:error, :service_unavailable}])

    assert {:error, :service_unavailable} = DefaultLLM.generate("review this")
  end

  test "generate/2 passes the caller's opts to the provider untouched" do
    {:ok, _} = GenerateProviderDouble.script([GenerateProviderDouble.ok_result("DONE\n")])

    assert {:ok, "DONE\n"} =
             DefaultLLM.generate("code this", max_tokens: 16_384, recv_timeout: 180_000)

    assert GenerateProviderDouble.call_opts() == [[max_tokens: 16_384, recv_timeout: 180_000]]
  end

  test "generate/1 asks for no envelope: the provider sees empty opts" do
    {:ok, _} = GenerateProviderDouble.script([GenerateProviderDouble.ok_result("DONE\n")])

    assert {:ok, "DONE\n"} = DefaultLLM.generate("review this")
    assert GenerateProviderDouble.call_opts() == [[]]
  end

  test "a result with no :text falls back honestly instead of crashing" do
    {:ok, _} =
      GenerateProviderDouble.script([
        {:ok, %{tokens: %{input: 1, output: 1}, usage: %{}, tool_calls: [], finish_reason: :stop}}
      ])

    assert {:ok, text} = DefaultLLM.generate("review this")
    assert is_binary(text)
  end
end
