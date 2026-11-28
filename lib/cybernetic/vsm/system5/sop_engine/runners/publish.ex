defmodule Cybernetic.VSM.System5.SOPEngine.Runners.Publish do
  @moduledoc """
  `publish` runner: the SOP vocabulary's "act on the system" verb.

  Publishes through the single Publisher choke point
  (`Cybernetic.Core.Transport.AMQP.Publisher`) on the canonical
  addressing (exchange `cyb.commands`, `sN.<channel>` routing keys).
  The step's `"payload"` (or, absent one, the execution accumulator)
  is data from the SOP + execution input — never code.

  In dry-run mode nothing is sent: the would-be message is recorded
  in the step result instead (§6.3's SOP shadow analogue).
  """

  alias Cybernetic.Core.Transport.AMQP.Publisher

  @default_exchange "cyb.commands"

  @spec run(map(), map(), map()) :: {:ok, map(), map()} | {:error, term()}
  def run(step, acc, ctx) do
    exchange = step["exchange"] || @default_exchange
    routing_key = step["routing_key"]
    payload = step["payload"] || acc

    cond do
      not is_binary(routing_key) ->
        {:error, {:invalid_step, step}}

      ctx.dry_run ->
        {:ok, acc,
         %{
           "exchange" => exchange,
           "routing_key" => routing_key,
           "would_publish" => payload
         }}

      true ->
        case Publisher.publish(exchange, routing_key, payload) do
          :ok ->
            {:ok, acc,
             %{"exchange" => exchange, "routing_key" => routing_key, "delivered" => true}}

          {:error, reason} ->
            {:error, {:publish_failed, reason}}
        end
    end
  end
end
