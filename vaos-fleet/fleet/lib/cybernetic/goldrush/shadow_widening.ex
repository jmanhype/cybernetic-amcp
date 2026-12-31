defmodule Cybernetic.Goldrush.ShadowWidening do
  @moduledoc """
  Shadow evidence for GoldRush widening (issue #8, Pedram
  route): on a rule match, record what the live path WOULD
  do — `:would_widen` inside the cohesion ceiling, or
  `:would_refuse` with the reason — and nothing else.

  Shadow is evidence for learning and scoring, recorded in
  parallel; it is not a gate on the live path, which acts
  immediately through `Cybernetic.Goldrush.Widening`. This
  module has no amendment route by construction: it calls
  no seam, pushes no bounds, and its only write is the
  audit record. The record is synchronous
  (`Cybernetic.Audit.Log.record_sync/3`): shadow evidence
  that did not land is reported as an error, never claimed.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Goldrush.WideningPolicy

  @doc """
  Evaluate `ask` against `context` and record the shadow
  verdict. Context carries the child's `:current` envelope,
  `:founding` envelope, `:cohesion_ceiling` (the grant's
  ceiling map, or nil for zero room), and `:cohesion_kinds`.

  Returns `{:ok, :would_widen, record}`,
  `{:ok, :would_refuse, reason, record}`, or
  `{:error, :audit_unavailable}` when the evidence record
  could not be written durably. The envelope is never
  touched.
  """
  @spec evaluate(map(), map()) ::
          {:ok, :would_widen, map()}
          | {:ok, :would_refuse, atom(), map()}
          | {:error, :audit_unavailable}
  def evaluate(ask, context) when is_map(ask) and is_map(context) do
    current = Map.fetch!(context, :current)
    founding = Map.fetch!(context, :founding)

    ceiling =
      WideningPolicy.effective_ceiling(founding, Map.get(context, :cohesion_ceiling))

    verdict =
      with :ok <- WideningPolicy.validate_ask(ask),
           :ok <-
             WideningPolicy.check_ceiling(
               current,
               ask.bounds,
               ceiling,
               Map.get(context, :cohesion_kinds)
             ) do
        :would_widen
      else
        {:error, :hard_ban, ban} -> {:would_refuse, ban}
        {:error, reason} -> {:would_refuse, reason}
      end

    record = %{
      rule_id: Map.get(ask, :rule_id),
      child_id: Map.get(ask, :child_id),
      proposed: Map.get(ask, :bounds),
      current_envelope: current,
      founding_envelope: founding,
      cohesion_ceiling: ceiling,
      verdict: verdict_name(verdict),
      reason: verdict_reason(verdict)
    }

    case safe_record_sync(record) do
      {:ok, seq} ->
        record = Map.put(record, :seq, seq)

        case verdict do
          :would_widen -> {:ok, :would_widen, record}
          {:would_refuse, reason} -> {:ok, :would_refuse, reason, record}
        end

      {:error, _reason} ->
        {:error, :audit_unavailable}
    end
  end

  # An audit-process crash mid-call must not kill the
  # caller; it is an unavailable audit, reported as such.
  defp safe_record_sync(record) do
    Log.record_sync(:would_widen, record)
  catch
    :exit, _ -> {:error, :not_running}
  end

  defp verdict_name(:would_widen), do: :would_widen
  defp verdict_name({:would_refuse, _reason}), do: :would_refuse

  defp verdict_reason(:would_widen), do: nil
  defp verdict_reason({:would_refuse, reason}), do: reason
end
