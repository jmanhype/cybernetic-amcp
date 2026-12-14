defmodule Cybernetic.PhantomReferenceBarTest do
  @moduledoc """
  Q-19 §5.1 bar: automated undefined-module validation.

  Re-runs the Q19-DESIGN-V2 §4 extraction over `lib/**/*.ex` — every
  `Cybernetic.*` name referenced in the tree minus every name with a
  `defmodule` in the tree — and asserts the unmatched set EQUALS the
  §4 allowlist below: no more, no less.

  The allowlist is §4 rows 5–28 (registered process names, namespace
  prefixes, and extraction artifacts — none of them module references
  of the defect class). Rows 1–4 must NOT appear: StatusManager
  (Item A), Telemetry.PromEx (Item C), System5.PolicyEngine (Item D),
  and Transport.AMQP.Consumer (D3 fold-in) were deleted by Q-19.

  A new phantom reference anywhere in `lib/` fails this test; so does
  a stale allowlist entry. When this fails on a name that is genuinely
  not a module, disposition it in the Q-19 §4 table's successor record
  and update the allowlist in the same commit — never silently.

  Post-Q-19 amendment (Jay's ruling, 2026-12-02):
  `Cybernetic.Core.Resilience.BreakerTaskSupervisor` — the registered
  name of the Task.Supervisor Q-29 starts in `application.ex`,
  referenced only as a supervisor argument; proven resolving at
  runtime in the Q-29 merge verification.

  Admission-wiring amendment (2026-12-13, PR #158): three names
  the branch's new code introduces, none a phantom module —
  `Cybernetic.Sandbox.Podman.Dispatch.SshTransport` is defined as a
  nested `defmodule SshTransport` inside `dispatch.ex` (the
  extraction regex only sees top-level `defmodule Cybernetic.*`);
  `Cybernetic.Trust` and `Cybernetic.VSM.Node` are namespace
  prefixes (captured from `Cybernetic.Trust.*` / `Cybernetic.VSM.Node.*`
  references), same class as `Cybernetic.VSM.System1` above.
  """
  use ExUnit.Case, async: true

  @allowlist MapSet.new([
               "Cybernetic.ClusterSupervisor",
               "Cybernetic.Core.MCP.Hermes.Registry.Tool",
               "Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry",
               "Cybernetic.Core.Resilience.AlertDeliverySupervisor",
               "Cybernetic.Core.Resilience.BreakerTaskSupervisor",
               "Cybernetic.Core.Transport.AMQP",
               "Cybernetic.Edge.Gateway",
               "Cybernetic.Edge.Gateway.ConnectionTracker",
               "Cybernetic.Integrations.Registry",
               "Cybernetic.Intelligence.Policy",
               "Cybernetic.PostgrexTypes",
               "Cybernetic.PubSub",
               "Cybernetic.Sandbox.Podman.Dispatch.SshTransport",
               "Cybernetic.Supervisor",
               "Cybernetic.Trust",
               "Cybernetic.VSM.AMQPConsumer.S1",
               "Cybernetic.VSM.AMQPConsumer.S2",
               "Cybernetic.VSM.AMQPConsumer.S3",
               "Cybernetic.VSM.AMQPConsumer.S5",
               "Cybernetic.VSM.Node",
               "Cybernetic.VSM.Recursive.DynamicSup",
               "Cybernetic.VSM.Registry",
               "Cybernetic.VSM.System1",
               "Cybernetic.VSM.System1.AgentSupervisor",
               "Cybernetic.VSM.System2",
               "Cybernetic.VSM.System4",
               "Cybernetic.VSM.System4.Providers",
               "Cybernetic.VSM.System5"
             ])

  @ref_pattern ~r/Cybernetic(?:\.[A-Z][A-Za-z0-9_]*)+/
  @def_pattern ~r/defmodule\s+(Cybernetic(?:\.[A-Z][A-Za-z0-9_]*)+)/

  test "undefined-module unmatched set equals the Q-19 §4 allowlist" do
    root = Path.expand("../..", __DIR__)
    files = Path.wildcard(Path.join([root, "lib", "**", "*.ex"]))
    assert files != [], "no lib/**/*.ex files found under #{root}"

    referenced =
      files
      |> Enum.flat_map(fn file ->
        @ref_pattern |> Regex.scan(File.read!(file)) |> Enum.map(&hd/1)
      end)
      |> MapSet.new()

    defined =
      files
      |> Enum.flat_map(fn file ->
        @def_pattern |> Regex.scan(File.read!(file)) |> Enum.map(&Enum.at(&1, 1))
      end)
      |> MapSet.new()

    unmatched = MapSet.difference(referenced, defined)

    unexpected = MapSet.difference(unmatched, @allowlist)
    missing = MapSet.difference(@allowlist, unmatched)

    assert MapSet.equal?(unmatched, @allowlist),
           """
           Q-19 phantom-reference bar failed.
           Unexpected unmatched names (referenced in lib/, defined nowhere, not allowlisted):
           #{inspect(Enum.sort(unexpected))}
           Allowlisted names no longer unmatched (stale allowlist entries):
           #{inspect(Enum.sort(missing))}
           """
  end
end
