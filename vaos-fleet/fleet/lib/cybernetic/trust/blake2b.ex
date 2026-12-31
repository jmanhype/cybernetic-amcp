defmodule Cybernetic.Trust.Blake2b do
  @moduledoc """
  BLAKE2b with a 32-byte (256-bit) digest, per RFC 7693.

  This exists for one reason: cross-system identity with
  vaos-kernel. The kernel fingerprints intents with Go's
  `blake2b.Sum256/1`, and OTP's `:crypto` offers only
  BLAKE2b-512 (`:blake2b`) and BLAKE2s-256 (`:blake2s`) —
  neither is BLAKE2b-256, whose digest length is a parameter
  of the algorithm, not a truncation of the 512-bit output.
  A fleet that fingerprinted with either OTP variant would
  mint credentials the kernel's own verifier could never
  reproduce from the same intent.

  Unkeyed, sequential mode only — exactly the kernel's use.
  Correctness is pinned in tests to published empty/`abc`
  vectors, a multi-block vector, and the 2026-12-09 dogfood
  intent fingerprint the Go kernel itself produced.
  """

  import Bitwise

  @mask 0xFFFF_FFFF_FFFF_FFFF
  @digest_bytes 32
  @block_bytes 128

  @iv [
    0x6A09_E667_F3BC_C908,
    0xBB67_AE85_84CA_A73B,
    0x3C6E_F372_FE94_F82B,
    0xA54F_F53A_5F1D_36F1,
    0x510E_527F_ADE6_82D1,
    0x9B05_688C_2B3E_6C1F,
    0x1F83_D9AB_FB41_BD6B,
    0x5BE0_CD19_137E_2179
  ]

  @sigma [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
    [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
    [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
    [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
    [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
    [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
    [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
    [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
    [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3]
  ]

  @doc """
  The 32-byte BLAKE2b-256 digest of `data`.

      iex> Cybernetic.Trust.Blake2b.hash256("") |> Base.encode16(case: :lower)
      "0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8"
  """
  @spec hash256(binary()) :: <<_::256>>
  def hash256(data) when is_binary(data) do
    # Parameter block, sequential unkeyed mode: digest length,
    # key length 0, fanout 1, depth 1 (RFC 7693 §3.2).
    [first | rest] = @iv
    initial = [bxor(first, 0x0101_0000 + @digest_bytes) | rest]

    data
    |> blocks()
    |> Enum.reduce({initial, 0}, fn {block, length, last?}, {state, seen} ->
      counter = seen + length
      {compress(state, block, counter, last?), counter}
    end)
    |> elem(0)
    |> Enum.map_join(fn word -> <<word::little-64>> end)
    |> binary_part(0, @digest_bytes)
  end

  # Split into 128-byte blocks, zero-padding the final one.
  # Empty input is one empty final block; an input whose length
  # is an exact multiple ends on a full final block, never an
  # extra empty one.
  defp blocks(data) do
    case data do
      "" -> [{<<0::size(@block_bytes * 8)>>, 0, true}]
      _nonempty -> split_blocks(data, [])
    end
  end

  defp split_blocks(data, acc) when byte_size(data) <= @block_bytes do
    length = byte_size(data)
    padding = @block_bytes - length
    Enum.reverse([{data <> <<0::size(padding * 8)>>, length, true} | acc])
  end

  defp split_blocks(<<block::binary-size(@block_bytes), rest::binary>>, acc) do
    split_blocks(rest, [{block, @block_bytes, false} | acc])
  end

  defp compress(state, block, counter, last?) do
    words = for <<word::little-64 <- block>>, do: word

    vector =
      (state ++ @iv)
      |> List.update_at(12, &bxor(&1, band(counter, @mask)))
      |> List.update_at(13, &bxor(&1, counter >>> 64))
      |> List.update_at(14, &bxor(&1, if(last?, do: @mask, else: 0)))

    mixed = Enum.reduce(@sigma, vector, fn schedule, v -> round(v, words, schedule) end)

    state
    |> Enum.with_index()
    |> Enum.map(fn {word, i} ->
      word |> bxor(Enum.at(mixed, i)) |> bxor(Enum.at(mixed, i + 8))
    end)
  end

  defp round(v, words, s) do
    message = Enum.map(s, &Enum.at(words, &1))

    v
    |> g(0, 4, 8, 12, Enum.at(message, 0), Enum.at(message, 1))
    |> g(1, 5, 9, 13, Enum.at(message, 2), Enum.at(message, 3))
    |> g(2, 6, 10, 14, Enum.at(message, 4), Enum.at(message, 5))
    |> g(3, 7, 11, 15, Enum.at(message, 6), Enum.at(message, 7))
    |> g(0, 5, 10, 15, Enum.at(message, 8), Enum.at(message, 9))
    |> g(1, 6, 11, 12, Enum.at(message, 10), Enum.at(message, 11))
    |> g(2, 7, 8, 13, Enum.at(message, 12), Enum.at(message, 13))
    |> g(3, 4, 9, 14, Enum.at(message, 14), Enum.at(message, 15))
  end

  defp g(v, a, b, c, d, x, y) do
    a1 = add(Enum.at(v, a), Enum.at(v, b), x)
    d1 = rotr(bxor(Enum.at(v, d), a1), 32)
    c1 = add(Enum.at(v, c), d1, 0)
    b1 = rotr(bxor(Enum.at(v, b), c1), 24)
    a2 = add(a1, b1, y)
    d2 = rotr(bxor(d1, a2), 16)
    c2 = add(c1, d2, 0)
    b2 = rotr(bxor(b1, c2), 63)

    v
    |> List.replace_at(a, a2)
    |> List.replace_at(b, b2)
    |> List.replace_at(c, c2)
    |> List.replace_at(d, d2)
  end

  defp add(x, y, z), do: band(x + y + z, @mask)

  defp rotr(word, bits), do: band(word >>> bits ||| word <<< (64 - bits), @mask)
end
