defmodule Cybernetic.VSM.Node.Workload do
  @moduledoc """
  What a node's S1 actually does — the behaviour every workload
  class implements (the SDLC workload is the first, built at
  step 2 of the node foundation order).

  The workload owns no authority: it runs inside the node as
  the `:workload` process (registered
  `{:via, Registry, {Cybernetic.VSM.Registry, {node_id, :workload}}}`),
  and every unit of work it wants executed enters the node
  through the node's ChildS3 admission valve — ChildS5
  authorization first, then gate / rate / occupancy — exactly
  like any other work. This behaviour is only the trigger-side
  contract: how a workload notices work and offers it to the
  valve.

  Contract only at step 1: no implementation ships with the
  foundation.
  """

  alias Cybernetic.VSM.Node.Config

  @doc "Initialize the workload's state from the node's config."
  @callback init(config :: Config.t()) :: {:ok, state :: term()}

  @doc """
  React to a trigger (a repo event, a timer tick, a message on
  the node's AMQP prefix — the workload's own concern).

  Return `{:admit, work, state}` to offer a 0-arity work
  function to the node's ChildS3 valve, or `{:ignore, state}`
  when the trigger produces no work. Admission itself — and
  every refusal — is ChildS3's and ChildS5's, never the
  workload's.
  """
  @callback handle_trigger(trigger :: term(), state :: term()) ::
              {:admit, work :: (-> term()), state :: term()} | {:ignore, state :: term()}
end
