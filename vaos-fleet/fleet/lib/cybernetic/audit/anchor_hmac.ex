defmodule Cybernetic.Audit.AnchorHmac do
  @moduledoc """
  HMAC authenticity for off-host audit anchors (UNI-wgkq prep leg).

  `Cybernetic.Audit.Log.current_anchor/1` emits a deterministic
  digest line `vaos-fleet-audit-anchor:v1:<seq>:<hash>`. A digest
  proves integrity against an operator-held copy, not authenticity:
  anyone can recompute it. This module adds the missing leg — an
  HMAC-SHA256 over the exact anchor line, keyed by an operator-held
  keyring with an explicit lifecycle:

    * `:active`  — may sign and verify. Exactly one at a time.
    * `:retired` — verify-only (rotation overlap: anchors signed
      before rotation keep verifying; nothing new signs with it).
    * `:revoked` — verifies nothing, ever. Revocation is terminal
      in this representation; a compromised key must not quietly
      come back by flipping a status field the verifier trusts.

  Keys carry optional `not_before` / `not_after` unix-second
  windows; signing or verifying outside the window fails closed.

  This module never generates, loads, stores, or logs key material.
  Where keys live (file, KMS, hardware) and who holds them is the
  external key-lifecycle decision (Jay/host); callers pass the
  keyring in. Errors name a reason atom and key id only — never
  key bytes, never the MAC input beyond the public anchor line.

  Trusted-boundary note: revocation is terminal only within a
  keyring value. A caller that supplies a stale pre-revocation
  keyring restores verification, so the host must persist the
  keyring monotonically (append-only store, epoch check, or KMS
  state) — that persistence/rollback-rejection path is host work,
  not something this pure module can enforce.
  """

  alias Cybernetic.Audit.Log

  defmodule KeyEntry do
    @moduledoc "Keyring entry; key bytes are redacted from Inspect."
    @derive {Inspect, except: [:key]}
    defstruct [:key_id, :key, :status, :not_before, :not_after]
  end

  @min_key_bytes 32
  @statuses [:active, :retired, :revoked]

  @type key_entry :: %{
          required(:key_id) => String.t(),
          required(:key) => binary(),
          required(:status) => :active | :retired | :revoked,
          optional(:not_before) => integer() | nil,
          optional(:not_after) => integer() | nil
        }

  @type keyring :: [key_entry()]

  @doc """
  Validate a keyring's shape: unique non-empty key ids, keys of at
  least #{@min_key_bytes} bytes, known statuses, sane windows, and
  at most one `:active` key. Returns `:ok` or `{:error, reason}`.
  """
  @spec validate_keyring(term()) :: :ok | {:error, atom()}
  def validate_keyring(keyring) when is_list(keyring) do
    with :ok <- validate_entries(keyring),
         :ok <- validate_unique_ids(keyring),
         :ok <- validate_single_active(keyring) do
      :ok
    end
  end

  def validate_keyring(_other), do: {:error, :keyring_not_a_list}

  defp validate_entries(keyring) do
    Enum.reduce_while(keyring, :ok, fn entry, :ok ->
      case validate_entry(entry) do
        :ok -> {:cont, :ok}
        {:error, _} = err -> {:halt, err}
      end
    end)
  end

  defp validate_entry(%{key_id: id, key: key, status: status} = entry)
       when is_binary(id) and is_binary(key) and status in @statuses do
    cond do
      not Regex.match?(~r/\A[A-Za-z0-9._-]{1,128}\z/, id) ->
        {:error, :invalid_key_entry}

      byte_size(key) < @min_key_bytes ->
        {:error, :key_too_short}

      not valid_window?(entry) ->
        {:error, :invalid_key_window}

      true ->
        :ok
    end
  end

  defp validate_entry(_other), do: {:error, :invalid_key_entry}

  defp valid_window?(entry) do
    nb = Map.get(entry, :not_before)
    na = Map.get(entry, :not_after)

    (is_nil(nb) or is_integer(nb)) and (is_nil(na) or is_integer(na)) and
      (is_nil(nb) or is_nil(na) or nb <= na)
  end

  defp validate_unique_ids(keyring) do
    ids = Enum.map(keyring, & &1.key_id)
    if length(ids) == length(Enum.uniq(ids)), do: :ok, else: {:error, :duplicate_key_id}
  end

  defp validate_single_active(keyring) do
    if Enum.count(keyring, &(&1.status == :active)) <= 1,
      do: :ok,
      else: {:error, :multiple_active_keys}
  end

  @doc """
  Sign an anchor line with the single active, in-window key.
  Returns `{:ok, %{key_id, alg, mac}}` (mac lowercase hex) or
  `{:error, reason}`. A malformed anchor line is refused, so a MAC
  can never be minted over arbitrary text through this surface.
  """
  @spec sign(keyring(), term(), integer()) :: {:ok, map()} | {:error, atom()}
  def sign(keyring, anchor_line, now) when is_integer(now) do
    with :ok <- validate_keyring(keyring),
         {:ok, _anchor} <- parse(anchor_line),
         {:ok, entry} <- active_entry(keyring, now) do
      {:ok,
       %{
         key_id: entry.key_id,
         alg: "hmac-sha256",
         mac: mac_hex(entry.key, anchor_line)
       }}
    end
  end

  def sign(_keyring, _anchor_line, _now), do: {:error, :invalid_args}

  @doc """
  Verify a MAC over an anchor line. The named key must exist, not
  be revoked, and be in-window at `now`; retired keys verify.
  Comparison is constant-time. Any defect fails closed with a
  reason atom; the key and expected MAC are never returned.
  """
  @spec verify(keyring(), term(), term(), integer()) :: :ok | {:error, atom()}
  def verify(keyring, anchor_line, %{key_id: key_id, mac: mac, alg: "hmac-sha256"}, now)
      when is_binary(key_id) and is_binary(mac) and is_integer(now) do
    with :ok <- validate_keyring(keyring),
         {:ok, _anchor} <- parse(anchor_line),
         {:ok, entry} <- fetch_entry(keyring, key_id),
         :ok <- check_usable(entry, now),
         :ok <- check_mac(entry, anchor_line, mac) do
      :ok
    end
  end

  def verify(_keyring, _anchor_line, _proof, _now), do: {:error, :malformed_proof}

  @doc """
  Rotate: retire the current active key (if any) and install
  `new_entry` as active. The new key id must be fresh — reusing an
  id would make old proofs ambiguous. Pure function; persisting
  the new keyring is the caller's (host's) job.
  """
  @spec rotate(keyring(), key_entry()) :: {:ok, keyring()} | {:error, atom()}
  def rotate(keyring, %{key_id: new_id} = new_entry) do
    cond do
      validate_keyring(keyring) != :ok ->
        validate_keyring(keyring)

      Enum.any?(keyring, &(&1.key_id == new_id)) ->
        {:error, :duplicate_key_id}

      true ->
        rotated =
          Enum.map(keyring, fn
            %{status: :active} = entry -> %{entry | status: :retired}
            entry -> entry
          end) ++ [%{new_entry | status: :active}]

        case validate_keyring(rotated) do
          :ok -> {:ok, rotated}
          err -> err
        end
    end
  end

  def rotate(_keyring, _new_entry), do: {:error, :invalid_key_entry}

  @doc """
  Revoke a key by id. Terminal: there is deliberately no un-revoke.
  Unknown id fails closed rather than silently succeeding.
  """
  @spec revoke(keyring(), term()) :: {:ok, keyring()} | {:error, atom()}
  def revoke(keyring, key_id) when is_binary(key_id) do
    with :ok <- validate_keyring(keyring),
         {:ok, _entry} <- fetch_entry(keyring, key_id) do
      {:ok,
       Enum.map(keyring, fn
         %{key_id: ^key_id} = entry -> %{entry | status: :revoked}
         entry -> entry
       end)}
    end
  end

  def revoke(_keyring, _key_id), do: {:error, :unknown_key_id}

  defp parse(anchor_line) do
    case Log.parse_anchor(anchor_line) do
      {:ok, anchor} -> {:ok, anchor}
      {:error, _detail} -> {:error, :malformed_anchor}
    end
  end

  defp active_entry(keyring, now) do
    case Enum.filter(keyring, &(&1.status == :active)) do
      [entry] ->
        case check_window(entry, now) do
          :ok -> {:ok, entry}
          err -> err
        end

      [] ->
        {:error, :no_active_key}
    end
  end

  defp fetch_entry(keyring, key_id) do
    case Enum.find(keyring, &(&1.key_id == key_id)) do
      nil -> {:error, :unknown_key_id}
      entry -> {:ok, entry}
    end
  end

  defp check_usable(%{status: :revoked}, _now), do: {:error, :key_revoked}
  defp check_usable(entry, now), do: check_window(entry, now)

  defp check_window(entry, now) do
    nb = Map.get(entry, :not_before)
    na = Map.get(entry, :not_after)

    cond do
      is_integer(nb) and now < nb -> {:error, :key_not_yet_valid}
      is_integer(na) and now > na -> {:error, :key_expired}
      true -> :ok
    end
  end

  defp check_mac(entry, anchor_line, mac) do
    expected = mac_hex(entry.key, anchor_line)

    if byte_size(mac) == byte_size(expected) and :crypto.hash_equals(expected, mac) do
      :ok
    else
      {:error, :mac_mismatch}
    end
  end

  defp mac_hex(key, anchor_line) do
    :crypto.mac(:hmac, :sha256, key, anchor_line)
    |> Base.encode16(case: :lower)
  end
end
