# WC backlog probe P1 — Q-15/B4/B5/B7-rider executions.
# Run: MIX_ENV=test mix run --no-start <this file> (in built tree @7a26d98)
alias Cybernetic.Security.{AuthManager, Sessions}

IO.inspect(function_exported?(Argon2, :no_user_verify, 0), label: "Argon2.no_user_verify/0 exported")
{t, _} = :timer.tc(fn -> Argon2.no_user_verify() end)
IO.inspect(div(t, 1000), label: "no_user_verify cost (ms)")

{:ok, _} = Application.ensure_all_started(:fuse)
System.put_env("CYBERNETIC_USER_ALICE", "correct-horse-battery:admin")
{:ok, pid} = AuthManager.start_link([])
IO.inspect(Process.alive?(pid), label: "AuthManager alive")

IO.puts("\n== B4: timing, unknown user vs known user / wrong password (3 reps each) ==")
for _ <- 1..3 do
  {tu, ru} = :timer.tc(fn -> AuthManager.authenticate("mallory", "whatever", nil) end)
  {tk, rk} = :timer.tc(fn -> AuthManager.authenticate("alice", "wrong-password", nil) end)
  IO.inspect({div(tu, 1000), ru, div(tk, 1000), rk}, label: "{unknown ms, result, known ms, result}")
end

IO.puts("\n== B5: who owns the Sessions ETS tables? Do they survive AuthManager death? ==")
IO.inspect(:ets.info(:auth_sessions, :owner) == pid, label: ":auth_sessions owner == AuthManager pid")
IO.inspect(:ets.info(:auth_sessions, :named_table), label: "named_table")
Process.unlink(pid)
Process.exit(pid, :kill)
Process.sleep(200)
IO.inspect(:ets.info(:auth_sessions), label: ":auth_sessions after AuthManager kill")

IO.puts("\n== B7 rider: refresh token for a user absent from users_by_id ==")
{:ok, pid2} = AuthManager.start_link([])
ghost = %{id: "ghost_user", username: "ghost_user", roles: [:viewer]}
Sessions.create(ghost, "fake-jwt", "ghost-refresh-token", nil)
IO.inspect(AuthManager.refresh_token("ghost-refresh-token"), label: "refresh(ghost) result")
IO.inspect(pid2, label: "authmanager2")
IO.puts("\nDONE")
