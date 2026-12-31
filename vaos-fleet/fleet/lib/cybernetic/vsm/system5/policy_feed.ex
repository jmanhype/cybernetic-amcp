defmodule Cybernetic.VSM.System5.PolicyFeed do
  @moduledoc """
  The S5 → S3 operational feed's sender (Phase 3 §6.4.1 ¶2).

  When an `:operational` artifact becomes active (promotion or
  rollback), the Pipeline casts `{:active_operational_changed,
  artifact}` here. This process is the single place the
  envelope↔cache translation exists (¶3):

      policy_id   := artifact.id
      policy_data := artifact.compiled   # ¶1's normalized S3 map

  and it applies the artifact through S3's public cast API,
  `ControlSupervisor.update_policy/2` — the same call S3's AMQP
  dispatch converges on. The Publisher envelope route is
  deliberately not used: S3's dispatch never unwraps envelopes on
  this path, and an in-process cast is the honest shape for an
  intra-system edge.

  Both ends audit-record the transit: this side records
  `:policy_update` with `side: :sent` (policy id, artifact version,
  content hash); S3 records `side: :received` in its update_policy
  handler. Sends are fire-and-forget: a transition that commits
  while S3 restarts is covered by S3's resync pull
  (`fetch_policies_from_s5/0`, §6.4.1 ¶2).
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.System3.ControlSupervisor

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @impl true
  def init(_opts), do: {:ok, %{}}

  @impl true
  def handle_cast({:active_operational_changed, artifact}, state) do
    if artifact.kind == :operational and is_map(artifact.compiled) do
      Log.record(:policy_update, %{
        policy_id: artifact.id,
        artifact_version: artifact.version,
        content_hash: artifact.content_hash,
        side: :sent
      })

      if Process.whereis(ControlSupervisor) != nil do
        ControlSupervisor.update_policy(artifact.id, artifact.compiled)
      else
        Logger.warning(
          "PolicyFeed: ControlSupervisor not running; feed for #{artifact.id} " <>
            "v#{artifact.version} will be corrected by S3's resync pull"
        )
      end
    end

    {:noreply, state}
  end
end
