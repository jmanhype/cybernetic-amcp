defmodule Cybernetic.RehearsalFixtureTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.BeliefSet
  alias Cybernetic.RehearsalFixture
  alias Cybernetic.VSM.Node.Continuity

  @repo "vaos-rehearsal-zz/vaos-rehearsal-zz"

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    root = Path.join(System.tmp_dir!(), "rf-#{suffix}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf(root) end)
    {:ok, root: root}
  end

  defp env(overrides \\ %{}) do
    Map.merge(
      %{
        "VAOS_FLEET_REHEARSAL_FIXTURE" => "explicit-disposable-only",
        "SDLC_FLEET_REPOS" => @repo,
        "SDLC_FLEET_OWNER" => "vaos-rehearsal-zz",
        "SDLC_FLEET_INTERVAL_MS" => "86400000",
        "SDLC_FLEET_ACCEPT_MODES" => "#{@repo}#triage=observe,#{@repo}#coder=off"
      },
      overrides
    )
  end

  defp instance(root, name) do
    audit = Path.join([root, name, "audit"])
    File.mkdir_p!(audit)

    opts = [
      audit_dir: audit,
      socket_path: Path.join([root, name, "fleet.sock"]),
      env: env(),
      repo_fun: fn fun -> fun.() end,
      belief_row_count_fun: fn -> 0 end,
      persistence: false
    ]

    {audit, opts}
  end

  defp listen!(path) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, ifaddr: {:local, String.to_charlist(path)}])

    listen
  end

  defp restore!(audit, store_name) do
    {:ok, log} = Log.start_link(dir: audit)

    {:ok, store} =
      BeliefSet.start_link(
        name: store_name,
        node_id: Cybernetic.Intelligence.NodeIdentity.id(),
        sync: false,
        persistence: false
      )

    try do
      :ok = Continuity.restore_snapshot(audit, server: store_name)
      {BeliefSet.get_all(server: store_name), BeliefSet.export_state(server: store_name)}
    after
      GenServer.stop(store)
      GenServer.stop(log)
    end
  end

  test "every guard refuses plainly and writes nothing", ctx do
    {audit, opts} = instance(ctx.root, "guards")

    refusals = [
      {:unknown_variant, "bogus", opts},
      {:opt_in_required, "anchored",
       Keyword.put(opts, :env, env(%{"VAOS_FLEET_REHEARSAL_FIXTURE" => nil}))},
      {:opt_in_required, "anchored",
       Keyword.put(opts, :env, env(%{"VAOS_FLEET_REHEARSAL_FIXTURE" => "yes"}))},
      {{:forbidden_env_present, "GITHUB_TOKEN"}, "anchored",
       Keyword.put(opts, :env, env(%{"GITHUB_TOKEN" => "not-a-real-token"}))},
      {{:forbidden_env_present, "ANTHROPIC_API_KEY"}, "anchored",
       Keyword.put(opts, :env, env(%{"ANTHROPIC_API_KEY" => "x"}))},
      {{:forbidden_env_present, "SDLC_FLEET_PRODUCING_REPOS"}, "anchored",
       Keyword.put(opts, :env, env(%{"SDLC_FLEET_PRODUCING_REPOS" => @repo}))},
      {{:forbidden_env_present, "VAOS_FLEET_TRUST_LOOP_ENABLED"}, "anchored",
       Keyword.put(opts, :env, env(%{"VAOS_FLEET_TRUST_LOOP_ENABLED" => "true"}))},
      {:distribution_not_off, "anchored",
       Keyword.put(opts, :env, env(%{"RELEASE_DISTRIBUTION" => "sname"}))},
      {:repo_not_rehearsal, "anchored",
       Keyword.put(
         opts,
         :env,
         env(%{"SDLC_FLEET_REPOS" => "acme-ops/widgets", "SDLC_FLEET_OWNER" => "acme-ops"})
       )},
      {:repo_not_rehearsal, "anchored",
       Keyword.put(opts, :env, env(%{"SDLC_FLEET_REPOS" => "#{@repo},#{@repo}"}))},
      {:repo_not_rehearsal, "anchored",
       Keyword.put(opts, :env, env(%{"SDLC_FLEET_OWNER" => "someone-else"}))},
      {:interval_too_short, "anchored",
       Keyword.put(opts, :env, env(%{"SDLC_FLEET_INTERVAL_MS" => "3600000"}))},
      {:interval_too_short, "anchored",
       Keyword.put(opts, :env, env(%{"SDLC_FLEET_INTERVAL_MS" => nil}))},
      {:accept_modes_not_observe, "anchored",
       Keyword.put(opts, :env, env(%{"SDLC_FLEET_ACCEPT_MODES" => "#{@repo}#triage=auto"}))},
      {:control_socket_required, "anchored", Keyword.put(opts, :socket_path, nil)},
      {:belief_database_not_empty, "anchored",
       Keyword.put(opts, :belief_row_count_fun, fn -> 1 end)}
    ]

    for {reason, variant, refused_opts} <- refusals do
      assert {:error, ^reason} = RehearsalFixture.run(variant, refused_opts)
      assert File.ls!(audit) == []
      refute File.exists?(Log.checkpoint_path(audit))
    end

    # Daemon answering on the configured socket.
    listen = listen!(opts[:socket_path])
    assert {:error, :daemon_running} = RehearsalFixture.run("anchored", opts)
    :gen_tcp.close(listen)
    assert File.ls!(audit) == []

    # Any existing state at all: a stray file, then a checkpoint
    # beside an empty directory. Neither is deleted or blessed.
    File.write!(Path.join(audit, "stray"), "real state")
    assert {:error, :audit_dir_not_empty} = RehearsalFixture.run("anchored", opts)
    assert File.read!(Path.join(audit, "stray")) == "real state"
    File.rm!(Path.join(audit, "stray"))
    File.write!(Log.checkpoint_path(audit), "{}\n")
    assert {:error, :checkpoint_present} = RehearsalFixture.run("pre-checkpoint", opts)
    assert File.ls!(audit) == []
  end

  test "anchored: real write seams, marker first, restore exact, no second run", ctx do
    {audit, opts} = instance(ctx.root, "anchored")

    assert {:ok, %{variant: "anchored", audit_entries: 2, belief_entries: 4}} =
             RehearsalFixture.run("anchored", opts)

    assert [marker, anchor] = Log.entries_in_dir(audit)
    assert marker["type"] == "rehearsal_fixture"
    assert marker["payload"]["disposable"] == true
    assert anchor["type"] == "belief_state_snapshot"
    assert anchor["payload"]["origin"] == "writer"
    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(audit)
    assert {:ok, %File.Stat{mode: mode}} = File.stat(Continuity.snapshot_path(audit))
    assert Bitwise.band(mode, 0o777) == 0o600

    {active, state} = restore!(audit, :rf_anchored_store)
    assert Map.keys(active) |> Enum.sort() == ~w(rehearsal/alpha rehearsal/beta rehearsal/gamma)
    assert state.beliefs["rehearsal/delta"].tombstone == true
    assert state.write_version == 6

    assert {:error, :audit_dir_not_empty} = RehearsalFixture.run("anchored", opts)
  end

  test "pre-checkpoint: checkpoint adoption guarded daemon-up, succeeds daemon-down", ctx do
    {audit, opts} = instance(ctx.root, "pre")
    cli = Keyword.put(opts, :exit_fun, fn code -> {:exit, code} end)

    assert {:ok, %{audit_entries: 2, belief_entries: 4}} =
             RehearsalFixture.run("pre-checkpoint", opts)

    refute File.exists?(Log.checkpoint_path(audit))
    assert {:error, %{reason: :checkpoint_missing}} = Log.verify_with_checkpoint(audit)

    # The guard rehearsal 8 found unpromised: even with the
    # checkpoint genuinely missing, a running daemon refuses.
    listen = listen!(opts[:socket_path])

    stderr =
      capture_io(:stderr, fn ->
        assert Cybernetic.Release.control(["adopt-audit-checkpoint"], cli) == {:exit, 1}
      end)

    assert stderr =~ "daemon_running"
    refute File.exists?(Log.checkpoint_path(audit))
    :gen_tcp.close(listen)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["adopt-audit-checkpoint"], cli) == :ok
      end)

    assert output =~ "entries=2 head_seq=2"
    assert {:ok, %{checkpoint_state: :current}} = Log.verify_with_checkpoint(audit)

    {active, state} = restore!(audit, :rf_pre_store)
    assert map_size(active) == 3
    assert state.beliefs["rehearsal/delta"].tombstone == true
  end

  test "unanchored variants: adoption succeeds, file alone restores", ctx do
    {audit, opts} = instance(ctx.root, "unanchored")
    cli = Keyword.put(opts, :exit_fun, fn code -> {:exit, code} end)

    assert {:ok, %{audit_entries: 1, belief_entries: 4, database: "empty"}} =
             RehearsalFixture.run("unanchored-snapshot", opts)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], cli) == :ok
      end)

    assert output =~ "format=2 entries=4 audit_seq=2"
    {active, state} = restore!(audit, :rf_unanchored_store)
    assert map_size(active) == 3
    assert state.beliefs["rehearsal/delta"].tombstone == true

    {audit1, opts1} = instance(ctx.root, "format1")
    cli1 = Keyword.put(opts1, :exit_fun, fn code -> {:exit, code} end)

    assert {:ok, %{audit_entries: 1, belief_entries: 3}} =
             RehearsalFixture.run("unanchored-format1", opts1)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["adopt-continuity-snapshot"], cli1) == :ok
      end)

    assert output =~ "format=1 entries=3 audit_seq=2"
    {active, _state} = restore!(audit1, :rf_format1_store)
    assert map_size(active) == 3
  end

  test "CLI: fixture success and refusal are plain; help explains every risky command", ctx do
    {_audit, opts} = instance(ctx.root, "cli")
    cli = Keyword.put(opts, :exit_fun, fn code -> {:exit, code} end)

    stderr =
      capture_io(:stderr, fn ->
        refused = Keyword.put(cli, :env, env(%{"VAOS_FLEET_REHEARSAL_FIXTURE" => nil}))
        assert Cybernetic.Release.control(["rehearse-fixture", "anchored"], refused) == {:exit, 1}
      end)

    assert stderr =~ "opt_in_required"

    capture_io(:stderr, fn ->
      assert Cybernetic.Release.control(["rehearse-fixture", "bogus"], cli) == {:exit, 2}
      assert Cybernetic.Release.control(["rehearse-fixture"], cli) == {:exit, 2}
    end)

    output =
      capture_io(fn ->
        assert Cybernetic.Release.control(["rehearse-fixture", "anchored"], cli) == :ok
      end)

    assert output =~ "variant=anchored audit_entries=2 belief_entries=4"

    help = capture_io(fn -> assert Cybernetic.Release.control(["--help"]) == :ok end)
    assert help =~ "adopt-continuity-snapshot is the one-time, daemon-down"
    assert help =~ "never a way past a mismatch"
    assert help =~ "adopt-audit-checkpoint is the"
    assert help =~ "refuses while the control socket answers"
    assert help =~ "rehearse-fixture creates one fixed, invented drill state"
    assert help =~ "explicit-disposable-only"
  end
end
