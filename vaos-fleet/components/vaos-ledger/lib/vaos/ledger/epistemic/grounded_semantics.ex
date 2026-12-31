defmodule Vaos.Ledger.Epistemic.GroundedSemantics do
  @moduledoc """
  Dung grounded semantics as a *derived* view over the ledger's claim /
  attack graph (Proper & Whole item 34).

  Nothing here is persisted and no stored claim status is read or
  changed: the labeling is recomputed from the claims and attacks it is
  given, in the spirit of Dung (1995) — a claim is `:in` when every
  attack on it is defeated, `:out` when an undefeated attack hits it,
  and `:undecided` when the attack graph leaves it unresolved (e.g.
  inside an attack cycle). Consumers can treat the `:in` set — the
  grounded extension — as the skeptical "settled" view of the ledger.

  ## Graph construction

  Nodes are the given claims, keyed by claim id. Only *open* attacks
  count (`status` `:open` / `"open"`, or absent); resolved or otherwise
  closed attacks are ignored. Each open attack contributes exactly one
  directed edge `attacker -> victim`, built from the fields as the
  ledger models them (`Attack.claim_id`, `Attack.target_id`,
  `Attack.target_kind`):

  * If `target_id` names a *different* claim in the set and
    `target_kind` denotes a claim (`"claim"` / `:claim` / nil), the
    attack is a claim-to-claim attack: `claim_id` is the attacking
    claim and `target_id` is the victim.
  * Otherwise the attack is anchored on its own `claim_id`: attacks
    whose target is an evidence item (`:undermine`), an assumption
    (`:undercut`), the claim itself, or nothing specific still attack
    that claim, but no ledger claim is their author — they are modelled
    as coming from a fresh synthetic external node. External nodes have
    no attackers, so they are `:in`, and an otherwise-undefended claim
    hit by one is `:out` until the attack is resolved. (A self-attack —
    `claim_id == target_id` — is treated this way too, as an external
    attack on the claim, rather than as a self-loop.)

  The labeling is the least fixpoint of Dung's characteristic function,
  computed by iteration: a node becomes `:in` when all its attackers
  are `:out`, and `:out` when any attacker is `:in`; nodes still
  unlabeled at the fixpoint are `:undecided`.

  Inputs may be `Vaos.Ledger.Epistemic.Models` structs, plain maps with
  atom keys, or plain maps with string keys (snapshot / persisted
  shapes).
  """

  alias Vaos.Ledger.Epistemic.Models

  @type label :: :in | :out | :undecided

  @doc """
  Label every claim `:in`, `:out`, or `:undecided` under the grounded
  semantics. Returns a map of claim id => label.
  """
  @spec label([map() | struct()], [map() | struct()]) :: %{optional(binary()) => label()}
  def label(claims, attacks) do
    claim_ids = claims |> Enum.map(&field(&1, :id)) |> Enum.reject(&is_nil/1)
    claim_set = MapSet.new(claim_ids)

    attackers = build_attackers(claim_set, attacks)

    labels =
      attackers
      |> Map.keys()
      |> Map.new(&{&1, :undecided})
      |> iterate(attackers)

    Map.new(claim_ids, fn id -> {id, Map.get(labels, id, :in)} end)
  end

  @doc """
  Label claims from a snapshot-shaped map with `:claims` / `:attacks`
  (or `"claims"` / `"attacks"`) lists.
  """
  @spec label_snapshot(map()) :: %{optional(binary()) => label()}
  def label_snapshot(snapshot) do
    label(field(snapshot, :claims) || [], field(snapshot, :attacks) || [])
  end

  @doc "The grounded extension: the set of claim ids labeled `:in`."
  @spec grounded_extension([map() | struct()], [map() | struct()]) :: MapSet.t(binary())
  def grounded_extension(claims, attacks) do
    claims
    |> label(attacks)
    |> Enum.filter(fn {_id, l} -> l == :in end)
    |> MapSet.new(fn {id, _l} -> id end)
  end

  @doc """
  True when no claim is `:undecided` — the attack graph fully decides
  every claim (the precondition for calling any of them "settled").
  """
  @spec settled?([map() | struct()], [map() | struct()]) :: boolean()
  def settled?(claims, attacks) do
    claims
    |> label(attacks)
    |> Enum.all?(fn {_id, l} -> l != :undecided end)
  end

  # -- graph construction -------------------------------------------------

  # Returns %{node => MapSet of attacker nodes} covering every claim id
  # plus one synthetic external node per unattributed attack. External
  # node ids are tuples, which can never collide with claim ids
  # (binaries).
  defp build_attackers(claim_set, attacks) do
    base = Map.new(claim_set, &{&1, MapSet.new()})

    attacks
    |> Enum.filter(&open?/1)
    |> Enum.with_index()
    |> Enum.reduce(base, fn {attack, idx}, acc ->
      case edge(attack, claim_set, idx) do
        nil ->
          acc

        {attacker, victim} ->
          acc
          |> Map.put_new(attacker, MapSet.new())
          |> Map.update!(victim, &MapSet.put(&1, attacker))
      end
    end)
  end

  defp edge(attack, claim_set, idx) do
    claim_id = field(attack, :claim_id)
    target_id = field(attack, :target_id)
    target_kind = field(attack, :target_kind)

    cond do
      # Claim-to-claim attack: claim_id attacks target_id.
      is_binary(target_id) and target_id != "" and target_id != claim_id and
        MapSet.member?(claim_set, target_id) and claim_target?(target_kind) and
          MapSet.member?(claim_set, claim_id) ->
        {claim_id, target_id}

      # Attack anchored on its own claim, authored from outside the
      # claim graph (evidence/assumption target, bare attack, self-attack,
      # or unknown anchor): synthetic external attacker.
      MapSet.member?(claim_set, claim_id) ->
        {{:external, idx}, claim_id}

      # Attack that names a victim claim only via target_id.
      is_binary(target_id) and MapSet.member?(claim_set, target_id) and claim_target?(target_kind) ->
        {{:external, idx}, target_id}

      true ->
        nil
    end
  end

  defp claim_target?(nil), do: true
  defp claim_target?(:claim), do: true
  defp claim_target?("claim"), do: true
  defp claim_target?(_), do: false

  defp open?(attack) do
    case field(attack, :status) do
      nil -> true
      :open -> true
      "open" -> true
      _ -> false
    end
  end

  # -- characteristic-function iteration ----------------------------------

  defp iterate(labels, attackers) do
    updated =
      Enum.reduce(labels, labels, fn {node, current}, acc ->
        if current != :undecided do
          acc
        else
          case decide(node, attackers, labels) do
            :undecided -> acc
            decided -> Map.put(acc, node, decided)
          end
        end
      end)

    if updated == labels, do: labels, else: iterate(updated, attackers)
  end

  defp decide(node, attackers, labels) do
    node_attackers = Map.get(attackers, node, MapSet.new())

    cond do
      Enum.any?(node_attackers, &(Map.get(labels, &1) == :in)) -> :out
      Enum.all?(node_attackers, &(Map.get(labels, &1) == :out)) -> :in
      true -> :undecided
    end
  end

  # -- field access over structs / atom-keyed / string-keyed maps ---------

  defp field(%Models.Attack{} = attack, key), do: Map.get(attack, key)
  defp field(%{__struct__: _} = struct, key), do: Map.get(struct, key)

  defp field(map, key) when is_map(map),
    do: Map.get(map, key) || Map.get(map, Atom.to_string(key))

  defp field(_, _), do: nil
end
