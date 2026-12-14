defmodule Cybernetic.Workloads.SDLC.Executors.GitHubMCP.Transport do
  @moduledoc """
  The transport seam under the GitHub MCP adapter: list a
  server's tools, call one tool by name.

  The repo already carries two purpose-built stdio
  JSON-RPC MCP clients (`Cybernetic.Core.MCP.CraftClient`,
  `Cybernetic.Core.MCP.MaggClient` — near-identical, with
  a noted follow-up to generalise them) and the Hermes
  registry Magg aggregates backends into. This adapter
  adds no third client: the production implementation
  (`...GitHubMCP.RegistryTransport`) reaches a GitHub MCP
  server aggregated by Magg through that existing stack,
  and tests drive a hermetic fake. A direct stdio or
  remote-HTTP client, if a deployment ever needs one, is
  another implementation of this behaviour — the
  capability map, refusals, normalization, and fallback
  above it do not change.

  Implementations return the MCP result as decoded maps
  with string keys (the JSON-RPC `result`, carrying
  `"content"` / `"structuredContent"` / `"isError"`), or
  `{:error, term}` for every transport failure —
  unavailable, timeout, protocol error. An implementation
  never decides policy: which tools may be named at all
  is `...GitHubMCP.Capabilities`', settled before a
  transport is touched.
  """

  @typedoc "A decoded MCP result map (string keys)."
  @type result :: map()

  @doc """
  The tool names the server advertises, unprefixed (the
  official server's own names), or an error when the
  server cannot be asked.
  """
  @callback list_tools(opts :: keyword()) :: {:ok, [String.t()]} | {:error, term()}

  @doc """
  Call `tool` (the official server's own name) with
  `arguments`. `{:ok, result}` is the decoded MCP result
  — including a tool-level `"isError"` result, which the
  adapter classifies; `{:error, term}` is a transport
  failure.
  """
  @callback call_tool(tool :: String.t(), arguments :: map(), opts :: keyword()) ::
              {:ok, result()} | {:error, term()}
end
