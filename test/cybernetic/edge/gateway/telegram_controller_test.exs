defmodule Cybernetic.Edge.Gateway.TelegramControllerTest do
  @moduledoc """
  Tests for TelegramController webhook secret verification (Q-39).

  With a non-placeholder secret configured, the verification branch
  applies even under the `:test` environment: the presented
  `x-telegram-bot-api-secret-token` header is compared against the
  configured secret via `Cybernetic.Security.Crypto.secure_compare/2`
  (hash-then-compare), and exactly one header must be present.
  """
  use ExUnit.Case, async: false

  import Plug.Test

  alias Cybernetic.Edge.Gateway.TelegramController
  alias Cybernetic.Security.Crypto

  @secret "test-only-webhook-secret"
  @header "x-telegram-bot-api-secret-token"

  setup do
    previous = Application.get_env(:cybernetic, :telegram)
    Application.put_env(:cybernetic, :telegram, webhook_secret: @secret)

    on_exit(fn ->
      if is_nil(previous) do
        Application.delete_env(:cybernetic, :telegram)
      else
        Application.put_env(:cybernetic, :telegram, previous)
      end
    end)

    :ok
  end

  describe "Crypto.secure_compare/2" do
    test "equal secrets compare true" do
      assert Crypto.secure_compare(@secret, @secret)
      assert Crypto.secure_compare("", "")
    end

    test "unequal secrets of the same length compare false" do
      refute Crypto.secure_compare("test-only-webhook-secreX", @secret)
    end

    test "length-mismatched secrets compare false" do
      refute Crypto.secure_compare("short", @secret)
      refute Crypto.secure_compare(@secret <> "-with-a-long-suffix", @secret)
      refute Crypto.secure_compare("", @secret)
    end
  end

  describe "webhook/2 secret verification" do
    test "correct secret header passes verification" do
      conn = webhook_conn([{@header, @secret}])

      assert conn.status == 200
      assert Jason.decode!(conn.resp_body) == %{"ok" => true}
    end

    test "wrong secret header is rejected with 401" do
      conn = webhook_conn([{@header, "test-only-webhook-secreX"}])

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body) == %{"error" => "invalid_secret"}
    end

    test "length-mismatched secret header is rejected with 401" do
      conn = webhook_conn([{@header, "short"}])

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body) == %{"error" => "invalid_secret"}
    end

    test "missing secret header is rejected with 401" do
      conn = webhook_conn([])

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body) == %{"error" => "invalid_secret"}
    end

    test "duplicated secret header is rejected with 401" do
      conn = webhook_conn([{@header, @secret}, {@header, @secret}])

      assert conn.status == 401
      assert Jason.decode!(conn.resp_body) == %{"error" => "invalid_secret"}
    end
  end

  defp webhook_conn(headers) do
    conn =
      conn(:post, "/telegram/webhook")
      |> Map.put(:req_headers, headers)

    TelegramController.webhook(conn, %{"update_id" => 123_456})
  end
end
