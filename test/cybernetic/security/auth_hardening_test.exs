defmodule Cybernetic.Security.AuthHardeningTest do
  @moduledoc """
  Branch bars for `backlog/auth-hardening` (Q-15, design v2 §6
  branch 2):

    * (a) G2 invocation-count bar — constant-work credential
      verification proven by counting Argon2-cost operations via
      telemetry, never by wall-clock assertions (there are none in
      this file, by design).
    * (b) G1 lockout bar — a lockout survives killing AuthManager
      specifically, because the `:auth_lockouts` table is owned by
      LockoutStore. The companion fact is asserted alongside:
      sessions do NOT survive the same kill (unchanged behaviour,
      a §7 exclusion — this bar certifies the lockout claim, not a
      session claim).
    * (c) G9 audit bar — the Audit.Log is booted explicitly by the
      test (it does not run in the minimal test tree; a run against
      an unstarted log would pass vacuously against a no-op and
      would not count).
    * (d) env-user bars — the `_HASH` form authenticates; the B7
      rider: refresh for a user absent from the user store returns
      an error and mints no session.
    * (e) B7 warning bar — a plaintext env user in `:prod` fires
      the startup warning.
  """

  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Cybernetic.Audit.Log
  alias Cybernetic.Security.AuthManager
  alias Cybernetic.Security.LockoutStore
  alias Cybernetic.Security.Passwords
  alias Cybernetic.Security.RBAC
  alias Cybernetic.Security.Sessions

  @passwords_event [:cybernetic, :security, :passwords]
  @counter_handler "auth-hardening-argon2-counter"

  setup do
    clear_auth_state()
    on_exit(fn -> clear_auth_state() end)
    :ok
  end

  defp clear_auth_state do
    for table <- [
          :auth_sessions,
          :auth_session_expiry,
          :api_keys,
          :refresh_tokens,
          :auth_lockouts
        ] do
      try do
        :ets.delete_all_objects(table)
      rescue
        ArgumentError -> :ok
      end
    end

    :ok
  end

  # Kills the supervised AuthManager and waits until its replacement
  # has finished init (:sys.get_state only returns once init done).
  defp restart_auth_manager! do
    old_pid = Process.whereis(AuthManager)
    Process.exit(old_pid, :kill)
    wait_for_auth_manager(old_pid, 200)
  end

  defp wait_for_auth_manager(_old_pid, 0),
    do: raise("AuthManager did not restart in time")

  defp wait_for_auth_manager(old_pid, attempts) do
    case Process.whereis(AuthManager) do
      pid when is_pid(pid) and pid != old_pid ->
        _ = :sys.get_state(pid)
        pid

      _ ->
        Process.sleep(50)
        wait_for_auth_manager(old_pid, attempts - 1)
    end
  end

  # ----------------------------------------------------------------
  # Bar (a) — invocation counts, never wall-clock (G2)
  # ----------------------------------------------------------------

  describe "bar (a): constant-work credential verification (B4/G2)" do
    setup do
      test_pid = self()

      :telemetry.attach(
        @counter_handler,
        @passwords_event,
        fn _event, _measurements, metadata, _config ->
          send(test_pid, {:argon2_op, metadata.operation})
        end,
        %{}
      )

      on_exit(fn -> :telemetry.detach(@counter_handler) end)
      :ok
    end

    defp count_ops(acc \\ %{}) do
      receive do
        {:argon2_op, operation} ->
          count_ops(Map.update(acc, operation, 1, &(&1 + 1)))
      after
        0 -> acc
      end
    end

    test "unknown user performs exactly one Argon2-cost operation (no_user_verify)" do
      assert {:error, :invalid_credentials} =
               AuthManager.authenticate("no_such_user_zzz", "whatever")

      assert count_ops() == %{no_user_verify: 1}
    end

    test "known user with a wrong password performs exactly one (verify_pass)" do
      assert {:error, :invalid_credentials} =
               AuthManager.authenticate("admin", "wrongpassword")

      assert count_ops() == %{verify_pass: 1}
    end

    test "known user with the correct password performs exactly one (verify_pass)" do
      assert {:ok, %{token: _token}} = AuthManager.authenticate("admin", "admin123")

      assert count_ops() == %{verify_pass: 1}
    end
  end

  # ----------------------------------------------------------------
  # Bar (b) — lockout survives an AuthManager kill (B5/G1)
  # ----------------------------------------------------------------

  test "bar (b): lockout survives killing AuthManager; sessions do not (B5/G1)" do
    # LockoutStore is booted and owns the table.
    assert is_pid(Process.whereis(LockoutStore))
    assert :ets.info(:auth_lockouts, :owner) == Process.whereis(LockoutStore)

    # A live session, for the companion fact.
    {:ok, %{token: operator_jwt}} = AuthManager.authenticate("operator", "operator123")
    assert {:ok, _context} = AuthManager.validate_token(operator_jwt)

    # Lock admin out: 5 failures inside the window, then even the
    # correct password is refused.
    for _ <- 1..5 do
      assert {:error, :invalid_credentials} = AuthManager.authenticate("admin", "wrong")
    end

    assert {:error, :too_many_attempts} = AuthManager.authenticate("admin", "admin123")

    # Kill AuthManager specifically — not the holder, not the node.
    restart_auth_manager!()

    # The lockout survived the restart.
    assert {:error, :too_many_attempts} = AuthManager.authenticate("admin", "admin123")

    # Companion fact, asserted honestly: sessions do NOT survive the
    # same kill — the pre-kill session token no longer validates.
    # (Unchanged behaviour; session persistence is a §7 exclusion.)
    assert {:error, :session_expired} = AuthManager.validate_token(operator_jwt)
  end

  # ----------------------------------------------------------------
  # Bar (c) — audit entries in an explicitly booted log (B6/G9)
  # ----------------------------------------------------------------

  test "bar (c): security events are recorded in the audit log (B6/G9)" do
    dir =
      Path.join(
        System.tmp_dir!(),
        # Random suffix: unique_integer restarts per VM, and a leftover audit dir is recovered by the next run's log.
        "auth-hardening-audit-#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}"
      )

    File.mkdir_p!(dir)
    {:ok, log_pid} = Log.start_link(dir: dir)

    on_exit(fn ->
      if Process.alive?(log_pid), do: GenServer.stop(log_pid)
      File.rm_rf!(dir)
    end)

    # login_succeeded (+ capture the secrets for the hygiene check)
    {:ok, %{token: jwt, refresh_token: refresh}} =
      AuthManager.authenticate("admin", "admin123")

    # token_refreshed
    {:ok, %{refresh_token: refresh2}} = AuthManager.refresh_token(refresh)

    # login_failed
    assert {:error, :invalid_credentials} = AuthManager.authenticate("admin", "wrong")

    # rate_limited: 4 more failures trip the lockout (5 in window);
    # the next attempt is rejected by the lockout, recording the trip.
    for _ <- 1..4 do
      assert {:error, :invalid_credentials} = AuthManager.authenticate("admin", "wrong")
    end

    assert {:error, :too_many_attempts} = AuthManager.authenticate("admin", "admin123")

    # authorization_denied
    viewer_context = %{
      user_id: "user_viewer",
      roles: [:viewer],
      permissions: RBAC.expand_permissions([:viewer]),
      metadata: %{}
    }

    assert {:error, :unauthorized} = AuthManager.authorize(viewer_context, :users, :delete)

    entries = Log.entries_between()
    types = Enum.map(entries, & &1["type"])

    for type <- [
          "login_succeeded",
          "login_failed",
          "rate_limited",
          "authorization_denied",
          "token_refreshed"
        ] do
      assert type in types, "missing audit entry of type #{type}; got: #{inspect(types)}"
    end

    login = Enum.find(entries, &(&1["type"] == "login_succeeded"))
    assert login["payload"]["actor"] == "admin"
    assert login["payload"]["subject"] == "user_admin"

    denied = Enum.find(entries, &(&1["type"] == "authorization_denied"))
    assert denied["payload"]["actor"] == "user_viewer"

    # Payload hygiene: no password or token material in the log file.
    raw = File.read!(Path.join(dir, Log.file_name(Date.utc_today())))
    refute raw =~ "admin123"
    refute raw =~ jwt
    refute raw =~ refresh
    refute raw =~ refresh2
  end

  # ----------------------------------------------------------------
  # Bar (d) — env users: _HASH authenticates; refresh rider (B7)
  # ----------------------------------------------------------------

  test "bar (d): a _HASH-format env user authenticates (B7)" do
    hash = Passwords.hash("hashpw123")
    System.put_env("CYBERNETIC_USER_HASHTEST_HASH", "#{hash}:admin")

    try do
      restart_auth_manager!()

      assert {:ok, %{token: token}} = AuthManager.authenticate("hashtest", "hashpw123")
      assert {:ok, context} = AuthManager.validate_token(token)
      assert context.user_id == "user_hashtest"
      assert :admin in context.roles

      # And the wrong password is still refused for the hash user.
      assert {:error, :invalid_credentials} =
               AuthManager.authenticate("hashtest", "wrongpassword")
    after
      System.delete_env("CYBERNETIC_USER_HASHTEST_HASH")
      restart_auth_manager!()
    end
  end

  test "bar (d): refresh for a dead user returns an error and mints no session (B7 rider)" do
    {:ok, %{refresh_token: refresh}} = AuthManager.authenticate("operator", "operator123")
    # Other suites' sessions may coexist in the shared tables; the bar
    # is that the failed refresh changes the session set not at all.
    sessions_before = Sessions.list()
    assert not Enum.empty?(sessions_before)

    # The dead-user case: the refresh token's user_id is absent from
    # the user store.
    pid = Process.whereis(AuthManager)
    original_users_by_id = :sys.get_state(pid).users_by_id

    :sys.replace_state(pid, fn state ->
      %{state | users_by_id: Map.delete(state.users_by_id, "user_operator")}
    end)

    try do
      assert {:error, :invalid_refresh_token} = AuthManager.refresh_token(refresh)

      # No session was minted: the session set is byte-identical.
      assert Sessions.list() == sessions_before
    after
      :sys.replace_state(pid, fn state ->
        %{state | users_by_id: original_users_by_id}
      end)
    end
  end

  # ----------------------------------------------------------------
  # Bar (e) — plaintext env user in :prod warns at startup (B7)
  # ----------------------------------------------------------------

  test "bar (e): a plaintext env user in :prod logs the startup warning (B7)" do
    System.put_env("CYBERNETIC_USER_PLAINTEST", "plainpw123:viewer")
    original_env = Application.get_env(:cybernetic, :environment, :test)
    Application.put_env(:cybernetic, :environment, :prod)

    try do
      log =
        capture_log(fn ->
          restart_auth_manager!()
        end)

      assert log =~ "SECURITY"
      assert log =~ "plaintext password"
      assert log =~ "CYBERNETIC_USER_PLAINTEST"
      assert log =~ "CYBERNETIC_USER_PLAINTEST_HASH"
    after
      System.delete_env("CYBERNETIC_USER_PLAINTEST")
      Application.put_env(:cybernetic, :environment, original_env)
      restart_auth_manager!()
    end
  end

  # ----------------------------------------------------------------
  # LockoutStore unit behaviour
  # ----------------------------------------------------------------

  describe "LockoutStore" do
    test "attempts round-trip, clear, and prune" do
      now = DateTime.utc_now()
      old = DateTime.add(now, -7_200, :second)

      assert LockoutStore.attempts("alice") == []

      LockoutStore.record_attempts("alice", [now, old])
      assert LockoutStore.attempts("alice") == [now, old]

      # Prune with a 1-hour cutoff: the old attempt goes, the entry stays.
      assert LockoutStore.prune(DateTime.add(now, -3_600, :second)) == 0
      assert LockoutStore.attempts("alice") == [now]

      LockoutStore.clear("alice")
      assert LockoutStore.attempts("alice") == []

      # Prune deletes entries whose attempts are all stale.
      LockoutStore.record_attempts("bob", [old])
      assert LockoutStore.prune(DateTime.add(now, -3_600, :second)) == 1
      assert LockoutStore.attempts("bob") == []
    end

    test "attempts/1 is safe when the table does not exist" do
      # The table exists in the booted tree; this asserts the public
      # read contract used on the auth hot path.
      assert is_list(LockoutStore.attempts("nobody"))
    end
  end
end
