# MCP probe boot: full (non-minimal) tree with the Edge Gateway endpoint
# actually serving HTTP on a throwaway port, so the served /mcp endpoint
# (Anubis StreamableHTTP plug -> OhMyOpencode.MCPProvider) can be exercised
# over real HTTP by an external driver (curl).
#
# Added 2026-11-27 for the Anubis migration (Issue #86): no other soak
# covers the /mcp wire behavior, which is where the D2 protocol-posture
# decision (accept Anubis 2.2's stateless default) is observable.
#
# Run: mix run --no-start boot_check_mcp_probe.exs   (MIX_ENV=test)
# Test env matters: the OIDC plug allows unauthenticated access there and
# assigns the default tenant, and code_analysis.* tools need no auth.
#
# The serve_endpoints flag below is REQUIRED: both hermes_mcp 0.14.1 and
# anubis_mcp 2.2 gate the StreamableHTTP transport layer on an HTTP
# server actually running (PHX_SERVER env, or :phoenix, :serve_endpoints,
# normally set by the phx.server task / release boot). Without it the
# MCP server supervisor starts empty and every /mcp request 500s with a
# persistent_term :badarg — pre-existing library behavior, identical on
# both sides of the migration (verified 2026-11-27 against both sources).
Application.put_env(:phoenix, :serve_endpoints, true)
Application.put_env(:cybernetic, :minimal_test_mode, false)

endpoint_config =
  Application.get_env(:cybernetic, Cybernetic.Edge.Gateway.Endpoint, [])

Application.put_env(
  :cybernetic,
  Cybernetic.Edge.Gateway.Endpoint,
  Keyword.merge(endpoint_config, server: true, http: [ip: {127, 0, 0, 1}, port: 4199])
)

case Application.ensure_all_started(:cybernetic) do
  {:ok, _apps} -> IO.puts("MCP_PROBE_BOOT_OK")
  {:error, reason} -> IO.puts("MCP_PROBE_BOOT_FAILED #{inspect(reason)}")
end

Process.sleep(180_000)
IO.puts("MCP_PROBE_DONE")
