defmodule Cybernetic.Security.Crypto do
  @moduledoc """
  Cryptographic utilities for the Cybernetic framework.

  Provides secure hashing, encryption, and key management.
  """

  @doc """
  Generate a secure random key
  """
  def generate_key(bytes \\ 32) do
    :crypto.strong_rand_bytes(bytes)
  end

  @doc """
  Hash data using SHA256
  """
  def hash(data) do
    :crypto.hash(:sha256, data)
  end

  @doc """
  HMAC signing
  """
  def sign(data, key) do
    :crypto.mac(:hmac, :sha256, key, data)
  end

  @doc """
  Verify HMAC signature
  """
  def verify_signature(data, signature, key) do
    expected = sign(data, key)
    :crypto.hash_equals(expected, signature)
  end

  @doc """
  Compare two binaries in constant time.

  Both inputs are SHA-256 hashed first, so the digests compared with
  `:crypto.hash_equals/2` are always exactly 32 bytes: the comparison
  leaks neither content nor length through timing.
  """
  @spec secure_compare(binary(), binary()) :: boolean()
  def secure_compare(a, b) when is_binary(a) and is_binary(b) do
    :crypto.hash_equals(hash(a), hash(b))
  end
end
