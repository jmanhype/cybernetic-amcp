defmodule Cybernetic.Goldrush.WideningPolicy do
  @moduledoc """
  The pure decision half of GoldRush widening (issue #8,
  Pedram route): what a widening ask may contain, and whether
  it fits inside the parent-set cohesion ceiling.

  A child holds real S5 authority and acts immediately on a
  rule match, but it may widen ONLY inside the cohesion
  ceiling the level above set in its founding grant. A grant
  with no ceiling has zero self-widening room: the founding
  envelope IS the ceiling. This module never acts; it
  classifies an ask so both the live path
  (`Cybernetic.Goldrush.Widening`) and the shadow path
  (`Cybernetic.Goldrush.ShadowWidening`) apply the identical
  rules, and the final adoption decision still belongs to
  ChildS5 through `Recursive.Supervisor.self_scale_child/3`.

  ## Hard bans (never self-grantable, at any ceiling)

  - credentials or secrets — no ask may carry credential,
    secret, token, or key material, in any nested map;
  - new categories — a worker kind outside the closed
    `Cybernetic.VSM.Node.Worker.kinds/0` set, or any
    category-shaped key, is refused;
  - auto-merge / promotion — merge, promotion, and rule-mode
    keys are refused; promotion stays human-only;
  - purpose / policy / frame — purpose, bound policies, and
    the cohesion ceiling itself are set by the level above
    and are not self-amendable.

  A banned ask is `{:error, :hard_ban, ban}`. An ask that
  widens past the ceiling is
  `{:error, :exceeds_cohesion_ceiling}` — the same atom
  ChildS5 refuses with, propagated verbatim, never renamed.
  """

  alias Cybernetic.VSM.Node.Worker

  @bound_keys [:workers, :rate_limit, :memory_mb]
  @ask_keys [:rule_id, :child_id, :bounds, :cycle, :match]

  @credential_keys [
    :credential,
    :credentials,
    :credential_ref,
    :secret,
    :secrets,
    :api_key,
    :access_token,
    :auth_token,
    :password,
    :private_key
  ]

  @category_keys [:category, :categories, :new_category, :new_categories, :kind, :kinds]

  @promotion_keys [
    :auto_merge,
    :merge,
    :promote,
    :promotion,
    :set_mode,
    :mode,
    :rule_mode
  ]

  @frame_keys [
    :purpose,
    :policy,
    :policies,
    :policy_id,
    :cohesion_ceiling,
    :cohesion_kinds,
    :ceiling
  ]

  @type ask :: %{
          required(:rule_id) => String.t(),
          required(:child_id) => String.t(),
          required(:bounds) => map(),
          optional(atom()) => term()
        }

  @type ban ::
          :self_granted_credentials
          | :new_category
          | :auto_merge_or_promotion
          | :purpose_policy_not_self_amendable

  @doc "The numeric bound keys a widening ask may name."
  @spec bound_keys() :: [atom()]
  def bound_keys, do: @bound_keys

  @doc """
  Validate an ask's shape and the hard bans. Returns `:ok`,
  `{:error, :hard_ban, ban}`, or `{:error, :invalid_ask}`.
  Bounds may name only the numeric bound keys plus
  `:worker_kinds` / `:tool_acquisition` (the envelope
  allowances ChildS5 already frames); anything else is not a
  widening this seam decides.
  """
  @spec validate_ask(term()) :: :ok | {:error, :hard_ban, ban()} | {:error, :invalid_ask}
  def validate_ask(ask) when is_map(ask) do
    with :ok <- ban_scan(ask),
         :ok <- ask_shape(ask) do
      bounds_shape(Map.get(ask, :bounds))
    end
  end

  def validate_ask(_other), do: {:error, :invalid_ask}

  defp ask_shape(ask) do
    cond do
      not (is_binary(Map.get(ask, :rule_id)) and Map.get(ask, :rule_id) != "") ->
        {:error, :invalid_ask}

      not (is_binary(Map.get(ask, :child_id)) and Map.get(ask, :child_id) != "") ->
        {:error, :invalid_ask}

      not Enum.all?(Map.keys(ask), &(&1 in @ask_keys)) ->
        {:error, :invalid_ask}

      true ->
        :ok
    end
  end

  defp bounds_shape(bounds) when is_map(bounds) and map_size(bounds) > 0 do
    cond do
      not Enum.all?(
        Map.keys(bounds),
        &(&1 in @bound_keys or &1 in [:worker_kinds, :tool_acquisition])
      ) ->
        {:error, :invalid_ask}

      not Enum.all?(@bound_keys, fn k ->
        case Map.fetch(bounds, k) do
          {:ok, v} -> is_integer(v) and v > 0
          :error -> true
        end
      end) ->
        {:error, :invalid_ask}

      true ->
        kinds_shape(Map.get(bounds, :worker_kinds))
    end
  end

  defp bounds_shape(_other), do: {:error, :invalid_ask}

  # A kind outside the closed set is a new category, however
  # it is spelled; a known kind still has to fit the frame
  # (see check_ceiling/4).
  defp kinds_shape(nil), do: :ok

  defp kinds_shape(kinds) when is_list(kinds) do
    if Enum.all?(kinds, &(&1 in Worker.kinds())) do
      :ok
    else
      {:error, :hard_ban, :new_category}
    end
  end

  defp kinds_shape(_other), do: {:error, :invalid_ask}

  # The ban scan walks every nested map (string keys count
  # too — an ask decoded from JSON must not slip a banned key
  # past an atom-only check).
  defp ban_scan(term) do
    keys = collect_keys(term)

    cond do
      Enum.any?(keys, &(&1 in @credential_keys)) ->
        {:error, :hard_ban, :self_granted_credentials}

      Enum.any?(keys, &(&1 in @category_keys)) ->
        {:error, :hard_ban, :new_category}

      Enum.any?(keys, &(&1 in @promotion_keys)) ->
        {:error, :hard_ban, :auto_merge_or_promotion}

      Enum.any?(keys, &(&1 in @frame_keys)) ->
        {:error, :hard_ban, :purpose_policy_not_self_amendable}

      true ->
        :ok
    end
  end

  defp collect_keys(term) when is_map(term) do
    Enum.flat_map(term, fn {key, value} -> [normalize_key(key) | collect_keys(value)] end)
  end

  defp collect_keys(term) when is_list(term), do: Enum.flat_map(term, &collect_keys/1)
  defp collect_keys(_other), do: []

  defp normalize_key(key) when is_atom(key), do: key

  defp normalize_key(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> :__unknown_key__
  end

  defp normalize_key(_other), do: :__unknown_key__

  @doc """
  The effective ceiling for a child: the grant's cohesion
  ceiling merged over the founding envelope, or the founding
  envelope itself when the grant carries no ceiling (zero
  self-widening room). Mirrors ChildS5's own computation;
  ChildS5 remains the decider.
  """
  @spec effective_ceiling(map(), map() | nil) :: map()
  def effective_ceiling(founding, nil), do: Map.take(founding, @bound_keys)

  def effective_ceiling(founding, ceiling) when is_map(ceiling) do
    founding
    |> Map.take(@bound_keys)
    |> Map.merge(Map.take(ceiling, @bound_keys))
  end

  @doc """
  Would `bounds`, merged over `current`, stay inside the
  frame? `ceiling` is the effective ceiling (see
  `effective_ceiling/2`); `cohesion_kinds` is the grant's
  kind frame or nil (no kind widening room beyond the
  founding allowance). Returns `:ok` or
  `{:error, :exceeds_cohesion_ceiling}` verbatim.
  """
  @spec check_ceiling(map(), map(), map(), [atom()] | nil) ::
          :ok | {:error, :exceeds_cohesion_ceiling}
  def check_ceiling(current, bounds, ceiling, cohesion_kinds) do
    merged = Map.merge(current, Map.take(bounds, @bound_keys))

    cond do
      Enum.any?(@bound_keys, fn k -> merged[k] > ceiling[k] end) ->
        {:error, :exceeds_cohesion_ceiling}

      kinds_beyond_frame?(current, bounds, cohesion_kinds) ->
        {:error, :exceeds_cohesion_ceiling}

      tool_acquisition_widens?(current, bounds) ->
        # The frame budgets no tool dimension; flipping the
        # allowance on is granted from above, never
        # self-granted (ChildS5 refuses it the same way).
        {:error, :exceeds_cohesion_ceiling}

      true ->
        :ok
    end
  end

  defp kinds_beyond_frame?(current, bounds, cohesion_kinds) do
    case Map.fetch(bounds, :worker_kinds) do
      :error ->
        false

      {:ok, kinds} ->
        widens? =
          case Map.get(current, :worker_kinds) do
            nil -> false
            allowed -> not Enum.all?(kinds, &(&1 in allowed))
          end

        widens? and not (is_list(cohesion_kinds) and Enum.all?(kinds, &(&1 in cohesion_kinds)))
    end
  end

  defp tool_acquisition_widens?(current, bounds) do
    Map.get(bounds, :tool_acquisition) == true and
      Map.get(current, :tool_acquisition) != true
  end

  @doc """
  Clamp a recorded envelope to the frame a restart found:
  every numeric bound at most the effective ceiling, kinds
  intersected with the kind frame (or the founding
  allowance when no kind frame was granted), and a
  tool-acquisition allowance the founding envelope did not
  carry dropped. Returns `{clamped, changed?}`. This is the
  restore-side cohesion check: a restart must never restore
  an envelope beyond the ceiling now in force.
  """
  @spec clamp_to_frame(map(), map(), map(), [atom()] | nil) :: {map(), boolean()}
  def clamp_to_frame(recorded, founding, ceiling, cohesion_kinds) do
    clamped =
      Enum.reduce(@bound_keys, recorded, fn k, acc ->
        Map.put(acc, k, min(Map.fetch!(acc, k), Map.fetch!(ceiling, k)))
      end)

    clamped = clamp_kinds(clamped, founding, cohesion_kinds)
    clamped = clamp_tool_acquisition(clamped, founding)

    {clamped, clamped != recorded}
  end

  defp clamp_kinds(envelope, founding, cohesion_kinds) do
    case Map.get(envelope, :worker_kinds) do
      nil ->
        # Absence means unrestricted kinds. If this start's
        # frame restricts kinds, the recorded unrestricted
        # allowance must not survive the restart.
        frame = cohesion_kinds || Map.get(founding, :worker_kinds)

        if is_list(frame) do
          Map.put(envelope, :worker_kinds, frame)
        else
          envelope
        end

      kinds ->
        frame = cohesion_kinds || Map.get(founding, :worker_kinds)

        cond do
          is_list(frame) and Enum.all?(kinds, &(&1 in frame)) ->
            envelope

          is_list(frame) ->
            # The intersection, even when empty. An empty
            # allowance is contained in every frame and
            # denies kinded work (fail closed); deleting
            # the key would mean unrestricted kinds, and
            # substituting the founding allowance would
            # grant kinds the record never held. Neither
            # is a clamp.
            Map.put(envelope, :worker_kinds, Enum.filter(kinds, &(&1 in frame)))

          true ->
            # No kind frame and no founding allowance: the
            # founding grant is kind-unrestricted, and the
            # recorded allowance is a narrowing inside it.
            # Keep it — deleting the key would widen the
            # restored envelope past the record.
            envelope
        end
    end
  end

  defp clamp_tool_acquisition(envelope, founding) do
    if Map.get(envelope, :tool_acquisition) == true and
         Map.get(founding, :tool_acquisition) != true do
      Map.delete(envelope, :tool_acquisition)
    else
      envelope
    end
  end
end
