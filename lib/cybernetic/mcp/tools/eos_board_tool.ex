defmodule Cybernetic.MCP.Tools.EOSBoardTool do
  @moduledoc """
  MCP EOS Board Tool — the Anubis surface over a target
  repo's own EOS board (post-build directive 2).

  EOS (https://github.com/novaspivack/eos, AGPL-3.0)
  lives in the TARGET repo as that repo's board; this
  tool drives it strictly as the external `epic.py`
  CLI through `Cybernetic.Workloads.SDLC.EOS` — argv
  arrays only, no EOS source in this codebase, no EOS
  semantics reimplemented here beyond the client's
  parsing. Operations:

  - `ready` — the epic's claimable queue (read).
  - `stale` — the repo-wide stale-evidence scan
    (`epic.py stale --strict`); stale items are
    surfaced verbatim, never bypassed (read).
  - `inbox` — the epic's Owner Inbox state: pending
    directive count and entries (read). Reading is
    all this tool does with the inbox: directives are
    acknowledged by the owner through EOS itself,
    never through this surface.
  - `claim` / `release` / `reserve` — the board
    lifecycle mutations (the provider requires auth
    for these). A claim carries the caller's
    `owns_paths` reservation; a refused claim (e.g. a
    pending Owner Inbox directive) comes back as the
    board's own refusal text.

  Every operation takes `repo_path` (the board-carrying
  repo, server-local) and, except `stale`, the
  repo-relative `epic` folder.
  """

  @behaviour Cybernetic.MCP.Tool

  require Logger

  alias Cybernetic.Workloads.SDLC.EOS

  @tool_info %{
    name: "eos_board",
    version: "1.0.0",
    description:
      "Drive a target repo's EOS board (epic.py) as an external CLI: read the ready queue, the stale-evidence scan, and the Owner Inbox; claim, release, and reserve cards under owns_paths reservations.",
    capabilities: ["ready", "stale", "inbox", "claim", "release", "reserve"],
    requires_auth: false
  }

  @impl true
  def info, do: @tool_info

  @impl true
  def execute(operation, params, context) do
    with :ok <- validate_params(operation, params) do
      Logger.info("EOS board tool: #{operation} by #{context[:actor]}")

      case perform_operation(operation, params) do
        {:error, reason} ->
          {:error, reason}

        {:ok, result} ->
          {:ok,
           %{
             result: result,
             metadata: %{
               tool: "eos_board",
               operation: operation,
               timestamp: DateTime.utc_now()
             }
           }}
      end
    end
  end

  @impl true
  def validate_params("ready", params), do: require_params(params, ["repo_path", "epic"])
  def validate_params("stale", params), do: require_params(params, ["repo_path"])
  def validate_params("inbox", params), do: require_params(params, ["repo_path", "epic"])

  def validate_params("claim", params),
    do: require_params(params, ["repo_path", "epic", "card_id", "agent"])

  def validate_params("release", params),
    do: require_params(params, ["repo_path", "epic", "card_id", "agent", "status"])

  def validate_params("reserve", params),
    do: require_params(params, ["repo_path", "epic", "stage", "agent"])

  def validate_params(operation, _params), do: {:error, "Unknown operation: #{operation}"}

  defp require_params(params, keys) do
    case Enum.find(keys, fn key -> not present?(params, key) end) do
      nil -> :ok
      missing -> {:error, "Missing required parameter: #{missing}"}
    end
  end

  defp present?(params, key) do
    case Map.get(params, key) do
      value when is_binary(value) -> value != ""
      _ -> false
    end
  end

  # ========== PRIVATE FUNCTIONS ==========

  defp perform_operation("ready", params) do
    case EOS.ready(params["repo_path"], params["epic"]) do
      {:ok, cards} -> {:ok, %{cards: cards}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp perform_operation("stale", params) do
    case EOS.stale(params["repo_path"]) do
      {:ok, stale} -> {:ok, stale}
      {:error, reason} -> {:error, reason}
    end
  end

  defp perform_operation("inbox", params) do
    case EOS.inbox(params["repo_path"], params["epic"]) do
      {:ok, inbox} -> {:ok, inbox}
      {:error, reason} -> {:error, reason}
    end
  end

  defp perform_operation("claim", params) do
    owns_paths = list_param(params, "owns_paths")

    case EOS.claim(
           params["repo_path"],
           params["epic"],
           params["card_id"],
           params["agent"],
           owns_paths
         ) do
      :ok -> {:ok, %{claimed: params["card_id"]}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp perform_operation("release", params) do
    case EOS.release(
           params["repo_path"],
           params["epic"],
           params["card_id"],
           params["agent"],
           params["status"],
           params["note"] || ""
         ) do
      :ok -> {:ok, %{released: params["card_id"], status: params["status"]}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp perform_operation("reserve", params) do
    case EOS.reserve(params["repo_path"], params["epic"], params["stage"], params["agent"]) do
      {:ok, card_id} -> {:ok, %{reserved: card_id}}
      {:error, reason} -> {:error, reason}
    end
  end

  defp list_param(params, key) do
    case Map.get(params, key) do
      values when is_list(values) -> Enum.filter(values, &is_binary/1)
      _ -> []
    end
  end
end
