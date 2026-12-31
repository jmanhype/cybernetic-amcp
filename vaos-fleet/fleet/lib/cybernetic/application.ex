defmodule Cybernetic.Application do
  @moduledoc """
  VAOS Fleet product supervision tree.

  This is a deliberately narrow shell around the extracted
  fleet closure: it starts only processes the fleet path
  reaches (database, PubSub, optional AMQP transport, tool
  registry, reflex engine, belief store, plan board, recursive
  VSM, intervention ladder, fleet, policy/intelligence
  processes reached through ChildS5 authorization, S1-S5,
  audit log, continuity restore, and the default-off trust
  ledger). Instance surfaces outside that closure -- web
  gateway, Telegram, content, Oban workers, clustering,
  metrics UI, MCP server -- are not shipped or started.

  Admission and the trust loop remain default-off;
  `Cybernetic.Trust.ProductionConfig.install!/0` is a no-op
  unless deployment env explicitly enables both, and refuses
  partial or malformed enabled config before any child starts.
  """
  use Application
  require Logger

  @impl Application
  @spec start(Application.start_type(), term()) :: {:ok, pid()} | {:error, term()}
  def start(_type, _args) do
    Cybernetic.Trust.ProductionConfig.install!()
    env = Application.get_env(:cybernetic, :environment, :prod)

    # Production contract (durable audit dir, signing secret when
    # AMQP signing is live) before any child starts; no-op in
    # dev/test. See Cybernetic.BootGate.
    unless Application.get_env(:cybernetic, :minimal_test_mode, false) do
      Cybernetic.BootGate.ensure!(environment: env)
    end

    if env != :test, do: Cybernetic.Telemetry.OTEL.setup()

    children =
      if Application.get_env(:cybernetic, :minimal_test_mode, false) do
        minimal_test_children()
      else
        full_children(env)
      end

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: Cybernetic.Supervisor,
      max_restarts: 10,
      max_seconds: 60
    )
  end

  defp full_children(env) do
    amqp_enabled? = Application.get_env(:cybernetic, :amqp, []) |> Keyword.get(:enabled, false)

    # Repo first, then the readiness gate: supervision starts
    # children in order, so a down or unmigrated Postgres fails
    # boot here and no later child ever starts. The test
    # environment starts no Repo and no gate.
    repo_children =
      if env == :test, do: [], else: [Cybernetic.Repo, Cybernetic.Repo.Readiness]

    amqp_children =
      if amqp_enabled? do
        [
          Cybernetic.Transport.AMQP.Connection,
          {Cybernetic.Core.Transport.AMQP.Topology, []},
          Cybernetic.Transport.AMQP.LamportClock,
          Cybernetic.Core.Transport.AMQP.Publisher
        ]
      else
        []
      end

    repo_children ++
      [
        {Phoenix.PubSub, name: Cybernetic.PubSub},
        Cybernetic.Core.Security.NonceBloom
      ] ++
      amqp_children ++
      [
        Cybernetic.Core.MCP.Hermes.Registry,
        {Registry,
         keys: :unique, name: Cybernetic.Core.Resilience.AdaptiveCircuitBreaker.Registry},
        {Task.Supervisor, name: Cybernetic.Core.Resilience.BreakerTaskSupervisor},
        {Cybernetic.Goldrush.Engine, []},
        {Cybernetic.Intelligence.CRDT.BeliefSet,
         node_id: Cybernetic.Intelligence.NodeIdentity.id(), sync: true, persistence: true},
        Cybernetic.Capabilities.PlanBoard,
        {Cybernetic.VSM.Recursive.Supervisor, []},
        # GoldRush widening ledger (issue #8): loads the
        # durable kill state and re-asserts the fence the
        # Recursive supervisor owns, before any child can
        # self-amend. Resume requires the configured owner
        # token; without one it stays refused (fail closed).
        {Cybernetic.Goldrush.Widening, []},
        # GoldRush scoring feed (B3 UNI-x49v, Leg BR):
        # drains the Engine's :rule_match verdicts into
        # audited scoring batches, walks them through
        # shadow origination, and certifies every batch
        # by read-back — a mismatch writes an
        # :algedonic_signal record. Shadow only: it
        # creates no work; its only writes are audit
        # records.
        {Cybernetic.Goldrush.ScoringFeed, []},
        {Cybernetic.VSM.Node.Intervention, []},
        {Cybernetic.VSM.Node.Fleet, []},
        {Cybernetic.VSM.System5.PolicyIntelligence, []},
        {Cybernetic.VSM.System5.AlgedonicWitness, []},
        {Cybernetic.VSM.System4.BreakerSupervisor, []},
        {Cybernetic.VSM.System4.Service, []},
        {Cybernetic.VSM.System4.Memory, []},
        {Cybernetic.VSM.System3.RateLimiter, []},
        {Cybernetic.Intelligence.Policy.Pipeline, []},
        {Cybernetic.VSM.System5.PolicyFeed, []},
        Cybernetic.VSM.Supervisor,
        Cybernetic.VSM.System3.ControlSupervisor,
        # Audit log last among the standing processes, then the
        # continuity restore (whose outcome record must land),
        # then the default-off trust ledger child, if enabled.
        Cybernetic.Audit.Log
      ] ++
      continuity_restore_children() ++
      doorbell_children() ++
      goldrush_caller_children() ++
      Cybernetic.Trust.Ledger.Supervision.children() ++ fleet_control_children()
  end

  # Authenticated Unix-socket control, last: when the socket
  # answers, the whole tree (audit log included) is up, which
  # is what makes bin/fleet-control status a readiness check.
  # Production boot requires it (BootGate); dev/test start it
  # only when configured.
  defp fleet_control_children do
    case Application.get_env(:cybernetic, :fleet_control) do
      config when is_list(config) and config != [] -> [Cybernetic.FleetControl]
      _other -> []
    end
  end

  defp continuity_restore_children do
    if Application.get_env(:cybernetic, :continuity_restore, false) do
      [{Cybernetic.VSM.Node.Continuity, []}]
    else
      []
    end
  end

  # UNI-zrca doorbell wiring (Leg CH, 2026-12-23; the
  # Decision 19 receipt feed wired by Leg CP, 2026-12-23):
  # the serialized outbox consumer, present only when the
  # doorbell is configured (config :cybernetic, :doorbell —
  # set from VAOS_FLEET_DOORBELL_OUTBOX_PATH in runtime
  # config; unconfigured, the supervision tree is exactly
  # the pre-doorbell tree). The consumer's context is
  # Intake.context_for/1 over the same Fleet node configs
  # the boot path builds, and it deliberately carries:
  #   * :policy ONLY in the Decision 19 receipt-feed
  #     shape (%{receipt_path, envelope_hash,
  #     fleet_owner}), and only when all three feed
  #     coordinates are configured — a file path, a
  #     hash, and the fleet owner the consumer
  #     canonicalizes trigger repos under (Leg CQ),
  #     never an envelope or a keyring: the daemon
  #     stays keyless, and the consumer refuses the
  #     keyed shape in code (Leg CN). Without the feed
  #     coordinates the context carries no :policy at
  #     all and candidates refuse policy_unavailable
  #     at the envelope gate: fail-closed, on the
  #     record, nothing assessed, nothing created;
  #   * NO :admission callback — the observe posture: a
  #     positive assessment could only ever would_accept;
  #   * :triage_policy ONLY in the UNI-hlok shape: the
  #     raw material of the operator's triage policy
  #     file (VAOS_FLEET_DOORBELL_TRIAGE_POLICY_FILE),
  #     decoded at boot (doorbell_put_triage_policy/2).
  #     The stage validates the material whole on every
  #     candidate and refuses malformed material on the
  #     record; no material at all — the unconfigured
  #     case only — is the pre-hlok path exactly. A
  #     configured file that cannot be read as one JSON
  #     object becomes sentinel material and refuses
  #     every candidate on the record.
  defp doorbell_children do
    case Application.get_env(:cybernetic, :doorbell) do
      opts when is_list(opts) and opts != [] ->
        context =
          Cybernetic.Workloads.SDLC.Intake.context_for(doorbell_configs())
          |> doorbell_put_policy(opts)
          |> doorbell_put_triage_policy(opts)

        [
          {Cybernetic.Workloads.SDLC.DoorbellOutboxConsumer,
           [
             path: Keyword.fetch!(opts, :outbox_path),
             context: context,
             interval_ms: 30_000,
             drain_on_start: true
           ]}
        ]

      _absent_or_empty ->
        []
    end
  end

  # UNI-asy3 standing creation caller (wiring leg,
  # 2026-12-24, under Decision 20): present only when
  # the caller is configured (config :cybernetic,
  # :goldrush_caller — set from the
  # VAOS_FLEET_GOLDRUSH_CALLER_* variables in runtime
  # config; unconfigured, the supervision tree is
  # exactly the pre-caller tree). The caller's intake
  # context is Intake.context_for/1 over the same
  # Fleet node configs the doorbell context is built
  # from — no :admission callback (the observe clamp
  # is intake's own posture for every transport), and
  # its :policy exists ONLY in the Decision 19
  # receipt-feed shape and only when all three feed
  # coordinates are configured (goldrush_caller_policy/1):
  # a half-configured feed is no policy at all, and an
  # enabled caller without policy refuses every batch
  # as an audited invalid context. The :enabled flag
  # is its own coordinate, defaulting off: a
  # configured caller that is not enabled drains its
  # outbox and creates nothing. Enablement — flag,
  # coordinates, restart — is the separate step
  # Decision 20 reserves; this wiring performs none
  # of it.
  defp goldrush_caller_children do
    case Application.get_env(:cybernetic, :goldrush_caller) do
      opts when is_list(opts) and opts != [] ->
        configs = doorbell_configs()
        full_repo = Keyword.fetch!(opts, :full_repo)

        seen_fun =
          case Enum.find(configs, fn config ->
                 Map.get(config.target, :repo) == full_repo
               end) do
            %Cybernetic.VSM.Node.Config{} = config ->
              fn -> Cybernetic.Workloads.SDLC.SeenSet.restore(config) end

            _other ->
              fn -> Cybernetic.Workloads.SDLC.SeenSet.new() end
          end

        [
          {Cybernetic.Goldrush.CreationCaller,
           [
             outbox_path: Keyword.fetch!(opts, :outbox_path),
             repo: Keyword.fetch!(opts, :repo),
             full_repo: full_repo,
             fleet_owner: Keyword.fetch!(opts, :fleet_owner),
             policy: goldrush_caller_policy(opts),
             ceiling: Keyword.get(opts, :ceiling, 50),
             enabled: Keyword.get(opts, :enabled, false),
             intake_context: Cybernetic.Workloads.SDLC.Intake.context_for(configs),
             seen_fun: seen_fun,
             tick_ms: Keyword.get(opts, :tick_ms, 60_000)
           ]}
        ]

      _absent_or_empty ->
        []
    end
  end

  # The caller's Decision 19 feed coordinates: all
  # three present, the policy is the feed shape; any
  # missing, the caller carries no policy at all (the
  # doorbell rule, same reasoning).
  defp goldrush_caller_policy(opts) do
    with path when is_binary(path) <- Keyword.get(opts, :receipt_path),
         hash when is_binary(hash) <- Keyword.get(opts, :envelope_hash),
         owner when is_binary(owner) <- Keyword.get(opts, :fleet_owner) do
      %{receipt_path: path, envelope_hash: hash, fleet_owner: owner}
    else
      _missing -> nil
    end
  end

  # The Decision 19 feed coordinates (Leg CP; the
  # fleet owner added by Leg CQ): all three present,
  # the context's :policy is the feed shape; any
  # missing, the context is left untouched (no
  # :policy at all — the pre-seam fail-closed
  # posture). A feed shape without the owner would
  # refuse every candidate at the consumer, so a
  # half-configured feed is no feed, on purpose.
  defp doorbell_put_policy(context, opts) do
    with path when is_binary(path) <- Keyword.get(opts, :receipt_path),
         hash when is_binary(hash) <- Keyword.get(opts, :envelope_hash),
         owner when is_binary(owner) <- Keyword.get(opts, :fleet_owner) do
      Map.put(context, :policy, %{
        receipt_path: path,
        envelope_hash: hash,
        fleet_owner: owner
      })
    else
      _missing -> context
    end
  end

  # The UNI-hlok triage material (hlok deploy leg,
  # 2026-12-24; sentinel cure, hlok closure-cure leg,
  # 2026-12-24): a configured policy file that reads as
  # one JSON object becomes the context's :triage_policy
  # — raw material, string keys; the stage validates it
  # whole per candidate, so a well-formed JSON object
  # whose policy content is malformed still refuses on
  # the record at the stage (triage_policy_malformed).
  # A configured file that cannot be read as one JSON
  # object — missing, unreadable, undecodable, not an
  # object — is malformed material too: the context
  # carries sentinel material the stage's validation
  # rejects (the name pin fails), so every candidate
  # refuses triage_policy_malformed ON THE CHAIN
  # instead of silently degrading to the pre-hlok path
  # on a log line alone. Only the unconfigured case
  # (no path at all) leaves the context untouched: no
  # triage material, the pre-hlok path exactly, per
  # BY's ruled design. The boot never fails on a bad
  # policy file — the refusal is per candidate, on the
  # record, until the file is fixed and the daemon
  # restarted.
  @doc false
  def doorbell_put_triage_policy(context, opts) do
    case Keyword.get(opts, :triage_policy_path) do
      path when is_binary(path) ->
        case read_triage_policy(path) do
          {:ok, material} ->
            Map.put(context, :triage_policy, material)

          {:error, reason} ->
            Logger.warning(
              "doorbell triage policy at #{path} could not be read as " <>
                "one JSON object (#{inspect(reason)}); every candidate " <>
                "refuses triage_policy_malformed until the file is " <>
                "fixed and the daemon restarted"
            )

            Map.put(context, :triage_policy, %{
              "__hlok_unreadable__" => inspect(reason)
            })
        end

      _absent ->
        context
    end
  end

  defp read_triage_policy(path) do
    case File.read(path) do
      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, material} when is_map(material) -> {:ok, material}
          {:ok, _not_an_object} -> {:error, :not_a_json_object}
          {:error, _decode_error} -> {:error, :undecodable}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The Fleet node configs for the doorbell context,
  # normalized from the same application env the boot
  # path reads (Cybernetic.VSM.Node.Fleet's entry
  # normalization, mirrored: node_id derivation, the
  # founding worker-kind grant, target option-ins).
  defp doorbell_configs do
    :cybernetic
    |> Application.get_env(Cybernetic.VSM.Node.Fleet, [])
    |> Keyword.get(:nodes, [])
    |> Enum.map(fn entry ->
      spec = Map.new(entry)
      repo = Map.fetch!(spec, :repo)

      %Cybernetic.VSM.Node.Config{
        node_id:
          Map.get(spec, :node_id) ||
            "sdlc/" <> (repo |> String.split("/") |> List.last()),
        parent_id: "root",
        workload: Cybernetic.Workloads.SDLC,
        purpose: "sdlc:#{repo}",
        s3_budgets: Map.get(spec, :s3_budgets, %{}),
        worker_kinds: Map.get(spec, :worker_kinds, [:triage]),
        tool_acquisition: Map.get(spec, :tool_acquisition, false),
        target: doorbell_target(spec, repo)
      }
    end)
  end

  defp doorbell_target(spec, repo) do
    target = %{
      repo: repo,
      credential_ref: "github-token",
      feed: Cybernetic.Workloads.SDLC.GitHubFeed.for_repo(repo)
    }

    target
    |> doorbell_put_path(:repo_path, Map.get(spec, :repo_path))
    |> doorbell_put_path(:evidence_dir, Map.get(spec, :evidence_dir))
    |> doorbell_put_promotion(Map.get(spec, :promotion))
    |> doorbell_put_bus()
  end

  defp doorbell_put_path(target, _key, path) when not is_binary(path),
    do: target

  defp doorbell_put_path(target, key, path), do: Map.put(target, key, path)

  defp doorbell_put_promotion(
         target,
         %{receipt_path: path, repo: repo, envelope_hash: hash} = promotion
       )
       when is_binary(path) and is_binary(repo) and is_binary(hash) do
    Map.put(target, :promotion, promotion)
  end

  defp doorbell_put_promotion(target, _other), do: target

  defp doorbell_put_bus(target) do
    if Application.get_env(:cybernetic, :node_bus, [])[:enabled] == true do
      Map.put(target, :bus, :amqp)
    else
      target
    end
  end

  defp minimal_test_children do
    [
      {Phoenix.PubSub, name: Cybernetic.PubSub},
      Cybernetic.Core.Security.NonceBloom,
      Cybernetic.Core.MCP.Hermes.Registry,
      {Registry, keys: :unique, name: Cybernetic.Integrations.Registry},
      {Cybernetic.VSM.System3.RateLimiter, []}
    ]
  end
end
