defmodule Cybernetic.Workloads.SDLC.SeenSet do
  @moduledoc """
  The SDLC node's persistent seen/attempted set: which
  work items this node has already attempted, across
  restarts (fleet-governance build, 2026-12-07; research
  verdict — the poison-message fix).

  Until this module, the workload's `seen` set lived only
  in its process: a fleet run boundary wiped it, so every
  run re-offered every open item. One item whose defect
  was already fixed upstream was re-accepted on every
  run; the duplicate acceptances consumed the node's
  daily coder posture and tripped the algedonic ladder's
  `:spend_runaway` signal, suspending the node and
  refusing genuine work behind it. Queue systems have a
  name for that item — a poison message — and a standard
  cure: a durable idempotency key from the item's
  business identity, a per-item attempt cap, and a
  dead-letter list for a human. This module is that cure,
  in this codebase's shapes.

  ## Identity and version

  An item's identity is its feed `id` (for the GitHub
  feed, `issue-<n>` / `pr-<n>` — repo + number, the
  ready-made business ID). Its *version* is the feed's
  `:version` field when the feed carries one (the GitHub
  feed maps the issue's `updated_at`), and a content
  hash of the item's salient fields when it does not
  (EOS cards, bus items, test feeds). A changed version
  is new work: the entry resets, the attempt count
  restarts — the redrive path is editing the issue, and
  it is stated here so an operator can find it: **to
  redrive a dead-lettered item, change the item upstream
  (edit the issue); a new version is admitted fresh.**

  ## The entry and the rules

  Each entry records one item version's history:

      %{version: binary, coder_attempts: non_neg_integer,
        terminal: boolean, dead_lettered: boolean}

  - `coder_attempts` counts ACCEPTED coder dispatches of
    this version (the posture-consuming kind; other kinds
    are recorded as attempted but never counted here).
  - `terminal` is set when the gate stack rendered its
    verdict on a complete candidate for this version
    (`:s1_patch_gated` with a status other than
    `:incomplete` — an incomplete executor produced no
    candidate to judge, so its attempt stays retryable).
    A terminal version is never re-offered: the work was
    done and judged; a human promotes the patch or not.
  - The cap: a version may be attempted at most
    3 times. A coder admission past
    the cap is refused and the item is *dead-lettered* —
    marked, recorded by the workload as
    `:s1_item_dead_lettered`, and listed by
    `dead_lettered/1` for the run's records and the fleet
    verdict step. Dead-lettering quarantines the item,
    never deletes it: the entry stands, and a new version
    redrives it.

  ## Persistence

  The set persists as the node's `"sdlc:seen"` belief
  through `Cybernetic.VSM.Node.Beliefs` — the same seam
  and discipline as the `"s4:state"` belief the workload
  already keeps — so it rides the Step 5 continuity
  snapshot (the belief store is what the snapshot
  carries) and survives fleet runs. Restore is
  exact-or-refused, like the cycle counter's: the stored
  value must match the entry shape exactly, key by key,
  or the whole set is refused and the node starts empty —
  never a half-fabricated memory. Writes are best-effort,
  as every belief write in the work path is: a store that
  refuses leaves the cycle's outcome untouched and the
  audit log — the canonical record — still holds what
  happened.
  """

  alias Cybernetic.VSM.Node.Beliefs
  alias Cybernetic.VSM.Node.Config

  @belief_key "sdlc:seen"

  # The per-item attempt cap (queue canon: SQS
  # maxReceiveCount, Celery max_retries — the item
  # exhausts its budget, never the worker).
  @max_coder_attempts 3

  @type entry :: %{
          version: binary(),
          coder_attempts: non_neg_integer(),
          terminal: boolean(),
          dead_lettered: boolean()
        }

  @type t :: %{optional(binary()) => entry()}

  @doc "The per-item coder attempt cap for one item version."
  @spec max_coder_attempts() :: pos_integer()
  def max_coder_attempts, do: @max_coder_attempts

  @doc "An empty seen set."
  @spec new() :: t()
  def new, do: %{}

  # ------------------------------------------------------------------
  # Identity
  # ------------------------------------------------------------------

  @doc """
  The item's identity key: its feed `id` as a string.
  """
  @spec key(map()) :: binary()
  def key(item) do
    case item[:id] do
      id when is_binary(id) -> id
      id when is_atom(id) or is_integer(id) -> to_string(id)
      other -> inspect(other)
    end
  end

  @doc """
  The item's version marker: the feed's `:version` when
  it carries a non-empty string (the GitHub feed maps
  `updated_at`), else a content hash of the item's
  salient fields — title, body, labels, kind, and the
  dispatch hints that define the work — so an upstream
  edit moves the version even on feeds that carry none.
  """
  @spec version(map()) :: binary()
  def version(item) do
    case item[:version] do
      version when is_binary(version) and version != "" ->
        version

      _other ->
        salient =
          {item[:kind], item[:title], item[:body], item[:labels], item[:work], item[:acceptance],
           item[:scope], item[:reproduction]}

        :crypto.hash(:sha256, :erlang.term_to_binary(salient))
        |> Base.encode16(case: :lower)
    end
  end

  # ------------------------------------------------------------------
  # The offer rules
  # ------------------------------------------------------------------

  @doc """
  Whether the item should be offered this cycle. An item
  is suppressed when this node already holds its current
  version as terminal (gated) or dead-lettered. A new
  version is always offered — the entry resets at
  acceptance. An at-cap but unconcluded version is still
  offered: the refusal, and its dead-letter record,
  belong to admission, not to the offer filter.
  """
  @spec offer?(t(), map()) :: boolean()
  def offer?(seen, item) do
    case current_entry(seen, item) do
      nil -> true
      %{terminal: true} -> false
      %{dead_lettered: true} -> false
      _entry -> true
    end
  end

  @doc """
  Whether a coder admission of this item would exceed
  the per-item attempt cap: the current version already
  holds the cap's worth of accepted coder attempts and
  has reached no terminal verdict.
  """
  @spec at_cap?(t(), map()) :: boolean()
  def at_cap?(seen, item) do
    case current_entry(seen, item) do
      %{coder_attempts: attempts, terminal: false, dead_lettered: false} ->
        attempts >= @max_coder_attempts

      _other ->
        false
    end
  end

  @doc """
  Whether another version of this item stands attempted
  but unconcluded (non-terminal, not dead-lettered, at
  least one coder attempt). The workload uses this with
  its live-worker count to suppress re-offering an edit
  that lands while a coder run on the prior version is
  still in flight — one issue, one live run.
  """
  @spec attempted_other_version?(t(), map()) :: boolean()
  def attempted_other_version?(seen, item) do
    case Map.get(seen, key(item)) do
      %{version: version, terminal: false, dead_lettered: false, coder_attempts: attempts}
      when attempts > 0 ->
        version != version(item)

      _other ->
        false
    end
  end

  @doc "Coder attempts already accepted for the item's current version (0 if untracked/superseded)."
  @spec coder_attempts(t(), map()) :: non_neg_integer()
  def coder_attempts(seen, item) do
    case current_entry(seen, item) do
      nil -> 0
      entry -> entry.coder_attempts
    end
  end

  @doc "Current-version entry state for revalidation: nil, :terminal, :dead_lettered, or :attempted."
  @spec current_state(t(), map()) :: nil | :terminal | :dead_lettered | :attempted
  def current_state(seen, item) do
    case current_entry(seen, item) do
      nil -> nil
      %{terminal: true} -> :terminal
      %{dead_lettered: true} -> :dead_lettered
      _entry -> :attempted
    end
  end

  @doc """
  The dead-letter list: `{item_id, entry}` for every
  dead-lettered entry, sorted by item id — the
  human-visible surface the run's records carry.
  """
  @spec dead_lettered(t()) :: [{binary(), entry()}]
  def dead_lettered(seen) do
    seen
    |> Enum.filter(fn {_id, entry} -> entry.dead_lettered end)
    |> Enum.sort_by(fn {id, _entry} -> id end)
  end

  @doc """
  The ids of `items` whose CURRENT version stands
  dead-lettered in the set — the snapshot-scoped form
  the cycle record carries (an item edited since its
  dead-lettering is a new version and is not listed).
  """
  @spec dead_lettered_among(t(), [map()]) :: [binary()]
  def dead_lettered_among(seen, items) do
    items
    |> Enum.filter(fn item ->
      case current_entry(seen, item) do
        %{dead_lettered: true} -> true
        _other -> false
      end
    end)
    |> Enum.map(&key/1)
    |> Enum.uniq()
  end

  # ------------------------------------------------------------------
  # Recording
  # ------------------------------------------------------------------

  @doc """
  Record an accepted dispatch of `kind` for the item.
  A coder acceptance increments the version's attempt
  count; any acceptance of a new version first resets
  the entry (the redrive). Returns
  `{updated_seen, attempt}` where `attempt` is the
  version's coder attempt number after this acceptance
  (0 for non-coder kinds) — the caller records a
  duplicate-acceptance signal when a coder attempt
  number exceeds 1.
  """
  @spec record_acceptance(t(), map(), atom()) :: {t(), non_neg_integer()}
  def record_acceptance(seen, item, kind) do
    id = key(item)
    version = version(item)
    entry = entry_for(seen, id, version)

    entry =
      if kind == :coder do
        %{entry | coder_attempts: entry.coder_attempts + 1}
      else
        entry
      end

    {Map.put(seen, id, entry), entry.coder_attempts}
  end

  @doc """
  Mark the item's current version dead-lettered (the
  admission refusal past the cap). The entry stands —
  quarantine, not deletion — and suppresses the version
  from then on.
  """
  @spec record_dead_letter(t(), map()) :: t()
  def record_dead_letter(seen, item) do
    id = key(item)
    entry = entry_for(seen, id, version(item))
    Map.put(seen, id, %{entry | dead_lettered: true})
  end

  @doc """
  Fold gate outcomes into the set: for each
  `:s1_patch_gated` entry of this node in the audit
  record (the workload passes the log's entries), mark
  the gated item's version terminal — unless the gate
  status was `:incomplete`, the executor-incomplete
  shape that produced no candidate to judge and stays
  retryable under the cap. A gated item the set does not
  track (its acceptance predates the set, or the belief
  was lost) gains a terminal entry: the log is canonical,
  and the fold is its derivation.
  """
  @spec fold_gate_outcomes(t(), [map()], binary()) :: t()
  def fold_gate_outcomes(seen, entries, node_id) do
    Enum.reduce(entries, seen, fn entry, acc ->
      fold_gate_outcome(acc, entry, node_id)
    end)
  end

  defp fold_gate_outcome(seen, %{"type" => "s1_patch_gated", "payload" => payload}, node_id) do
    with true <- payload["node_id"] == node_id,
         item_id when is_binary(item_id) <- payload["item_id"],
         version when is_binary(version) <- payload["item_version"],
         status when status != "incomplete" <- payload["status"] do
      case Map.get(seen, item_id) do
        # The tracked version is the gated one: mark it.
        %{version: ^version} = tracked ->
          Map.put(seen, item_id, %{tracked | terminal: true})

        # Untracked: the log is canonical — the gated
        # version gains its terminal entry.
        nil ->
          Map.put(seen, item_id, %{fresh_entry(version) | terminal: true})

        # Tracked under a NEWER version: the gate record
        # belongs to superseded work and must not clobber
        # the live entry.
        _other ->
          seen
      end
    else
      _other -> seen
    end
  end

  defp fold_gate_outcome(seen, _entry, _node_id), do: seen

  # ------------------------------------------------------------------
  # Persistence (the Step 5 snapshot's carry: the belief seam)
  # ------------------------------------------------------------------

  @doc """
  Restore the node's seen set from its `"sdlc:seen"`
  belief. Exact-or-refused: a stored value that does not
  match the entry shape exactly — every key, every field
  — restores as the empty set, as does a missing belief
  or a dark store. Nothing is fabricated from a partial
  shape.
  """
  @spec restore(Config.t()) :: t()
  def restore(%Config{} = config) do
    case Beliefs.read(config, @belief_key) do
      {:ok, value} ->
        case validate(value) do
          {:ok, seen} -> seen
          :error -> new()
        end

      {:error, _reason} ->
        new()
    end
  end

  @doc """
  Persist the set as the node's `"sdlc:seen"` belief.
  Best-effort, like every belief write in the work path:
  the seam's answer is returned and callers ignore
  failure — the audit log remains the record.
  """
  @spec persist(Config.t(), t()) :: :ok | {:error, term()}
  def persist(%Config{} = config, seen) do
    Beliefs.put(config, @belief_key, seen)
  end

  @doc """
  The restore discipline, pure: `{:ok, seen}` when
  `value` is exactly a seen set — a map of binary item
  ids to entries with a binary version, a non-negative
  integer attempt count, and boolean flags — and
  `:error` for anything else.
  """
  @spec validate(term()) :: {:ok, t()} | :error
  def validate(value) when is_map(value) do
    if Enum.all?(value, &valid_entry?/1), do: {:ok, value}, else: :error
  end

  def validate(_value), do: :error

  defp valid_entry?({id, entry}) when is_binary(id) and is_map(entry) do
    Map.keys(entry) |> Enum.sort() == [:coder_attempts, :dead_lettered, :terminal, :version] and
      is_binary(entry.version) and is_integer(entry.coder_attempts) and
      entry.coder_attempts >= 0 and is_boolean(entry.terminal) and
      is_boolean(entry.dead_lettered)
  end

  defp valid_entry?(_other), do: false

  # ------------------------------------------------------------------
  # Internals
  # ------------------------------------------------------------------

  # The entry for the item's CURRENT version, or nil when
  # the set holds nothing for it — or holds only another
  # version, which is a different item for every rule
  # here (the stale entry is reset at acceptance, never
  # consulted).
  defp current_entry(seen, item) do
    case Map.get(seen, key(item)) do
      %{version: version} = entry ->
        if version == version(item), do: entry, else: nil

      _other ->
        nil
    end
  end

  defp entry_for(seen, id, version) do
    case Map.get(seen, id) do
      %{version: ^version} = entry -> entry
      _other -> fresh_entry(version)
    end
  end

  defp fresh_entry(version) do
    %{version: version, coder_attempts: 0, terminal: false, dead_lettered: false}
  end
end
