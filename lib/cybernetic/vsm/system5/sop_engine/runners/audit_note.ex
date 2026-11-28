defmodule Cybernetic.VSM.System5.SOPEngine.Runners.AuditNote do
  @moduledoc """
  `audit_note` runner: a procedure step that records an observation
  in the Phase 1 audit log as `:sop_note` — the honest form of
  would-be "notify" steps (the record is the notification the system
  can prove it made).
  """

  alias Cybernetic.Audit.Log

  @spec run(map(), map(), map()) :: {:ok, map(), map()} | {:error, term()}
  def run(step, acc, ctx) do
    Log.record(:sop_note, %{
      sop_id: ctx.sop_id,
      version: ctx.version,
      note: step["note"] || "",
      caller: to_string(ctx.caller),
      dry_run: ctx.dry_run
    })

    {:ok, acc, %{"recorded" => true}}
  end
end
