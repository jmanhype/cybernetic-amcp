# WC backlog probe P1b — B7 rider via the public GenServer callback.
# Tables owned by this script (Sessions.init_tables from the caller), so
# Sessions.create/4 writes are legal; AuthManager.handle_call/3 is a public
# callback — invoke it with a state whose users_by_id lacks the token's user.
alias Cybernetic.Security.{AuthManager, Sessions}

{:ok, _} = Application.ensure_all_started(:fuse)
:ok = Sessions.init_tables()

ghost = %{id: "ghost_user", username: "ghost_user", roles: [:admin]}
Sessions.create(ghost, "fake-jwt", "ghost-refresh-token", nil)
IO.inspect(Sessions.lookup_refresh_token("ghost-refresh-token"), label: "lookup(ghost token)")

state = %{users_by_id: %{}, users: %{}, failed_attempts: %{}, rate_limits: %{}}
result = AuthManager.handle_call({:refresh_token, "ghost-refresh-token"}, {self(), make_ref()}, state)
IO.inspect(result |> elem(1), label: "handle_call refresh reply (elem 1)")

case result do
  {:reply, {:ok, %{token: jwt}}, _} ->
    IO.inspect(AuthManager.verify_token(jwt), label: "verify minted JWT")

  other ->
    IO.inspect(other, label: "full result")
end

IO.puts("DONE")
