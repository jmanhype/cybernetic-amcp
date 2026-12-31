defmodule Cybernetic.RehearsalFixture do
  @moduledoc """
  Disposable-only rehearsal fixture (`bin/fleet-control
  rehearse-fixture <variant>`; RUN.md section 8).

  The continuity and adoption legs — anchored snapshot,
  pre-checkpoint chain, unanchored pre-anchoring snapshot —
  cannot be drilled on a fresh observe instance, because no
  pass has run and the docs (rightly) forbid hand-editing a
  checkpoint or forging a snapshot. This command creates
  exactly those states, from scratch, in an instance that
  provably holds nothing else, so an operator can rehearse
  the success legs before the day a real legacy or wiped
  instance needs them. It is a drill fixture, not a seeding
  or repair tool, and it is built to be useless as one:

  - **No arbitrary input.** The only argument is a
    whitelisted variant name. Beliefs, audit records, and
    payloads are fixed, invented, and labelled
    (`rehearsal_fixture` is the first audit record of every
    variant, so a fixture chain identifies itself forever;
    a marker file could be deleted, a chained record
    cannot). There is no way to name a belief, a hash, a
    sequence, a path, or a record type.
  - **Explicit opt-in.** `VAOS_FLEET_REHEARSAL_FIXTURE` must
    be exactly `explicit-disposable-only` for the one
    command; RUN.md has the operator set it inline, never
    in the env file.
  - **Empty instance or refusal.** The audit directory must
    exist, be absolute, not a symlink, and be completely
    empty; no head checkpoint may exist beside it; the
    belief database (the kit's only table) must hold zero
    rows. Nothing is ever deleted, overwritten, or adopted
    here: legacy variants are created in that empty
    instance, never derived from existing state, so this
    can never bless a real corrupt chain, remove a real
    checkpoint or anchor, or forge an anchor over real
    beliefs — any real state at all refuses first.
  - **Disposable configuration or refusal.** The daemon
    must be down (the configured control socket must not
    answer, and no log or store may run in this VM);
    exactly one repository, both segments named
    `vaos-rehearsal-*`, with the owner agreeing; every
    category observe or off; an interval of at least
    24 hours, so a booted drill cannot timer-poll; and no
    token, model key, producing or tool grant, trigger,
    bus, admission/trust flag, or remote distribution in
    the environment. A real instance's env fails several
    of these at once.

  Threat model, plainly: anyone who can run this already
  holds the release `eval` and write access to the state,
  which is strictly more authority than this command
  exercises — the guards are against accident and casual
  misuse, and against this command ever becoming the
  documented way to touch real state. They do not make a
  hostile host owner safe; nothing local does (RUN.md
  section 5). The fixture lives in the release rather than
  a `tools/` eval script so the guards are unit-tested with
  the code they guard and the packaged command is the
  tested command.

  Variants, each its own throwaway instance:

  - `anchored` — beliefs (three active, one rewritten, one
    tombstone) seeded through the real `BeliefSet`
    write-through, then `Continuity.write_snapshot/1`
    anchors the format-2 file by the ordinary writer code.
    Database current; the backup/restore drill.
  - `pre-checkpoint` — the same seeded database and
    snapshot, but the two fixed audit records (fixture
    marker, writer-shaped snapshot anchor) are written as
    a chain with no head checkpoint, because the ordinary
    append always checkpoints. Boot refuses
    `:checkpoint_missing` until `adopt-audit-checkpoint`.
  - `unanchored-snapshot` — checkpointed chain holding
    only the fixture marker, a format-2 snapshot no anchor
    carries, and an empty database (the store is seeded
    in memory only), so `adopt-continuity-snapshot` then
    boot restores the beliefs from the file alone.
  - `unanchored-format1` — the same, with the format-1 file
    older kits wrote (active beliefs only; the tombstone
    is lost, as it always was).

  The legacy snapshot bytes are the store's own
  `export_state/1` in the writer's format-2 envelope (or
  format 1's), duplicated here in two lines because the
  writer deliberately has no unanchored mode; the adoption
  tests fail if the shapes ever drift. A failure part-way
  leaves the partial disposable state where it is and says
  so — discard the instance; this command deletes nothing.
  """

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.CRDT.{BeliefSet, BeliefSnapshot}
  alias Cybernetic.VSM.Node.Continuity

  @opt_in "explicit-disposable-only"
  @variants ~w(anchored pre-checkpoint unanchored-snapshot unanchored-format1)
  @min_interval_ms 86_400_000
  @store __MODULE__.Store

  # Non-empty anywhere here means this is not a disposable
  # observe drill: credentials, grants, triggers, buses,
  # enabling flags, remote distribution. Names only are ever
  # reported, never values. RELEASE_COOKIE is deliberately
  # absent: rel/env.sh.eex always mints an ephemeral one in
  # distribution-none mode; distribution itself and the
  # remote opt-in are the guards.
  @forbidden_env ~w(
    GITHUB_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY
    EMBEDDINGS_API_KEY TOGETHER_API_KEY VAOS_FLEET_MODEL_API_KEY
    VAOS_API_SECRET AMQP_URL CYBERNETIC_HMAC_SECRET
    SDLC_FLEET_PRODUCING_REPOS SDLC_FLEET_TOOL_ACQUISITION_REPOS
    SDLC_FLEET_WORKFLOW_REPO SDLC_FLEET_CHECKOUT_DIR
    SDLC_FLEET_EVIDENCE_DIR SDLC_NODE_BUS FLEET_TRIGGER_EVENT
    FLEET_TRIGGER_JSON FLEET_CONTROL VAOS_KERNEL_BASE_URL
    VAOS_FLEET_LEDGER_STORE_PATH SECRET_KEY_BASE
    JWT_SECRET VAOS_FLEET_ADMISSION_ENABLED
    VAOS_FLEET_TRUST_LOOP_ENABLED VAOS_FLEET_REMOTE_DISTRIBUTION
  )

  @doc "The whitelisted variant names, in drill order."
  @spec variants() :: [String.t()]
  def variants, do: @variants

  @doc """
  Create one fixture variant in the configured empty
  instance. Returns `{:ok, info}` or `{:error, reason}`
  with a plain atom (or `{:forbidden_env_present, name}`);
  a refusal writes nothing.

  Options are hermetic-test seams only — the CLI passes
  none of them beyond the audit directory and socket it
  resolved: `:audit_dir`, `:socket_path`, `:env` (a map
  replacing the process environment), `:repo_fun`,
  `:belief_row_count_fun`, `:persistence`.
  """
  @spec run(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def run(variant, opts \\ []) do
    env = Keyword.get(opts, :env) || System.get_env()
    audit_dir = Keyword.get(opts, :audit_dir)
    socket = Keyword.get(opts, :socket_path)

    with :ok <- check_variant(variant),
         :ok <- check_opt_in(env),
         :ok <- check_env(env),
         :ok <- check_daemon_down(socket),
         :ok <- check_empty_audit(audit_dir) do
      with_repo(opts, fn -> create(variant, audit_dir, opts) end)
    end
  end

  # -- guards ------------------------------------------------

  defp check_variant(variant) when variant in @variants, do: :ok
  defp check_variant(_other), do: {:error, :unknown_variant}

  defp check_opt_in(env) do
    if env["VAOS_FLEET_REHEARSAL_FIXTURE"] == @opt_in,
      do: :ok,
      else: {:error, :opt_in_required}
  end

  defp check_env(env) do
    with :ok <- check_forbidden(env),
         :ok <- check_distribution(env),
         {:ok, repo} <- check_repo(env),
         :ok <- check_interval(env) do
      check_accept_modes(env, repo)
    end
  end

  defp check_forbidden(env) do
    case Enum.find(@forbidden_env, &(env[&1] not in [nil, ""])) do
      nil -> :ok
      name -> {:error, {:forbidden_env_present, name}}
    end
  end

  defp check_distribution(env) do
    if env["RELEASE_DISTRIBUTION"] in [nil, "", "none"],
      do: :ok,
      else: {:error, :distribution_not_off}
  end

  # Exactly one repository, invented by construction: both
  # segments carry the rehearsal prefix, and the configured
  # owner is that owner. A real repository config refuses.
  defp check_repo(env) do
    repo = env["SDLC_FLEET_REPOS"] || ""

    with [owner, _name] <- String.split(repo, "/"),
         true <-
           Regex.match?(
             ~r/\Avaos-rehearsal-[a-z0-9][a-z0-9-]*\/vaos-rehearsal-[a-z0-9][a-z0-9-]*\z/,
             repo
           ),
         true <- env["SDLC_FLEET_OWNER"] == owner do
      {:ok, repo}
    else
      _other -> {:error, :repo_not_rehearsal}
    end
  end

  defp check_interval(env) do
    case Integer.parse(env["SDLC_FLEET_INTERVAL_MS"] || "") do
      {ms, ""} when ms >= @min_interval_ms -> :ok
      _other -> {:error, :interval_too_short}
    end
  end

  defp check_accept_modes(env, repo) do
    modes =
      (env["SDLC_FLEET_ACCEPT_MODES"] || "")
      |> String.split(",", trim: true)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    valid? =
      Enum.all?(modes, fn entry ->
        Regex.match?(
          ~r/\A#{Regex.escape(repo)}#(triage|reviewer|tester|coder|tool)=(observe|off)\z/,
          entry
        )
      end)

    if valid?, do: :ok, else: {:error, :accept_modes_not_observe}
  end

  defp check_daemon_down(socket) do
    cond do
      Process.whereis(Log) != nil ->
        {:error, :audit_log_running}

      Process.whereis(BeliefSet) != nil ->
        {:error, :belief_store_running}

      not (is_binary(socket) and Path.type(socket) == :absolute) ->
        {:error, :control_socket_required}

      socket_answering?(socket) ->
        {:error, :daemon_running}

      true ->
        :ok
    end
  end

  # Same best-effort connect the adoption commands use: a
  # daemon on another socket is the operator's to rule out.
  defp socket_answering?(path) do
    case :gen_tcp.connect({:local, String.to_charlist(path)}, 0, [:binary, active: false], 1_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      {:error, _reason} ->
        false
    end
  end

  # Completely empty, checkpoint included: any file at all —
  # audit, snapshot, temp, stray — is state this command
  # will not touch.
  defp check_empty_audit(dir) do
    cond do
      not (is_binary(dir) and Path.type(dir) == :absolute) ->
        {:error, :audit_dir_required}

      not match?({:ok, %File.Stat{type: :directory}}, File.lstat(dir)) ->
        {:error, :audit_dir_required}

      File.ls(dir) != {:ok, []} ->
        {:error, :audit_dir_not_empty}

      not match?({:error, :enoent}, File.lstat(Log.checkpoint_path(dir))) ->
        {:error, :checkpoint_present}

      true ->
        :ok
    end
  end

  # -- creation (fixed invented data only) -------------------

  defp with_repo(opts, fun) do
    case Keyword.get(opts, :repo_fun) do
      nil ->
        {:ok, result, _started} =
          Ecto.Migrator.with_repo(Cybernetic.Repo, fn _repo -> fun.() end)

        result

      repo_fun ->
        repo_fun.(fun)
    end
  end

  defp create(variant, audit_dir, opts) do
    row_count =
      Keyword.get(opts, :belief_row_count_fun, fn ->
        Cybernetic.Repo.aggregate(BeliefSnapshot, :count)
      end)

    count =
      try do
        row_count.()
      rescue
        _exception -> :unavailable
      catch
        :exit, _reason -> :unavailable
      end

    case {count, check_empty_audit(audit_dir)} do
      {0, :ok} ->
        try do
          build(variant, audit_dir, opts)
        rescue
          _exception -> {:error, :fixture_failed_discard_instance}
        catch
          :exit, _reason -> {:error, :fixture_failed_discard_instance}
        end

      {:unavailable, _} ->
        {:error, :database_unavailable}

      {_rows, {:error, _} = error} ->
        error

      _other ->
        {:error, :belief_database_not_empty}
    end
  end

  defp build(variant, audit_dir, opts) do
    # Anchored and pre-checkpoint seed the database through
    # the real write-through; the unanchored variants seed
    # memory only, so adoption plus boot proves the file
    # alone restores. The test seam can only turn
    # persistence off, never on for an unanchored variant
    # beyond what the CLI would do.
    persistence =
      variant in ["anchored", "pre-checkpoint"] and
        Keyword.get(opts, :persistence, true) != false

    {:ok, store} =
      BeliefSet.start_link(
        name: @store,
        node_id: Cybernetic.Intelligence.NodeIdentity.id(),
        sync: false,
        persistence: persistence
      )

    try do
      seed_beliefs()
      finish(variant, audit_dir, persistence)
    after
      GenServer.stop(store)
    end
  end

  defp seed_beliefs do
    note = fn n -> %{"fixture" => "vaos-fleet-rehearsal-v1", "n" => n} end
    :ok = BeliefSet.add("rehearsal/alpha", note.(1), server: @store, confidence: 0.9)
    :ok = BeliefSet.add("rehearsal/beta", note.(2), server: @store, confidence: 0.75)
    :ok = BeliefSet.add("rehearsal/beta", note.(3), server: @store, confidence: 0.8)
    :ok = BeliefSet.add("rehearsal/gamma", note.(4), server: @store, confidence: 0.6)
    :ok = BeliefSet.add("rehearsal/delta", note.(5), server: @store, confidence: 0.5)
    :ok = BeliefSet.remove("rehearsal/delta", server: @store)
    :ok
  end

  defp marker(variant),
    do: %{"variant" => variant, "disposable" => true, "fixture" => "vaos-fleet-rehearsal-v1"}

  defp finish("anchored" = variant, audit_dir, persistence) do
    with_log(audit_dir, fn ->
      {:ok, 1} = Log.record_sync(:rehearsal_fixture, marker(variant))
      :ok = Continuity.write_snapshot(audit_dir, server: @store)
    end)

    :ok = File.chmod(Continuity.snapshot_path(audit_dir), 0o600)
    {:ok, info} = Log.verify_with_checkpoint(audit_dir)
    {:ok, report(variant, info.entries, 4, persistence)}
  end

  defp finish("pre-checkpoint" = variant, audit_dir, persistence) do
    binary = format2_binary()
    :ok = write_owner_only(Continuity.snapshot_path(audit_dir), binary)

    anchor = %{
      "sha256" => :crypto.hash(:sha256, binary) |> Base.encode16(case: :lower),
      "format" => 2,
      "entries" => 4,
      "bytes" => byte_size(binary),
      "origin" => "writer"
    }

    :ok =
      write_chain_without_checkpoint(audit_dir, [
        {"rehearsal_fixture", marker(variant)},
        {"belief_state_snapshot", anchor}
      ])

    {:ok, info} = Log.verify_dir(audit_dir, allow_unanchored_newest: true)
    {:ok, report(variant, info.entries, 4, persistence)}
  end

  defp finish(variant, audit_dir, persistence)
       when variant in ["unanchored-snapshot", "unanchored-format1"] do
    with_log(audit_dir, fn ->
      {:ok, 1} = Log.record_sync(:rehearsal_fixture, marker(variant))
    end)

    {binary, entries} =
      if variant == "unanchored-format1" do
        active =
          BeliefSet.get_all(server: @store)
          |> Enum.sort_by(fn {id, _entry} -> id end)
          |> Enum.map(fn {id, entry} ->
            %{id: id, value: entry.value, confidence: entry.confidence}
          end)

        {:erlang.term_to_binary(%{
           format: 1,
           written_at: DateTime.utc_now(),
           entries: active
         }), length(active)}
      else
        {format2_binary(), 4}
      end

    :ok = write_owner_only(Continuity.snapshot_path(audit_dir), binary)
    {:ok, info} = Log.verify_with_checkpoint(audit_dir)
    {:ok, report(variant, info.entries, entries, persistence)}
  end

  defp report(variant, audit_entries, belief_entries, persistence) do
    %{
      variant: variant,
      audit_entries: audit_entries,
      belief_entries: belief_entries,
      database: if(persistence, do: "seeded", else: "empty")
    }
  end

  defp with_log(audit_dir, fun) do
    {:ok, log} = Log.start_link(dir: audit_dir)

    try do
      fun.()
    after
      GenServer.stop(log)
    end
  end

  # The writer's format-2 envelope over the store's own
  # exported state (see the moduledoc: the writer has no
  # unanchored mode, deliberately).
  defp format2_binary do
    state = BeliefSet.export_state(server: @store)
    :erlang.term_to_binary(Map.merge(%{format: 2, written_at: DateTime.utc_now()}, state))
  end

  # The one chain the ordinary append cannot make: fixed
  # records, genesis-linked with the log's own hash, no
  # checkpoint written. Reachable only past every guard
  # above, into a directory proven empty.
  defp write_chain_without_checkpoint(audit_dir, records) do
    now = DateTime.utc_now()
    ts = DateTime.to_iso8601(now)

    {lines, _seq, _prev} =
      Enum.reduce(records, {[], 0, "GENESIS"}, fn {type, payload}, {lines, seq, prev} ->
        seq = seq + 1
        hash = Log.entry_hash(seq, ts, type, payload, prev)

        entry = %{
          "seq" => seq,
          "ts" => ts,
          "type" => type,
          "payload" => payload,
          "prev_hash" => prev,
          "hash" => hash
        }

        {lines ++ [Jason.encode!(entry) <> "\n"], seq, hash}
      end)

    write_owner_only(
      Path.join(audit_dir, Log.file_name(DateTime.to_date(now))),
      Enum.join(lines)
    )
  end

  defp write_owner_only(path, binary) do
    with {:ok, io} <- File.open(path, [:write, :exclusive, :raw]),
         :ok <- File.chmod(path, 0o600),
         :ok <- :file.write(io, binary),
         :ok <- :file.sync(io) do
      File.close(io)
    end
  end
end
