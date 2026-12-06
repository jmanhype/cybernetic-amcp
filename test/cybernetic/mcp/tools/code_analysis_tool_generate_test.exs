defmodule Cybernetic.MCP.Tools.CodeAnalysisToolGenerateTest do
  @moduledoc """
  Producing-S1 build, step 5 (housekeeping): the
  `code_analysis` tool's `generate` operation must be
  what its name says — model-generated code, produced
  through the shipped default brain
  (`Cybernetic.Workloads.SDLC.DefaultLLM`, step 4.5).
  Before this step, `generate` dispatched on a template
  name to four fixed heredocs and returned the literal
  string "# Template not found" as code for anything
  else (RESEARCH-SIX-QUESTIONS Q6: scaffolding wearing a
  generator's label). The fixed templates now live under
  the honestly-named `scaffold` operation; these tests
  pin `generate` to the model path.

  The provider behind DefaultLLM is the scripted
  GenerateProviderDouble, shaped exactly like the real
  OpenAI provider result; no live model is called.
  Application env is global, so this module is not async.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.MCP.Tools.CodeAnalysisTool
  alias Cybernetic.TestSupport.GenerateProviderDouble
  alias Cybernetic.Workloads.SDLC.DefaultLLM

  @test_context %{actor: "test_user"}

  setup do
    Application.put_env(:cybernetic, DefaultLLM, provider: GenerateProviderDouble)

    on_exit(fn ->
      Application.delete_env(:cybernetic, DefaultLLM)
      Application.delete_env(:cybernetic, GenerateProviderDouble)
    end)

    :ok
  end

  test "generate returns the model's reply as the code, labeled generated" do
    model_code = "defmodule Added do\n  def add(a, b), do: a + b\nend"

    {:ok, _} = GenerateProviderDouble.script([GenerateProviderDouble.ok_result(model_code)])

    params = %{
      "request" => "an Elixir module named Added with an add/2 function",
      "language" => "elixir"
    }

    assert {:ok, result} = CodeAnalysisTool.execute("generate", params, @test_context)

    assert result.result.code == model_code
    assert result.result.kind == :generated
    assert result.result.language == "elixir"
    assert result.result.line_count == 3

    assert [prompt] = GenerateProviderDouble.prompts()
    assert prompt =~ "an Elixir module named Added with an add/2 function"
  end

  test "generate threads the caller's context into the prompt" do
    {:ok, _} =
      GenerateProviderDouble.script([
        GenerateProviderDouble.ok_result("defmodule MyCalc do\nend")
      ])

    params = %{
      "request" => "a calculator module",
      "context" => %{"module" => "MyCalc"}
    }

    assert {:ok, result} = CodeAnalysisTool.execute("generate", params, @test_context)
    assert result.result.code == "defmodule MyCalc do\nend"

    assert [prompt] = GenerateProviderDouble.prompts()
    assert prompt =~ "MyCalc"
  end

  test "generate never falls back to a template, even when the request names one" do
    {:ok, _} = GenerateProviderDouble.script([GenerateProviderDouble.ok_result("MODEL OUTPUT")])

    params = %{"request" => "write a genserver for tracking sessions"}

    assert {:ok, result} = CodeAnalysisTool.execute("generate", params, @test_context)
    assert result.result.code == "MODEL OUTPUT"
    assert result.result.kind == :generated
  end

  test "a provider error propagates as the tool's error, never as code" do
    {:ok, _} = GenerateProviderDouble.script([{:error, :service_unavailable}])

    params = %{"request" => "an Elixir module with an add/2 function"}

    assert {:error, :service_unavailable} =
             CodeAnalysisTool.execute("generate", params, @test_context)
  end
end
