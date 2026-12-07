defmodule Cybernetic.VSM.System4.Providers.OpenAIEnvelopeTest do
  @moduledoc """
  Executor fix (2026-12-06): the OpenAI-shaped provider
  honors a PER-CALL envelope from `generate/2` opts —
  `max_tokens` and a GLM `thinking` directive in the
  payload, `recv_timeout` on the wire — while callers
  that pass no opts keep the shipped defaults (4,096
  tokens, 30 s receive wait, no `thinking` key). The
  fleet failure this answers: the SDLC coder's calls
  need ~66 s and room for a whole-file answer, and
  died at the 30 s default, 3 attempts running.
  Hermetic: a one-shot HTTP stub on localhost captures
  the request and can delay its reply past a short
  receive wait.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.TestSupport.EmbeddingsHTTPServer
  alias Cybernetic.VSM.System4.Providers.OpenAI

  @completion_body Jason.encode!(%{
                     "choices" => [
                       %{
                         "message" => %{"content" => "stub reply"},
                         "finish_reason" => "stop"
                       }
                     ],
                     "usage" => %{"prompt_tokens" => 3, "completion_tokens" => 1}
                   })

  setup do
    previous_key = System.get_env("OPENAI_API_KEY")
    System.put_env("OPENAI_API_KEY", "test-key")

    # hackney routes requests through the sandbox's
    # egress proxy from the environment — loopback
    # included — which kills the stub connection before
    # it arrives (the repo's recorded finding; the Req
    # stack avoids hackney for this reason). Pinning
    # hackney's own no-proxy list to `*` for this suite
    # makes it connect to the stub directly. On hosts
    # without a proxy env (CI) this changes nothing.
    previous_no_proxy = Application.get_env(:hackney, :no_proxy)
    Application.put_env(:hackney, :no_proxy, :*)

    on_exit(fn ->
      Application.delete_env(:cybernetic, OpenAI)

      if previous_no_proxy do
        Application.put_env(:hackney, :no_proxy, previous_no_proxy)
      else
        Application.delete_env(:hackney, :no_proxy)
      end

      if previous_key do
        System.put_env("OPENAI_API_KEY", previous_key)
      else
        System.delete_env("OPENAI_API_KEY")
      end
    end)

    :ok
  end

  defp start_stub!(responder) do
    {:ok, pid, base_url} = EmbeddingsHTTPServer.start_link(responder)
    Application.put_env(:cybernetic, OpenAI, base_url: base_url)
    pid
  end

  test "generate/2 sends the caller's max_tokens; no opts keeps the 4096 default" do
    server = start_stub!(fn _request -> {200, @completion_body} end)

    assert {:ok, %{text: "stub reply"}} =
             OpenAI.generate("prompt", max_tokens: 16_384, recv_timeout: 180_000)

    assert {:ok, %{"max_tokens" => 16_384}} =
             Jason.decode(EmbeddingsHTTPServer.last_request(server).body)

    assert {:ok, %{text: "stub reply"}} = OpenAI.generate("prompt")

    assert {:ok, %{"max_tokens" => 4096} = default_body} =
             Jason.decode(EmbeddingsHTTPServer.last_request(server).body)

    # No caller asked for a thinking directive: the key
    # stays out of the payload entirely.
    refute Map.has_key?(default_body, "thinking")
  end

  test "generate/2 merges a caller's thinking directive into the payload" do
    server = start_stub!(fn _request -> {200, @completion_body} end)

    assert {:ok, %{text: "stub reply"}} =
             OpenAI.generate("prompt", thinking: %{"type" => "disabled"})

    assert {:ok, %{"thinking" => %{"type" => "disabled"}}} =
             Jason.decode(EmbeddingsHTTPServer.last_request(server).body)
  end

  test "a short recv_timeout kills a slow reply; a raised one lets it land" do
    slow = fn _request ->
      Process.sleep(600)
      {200, @completion_body}
    end

    server = start_stub!(slow)

    # 100 ms of patience against a 600 ms reply: every
    # attempt times out and the retry wrapper exhausts —
    # the exact `:max_retries_exceeded` the fleet record
    # showed at the old defaults.
    assert {:error, :max_retries_exceeded} = OpenAI.generate("prompt", recv_timeout: 100)
    # The stub serves connections one at a time, so the
    # retried requests are counted as it drains them.
    assert wait_for_count(server, 3)

    # The coder envelope's receive wait (scaled down
    # here to 5 s) lets the same reply land.
    assert {:ok, %{text: "stub reply"}} = OpenAI.generate("prompt", recv_timeout: 5_000)
    assert wait_for_count(server, 4)
  end

  defp wait_for_count(server, expected, attempts_left \\ 50) do
    cond do
      EmbeddingsHTTPServer.request_count(server) >= expected ->
        true

      attempts_left <= 0 ->
        false

      true ->
        Process.sleep(100)
        wait_for_count(server, expected, attempts_left - 1)
    end
  end
end
