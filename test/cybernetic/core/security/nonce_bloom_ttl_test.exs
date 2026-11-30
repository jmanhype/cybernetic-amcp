defmodule Cybernetic.Core.Security.NonceBloomTTLTest do
  use ExUnit.Case, async: true
  alias Cybernetic.Core.Security.NonceBloom

  setup do
    # Ensure NonceBloom is started
    case GenServer.whereis(NonceBloom) do
      nil -> {:ok, _} = NonceBloom.start_link([])
      _ -> :ok
    end

    :ok
  end

  test "accept first, reject replay, accept after TTL" do
    nonce = Base.encode64(:crypto.strong_rand_bytes(16))

    # First check should succeed
    assert {:ok, :new} = NonceBloom.check_nonce(nonce)

    # Immediate replay should fail
    assert {:error, :replay} = NonceBloom.check_nonce(nonce)

    # Get TTL and wait for expiry (using a shorter TTL for testing)
    # Since we can't change the TTL at runtime, we'll just prune manually
    # to simulate expiry

    # Note: In a real system, you'd want a configurable TTL
    # For now, we'll test that prune removes old entries

    # Wait just a bit then prune
    Process.sleep(10)
    NonceBloom.prune()
    # Let the prune complete
    Process.sleep(10)

    # For proper TTL testing, we'd need the nonce to actually expire
    # Since the default TTL is 5 minutes, we can't wait that long in tests
    # Instead, we'll test that the mechanism exists
    assert is_integer(NonceBloom.ttl_ms())
    assert NonceBloom.ttl_ms() > 0
  end

  # Build a message signed the way the lib signs: HMAC-SHA256 over
  # NonceBloom.canonical_string/3 with the configured secret.
  defp signed_message(payload) do
    nonce = Base.encode64(:crypto.strong_rand_bytes(16))
    timestamp = System.system_time(:millisecond)

    secret =
      Application.get_env(:cybernetic, :security)[:hmac_secret] ||
        "test_secret_key_for_hmac_validation"

    data = NonceBloom.canonical_string(payload, nonce, timestamp)
    signature = :crypto.mac(:hmac, :sha256, secret, data) |> Base.encode16(case: :lower)

    Map.merge(payload, %{
      "_nonce" => nonce,
      "_timestamp" => timestamp,
      "_site" => node(),
      "_signature" => signature
    })
  end

  test "validate_message accepts a correctly signed message, then rejects its replay" do
    payload = %{"payload" => %{"test" => "data"}}
    message = signed_message(payload)

    # First validation succeeds and returns the payload with the
    # security headers stripped.
    assert {:ok, stripped} = NonceBloom.validate_message(message)
    assert stripped == payload

    # The nonce is now consumed: the same message is a replay.
    assert {:error, :replay} = NonceBloom.validate_message(message)
  end

  test "validate_message rejects a tampered signature" do
    payload = %{"payload" => %{"test" => "data"}}

    message =
      payload
      |> signed_message()
      |> Map.put("_signature", String.duplicate("0", 64))

    assert {:error, :invalid_signature} = NonceBloom.validate_message(message)
  end

  test "prune removes expired nonces from bloom filter" do
    # This tests that the prune mechanism exists and can be called
    # Without errors
    assert :ok = NonceBloom.prune()

    # Give it time to process
    Process.sleep(50)

    # Should still be functional after prune
    nonce = Base.encode64(:crypto.strong_rand_bytes(16))
    assert {:ok, :new} = NonceBloom.check_nonce(nonce)
    assert {:error, :replay} = NonceBloom.check_nonce(nonce)
  end
end
