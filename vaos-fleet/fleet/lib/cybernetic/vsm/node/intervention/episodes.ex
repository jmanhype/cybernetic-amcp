defmodule Cybernetic.VSM.Node.Intervention.Episodes do
  @moduledoc """
  The persistence seam for the algedonic ladder's
  episodes (episode-restore repair, 2026-12-07).

  The ladder's episodes are the parent fleet's working
  memory: which node stands at which rung, how far its
  cooldown has aged, whether its probe is open, whether
  the probe already failed. Through a reference change that state
  lived only in the ladder process, rebuilt at start by
  replaying the ladder's own audit records — and the
  rebuild silently never happened in the deployment that
  matters: the ladder boots mid-tree, before the audit
  log (which boots at the end of the assembly) and before
  the continuity restore worker (which runs last), so its
  init-time replay read a log that was not running yet
  and found nothing. Every fleet run therefore opened
  with an empty ladder while the ChildS3 holds — re-
  derived at node spawn, when the log IS up — stood on:
  five fresh witness→attenuate→suspend climbs in one day
  in the live record, and holds no episode existed to
  release. This module is the carry that closes the gap,
  on the same Step 5 rails the rest of the continuity
  state rides:

  - **Storage** — one belief in the shared store under
    the fleet namespace (`"fleet:algedonic-episodes"`),
    written by the ladder after every evaluation that
    changed the episode set. The store is what the Step 5
    snapshot (`Cybernetic.VSM.Node.Continuity`) dumps at
    the end of every fleet pass and re-asserts at the
    next boot, so the episodes cross run boundaries
    exactly as the nodes' own bookkeeping does.
  - **Restore** — read back by the ladder at its FIRST
    evaluation, never at init: by then the boot has
    completed, the snapshot has been re-asserted, and
    the audit log is running with its recovered history.
    The persisted map is merged over the init-time replay
    (the persisted word is the ladder's latest — it
    carries the cooldown, absence, and probe counters
    the replay cannot rebuild; the replay fills any node
    the snapshot does not carry).
  - **Exact-or-refused** — `validate/1` accepts only the
    exact stored shape: every episode a map with the
    full field set, the signal one of the ladder's known
    signals, the rung in range, the counters non-negative
    integers, the probe either absent or its exact
    two-field shape. Anything else — a partial map, an
    unknown signal, a corrupt value, a dark store —
    restores as NO episodes. Nothing is fabricated from
    a partial shape and nothing is silently dropped: a
    hold the refused state would have governed is still
    caught by the ladder's bare-hold reconciliation,
    which rebuilds a minimal episode from the record
    itself.

  The stored shape is JSON-safe (the store's values are
  snapshotted and synced as data): string keys, the
  signal as its name, the attenuation outcome — when one
  is carried — with its known atom fields restored on
  decode.
  """

  alias Cybernetic.VSM.Node.Beliefs

  @belief_key "algedonic-episodes"
  @namespace "fleet"

  @signals [:spend_runaway, :loop_unclosed, :gate_stuck, :crash_loop, :memory_loss, :self_stop]
  @signal_names Map.new(@signals, &{Atom.to_string(&1), &1})
  @attenuation_results %{"adopted" => :adopted, "refused" => :refused, "error" => :error}
  @bound_keys %{"workers" => :workers, "rate_limit" => :rate_limit, "memory_mb" => :memory_mb}

  @typedoc """
  One ladder episode, the ladder process's own shape:
  the driving signal, the current rung (0–2 while an
  episode is open — a retire closes its episode in the
  same evaluation), the L1 attenuation outcome carried
  as evidence, the consecutive-absent-evaluations count
  (`clear`), the L2 cooldown count, the open probe
  (`%{opened_seq, window}`) or nil, the failed-probe
  mark, the audit sequence number of the record that
  opened the episode at its current rung (`started_seq`
  — the reconciliation watermark), and the reconciled
  mark: an episode the bare-hold reconciliation created
  travels the cooldown/probe path until its probe
  resolves, even while its signal is absent — the
  ordinary all-clear shortcut is for episodes the
  ladder watched being born.
  """
  @type episode :: %{
          signal: atom(),
          rung: 0..2,
          attenuation: map() | nil,
          clear: non_neg_integer(),
          cooldown: non_neg_integer(),
          probe: %{opened_seq: non_neg_integer(), window: non_neg_integer()} | nil,
          probe_failed: boolean(),
          started_seq: non_neg_integer(),
          reconciled: boolean()
        }

  @type episodes :: %{String.t() => episode()}

  @doc "The belief key the episode map is stored under (inside the fleet namespace)."
  @spec belief_key() :: String.t()
  def belief_key, do: @belief_key

  @doc "The namespace the episode map is stored under."
  @spec namespace() :: String.t()
  def namespace, do: @namespace

  @doc """
  Restore the persisted episode map from the store.
  Exact-or-refused: a stored value that does not match
  the episode shape exactly — every node, every field —
  restores as the empty map, as does a missing belief
  or a dark store.
  """
  @spec restore() :: episodes()
  def restore do
    case Beliefs.read_ns(@namespace, @belief_key) do
      {:ok, value} ->
        case validate(value) do
          {:ok, episodes} -> episodes
          :error -> %{}
        end

      {:error, _reason} ->
        %{}
    end
  end

  @doc """
  Persist the episode map through the belief seam.
  Best-effort, like every belief write: the seam's
  answer is returned and the caller ignores failure —
  the audit log remains the record, and the bare-hold
  reconciliation accounts for anything a lost write
  kept from landing.
  """
  @spec persist(episodes()) :: :ok | {:error, term()}
  def persist(episodes) when is_map(episodes) do
    Beliefs.put_ns(@namespace, @belief_key, encode(episodes))
  end

  @doc """
  The restore discipline, pure: `{:ok, episodes}` when
  `value` is exactly a stored episode map — binary node
  ids to episode maps with the full field set, a known
  signal name, an in-range rung, non-negative integer
  counters, an exact probe shape or none — and `:error`
  for anything else.
  """
  @spec validate(term()) :: {:ok, episodes()} | :error
  def validate(value) when is_map(value) do
    if Enum.all?(value, &valid_entry?/1) do
      {:ok, Map.new(value, fn {node_id, stored} -> {node_id, decode_episode(stored)} end)}
    else
      :error
    end
  end

  def validate(_value), do: :error

  # ------------------------------------------------------------------
  # Shape — the stored form, field by field
  # ------------------------------------------------------------------

  defp valid_entry?({node_id, stored}) when is_binary(node_id) and is_map(stored) do
    valid_episode?(stored)
  end

  defp valid_entry?(_other), do: false

  defp valid_episode?(stored) do
    exact_keys?(stored) and valid_scalars?(stored) and
      valid_probe?(stored["probe"]) and valid_attenuation?(stored["attenuation"])
  end

  defp exact_keys?(stored) do
    Enum.sort(Map.keys(stored)) ==
      ~w(attenuation clear cooldown probe probe_failed reconciled rung signal started_seq)
  end

  defp valid_scalars?(stored) do
    Map.has_key?(@signal_names, stored["signal"]) and
      is_integer(stored["rung"]) and stored["rung"] in 0..2 and
      non_neg_int?(stored["clear"]) and non_neg_int?(stored["cooldown"]) and
      non_neg_int?(stored["started_seq"]) and is_boolean(stored["probe_failed"]) and
      is_boolean(stored["reconciled"])
  end

  defp valid_probe?(nil), do: true

  defp valid_probe?(probe) when is_map(probe) do
    Enum.sort(Map.keys(probe)) == ~w(opened_seq window) and
      non_neg_int?(probe["opened_seq"]) and non_neg_int?(probe["window"])
  end

  defp valid_probe?(_other), do: false

  defp valid_attenuation?(nil), do: true

  defp valid_attenuation?(attenuation) when is_map(attenuation) do
    Map.has_key?(@attenuation_results, attenuation["result"]) and
      valid_bounds?(attenuation["bounds"]) and valid_reason?(attenuation["reason"])
  end

  defp valid_attenuation?(_other), do: false

  defp valid_bounds?(nil), do: true

  defp valid_bounds?(bounds) when is_map(bounds) do
    Enum.all?(bounds, fn {key, value} ->
      Map.has_key?(@bound_keys, key) and is_integer(value) and value >= 0
    end)
  end

  defp valid_bounds?(_other), do: false

  defp valid_reason?(nil), do: true
  defp valid_reason?(reason) when is_binary(reason), do: true
  defp valid_reason?(_other), do: false

  defp non_neg_int?(value), do: is_integer(value) and value >= 0

  # ------------------------------------------------------------------
  # Encode / decode — the JSON-safe stored form
  # ------------------------------------------------------------------

  defp encode(episodes) do
    Map.new(episodes, fn {node_id, episode} -> {node_id, encode_episode(episode)} end)
  end

  defp encode_episode(episode) do
    %{
      "signal" => Atom.to_string(episode.signal),
      "rung" => episode.rung,
      "attenuation" => encode_attenuation(episode.attenuation),
      "clear" => episode.clear,
      "cooldown" => episode.cooldown,
      "probe" => encode_probe(episode.probe),
      "probe_failed" => episode.probe_failed,
      "started_seq" => episode.started_seq,
      "reconciled" => episode.reconciled
    }
  end

  defp encode_probe(nil), do: nil

  defp encode_probe(%{opened_seq: opened_seq, window: window}) do
    %{"opened_seq" => opened_seq, "window" => window}
  end

  defp encode_attenuation(nil), do: nil

  defp encode_attenuation(attenuation) do
    encoded = %{"result" => Atom.to_string(attenuation.result)}

    encoded =
      case attenuation do
        %{bounds: bounds} -> Map.put(encoded, "bounds", encode_bounds(bounds))
        _other -> encoded
      end

    case attenuation do
      %{reason: reason} -> Map.put(encoded, "reason", encode_reason(reason))
      _other -> encoded
    end
  end

  defp encode_bounds(bounds) do
    Map.new(bounds, fn {key, value} -> {Atom.to_string(key), value} end)
  end

  defp encode_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp encode_reason(reason) when is_binary(reason), do: reason

  defp decode_episode(stored) do
    %{
      signal: Map.fetch!(@signal_names, stored["signal"]),
      rung: stored["rung"],
      attenuation: decode_attenuation(stored["attenuation"]),
      clear: stored["clear"],
      cooldown: stored["cooldown"],
      probe: decode_probe(stored["probe"]),
      probe_failed: stored["probe_failed"],
      started_seq: stored["started_seq"],
      reconciled: stored["reconciled"]
    }
  end

  defp decode_probe(nil), do: nil

  defp decode_probe(%{"opened_seq" => opened_seq, "window" => window}) do
    %{opened_seq: opened_seq, window: window}
  end

  @doc """
  Decode one attenuation outcome from its stored form
  (the audit record's JSON evidence carries the same
  shape the snapshot stores) into the ladder's internal
  form. The ladder's record replay uses this too: the
  evidence it rebuilds from is the stored form, and
  carrying it raw was the live failure of run
  47975634129 — the first persist after a replay crashed
  the ladder on the string-keyed map, every evaluation,
  all run. An unrecognized result decodes as an error
  outcome rather than raising: the replay must never be
  able to take the ladder down.
  """
  @spec decode_attenuation(map() | nil) :: map() | nil
  def decode_attenuation(nil), do: nil

  def decode_attenuation(stored) do
    decoded = %{result: Map.get(@attenuation_results, stored["result"], :error)}

    decoded =
      case stored["bounds"] do
        nil -> decoded
        bounds -> Map.put(decoded, :bounds, decode_bounds(bounds))
      end

    case stored["reason"] do
      nil -> decoded
      reason -> Map.put(decoded, :reason, decode_reason(reason))
    end
  end

  defp decode_bounds(bounds) do
    Map.new(bounds, fn {key, value} -> {Map.get(@bound_keys, key, key), value} end)
  end

  # A reason that names a known atom (the refusal
  # vocabulary) decodes back to it; anything else was an
  # inspected string and stays one.
  defp decode_reason(reason) do
    String.to_existing_atom(reason)
  rescue
    ArgumentError -> reason
  end
end
