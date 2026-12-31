defmodule Cybernetic.Workloads.SDLC.CommitExecutor do
  @moduledoc """
  UNI-073v commit executor (Jay ruling 2026-12-16:
  decision-level auto-promotion is NOT accepted).

  Turns an `:auto_promotable` decision into a real
  local commit: verified patch + fresh approved
  envelope receipt for `commit_local` + hygiene pass
  → commit on a new `vaos/promote-…` branch in the
  configured promotion checkout, commit hash read
  back. No push, no merge, no PR — those remain
  envelope-denied (B4 ruling).

  Fail-closed at every step:

    * gate status must be `:verified`;
    * hygiene verdict must be `:pass` — a
      `:human_required` hygiene flag never executes;
    * the receipt must re-validate
      (`EnvelopePolicy.validate_receipt/1`), name
      exactly `commit_local` (unknown actions refuse),
      verdict `approved`, the exact configured repo
      and envelope hash, and be fresh
      (`age <= max_age_seconds`, default 3600) —
      stale/missing/malformed refuses;
    * the checkout must be a real `.git` directory,
      clean tree, on a named branch; a dirty or
      detached checkout refuses untouched;
    * the promotion branch must not already exist
      (no silent overwrite of a prior promotion);
    * changed paths must be relative and inside the
      checkout; only those paths are staged.

  All git calls go through `HostGit.run/2` (hooks,
  fsmonitor, credential helpers, external diff and
  ext transport neutralized; inherited `GIT_*`
  scrubbed). The promotion checkout is a dedicated
  clone with no remotes; the executor never fetches
  or pushes. On any failure after branch creation
  the checkout is reset to the base commit, the
  base branch is restored, and the promotion branch
  is deleted — a failed promotion leaves no partial
  state. On success the base branch is restored and
  the promotion branch remains for human merge
  review (merge itself stays envelope-denied).
  """

  alias Cybernetic.Trust.EnvelopePolicy
  alias Cybernetic.Workloads.SDLC.HostGit

  @type result :: %{
          branch: String.t(),
          commit: String.t(),
          base: String.t(),
          files: [String.t()]
        }

  @doc """
  Execute one promotion commit.

  Required opts (map): `:checkout_path`, `:patch`,
  `:item_id`, `:files_changed`, `:receipt`,
  `:gate_status`, `:hygiene_verdict`, `:repo`,
  `:envelope_hash`. Optional: `:max_age_seconds`
  (default 3600), `:now` (unix seconds, tests).
  """
  @spec execute(map()) :: {:ok, result()} | {:error, term()}
  def execute(opts) when is_map(opts) do
    # Serialize promotions per checkout: concurrent
    # invocations cannot interleave branch/commit/
    # rollback on the same tree.
    lock = {{:vaos_commit_executor, Map.get(opts, :checkout_path)}, self()}

    :global.trans(lock, fn -> do_execute(opts) end)
  end

  defp do_execute(opts) do
    with :ok <- check_gate(opts),
         :ok <- check_receipt(opts),
         :ok <- check_paths(opts),
         {:ok, base_branch, base} <- check_checkout(opts),
         :ok <- check_declared_ownership(opts) do
      branch = branch_name(opts)

      case HostGit.run(["show-ref", "--verify", "--quiet", "refs/heads/" <> branch],
             opts.checkout_path
           ) do
        {_, 0} -> {:error, :branch_exists}
        _ -> commit_on_branch(opts, branch, base_branch, base)
      end
    end
  end

  defp check_gate(%{gate_status: :verified, hygiene_verdict: :pass}), do: :ok
  defp check_gate(%{gate_status: :verified}), do: {:error, :hygiene_not_pass}
  defp check_gate(_opts), do: {:error, :gate_not_verified}

  defp check_receipt(opts) do
    receipt = Map.get(opts, :receipt)
    {audit_seq, receipt} =
      if is_map(receipt), do: Map.pop(receipt, "audit_seq"), else: {nil, receipt}
    now = Map.get(opts, :now) || System.os_time(:second)
    max_age = Map.get(opts, :max_age_seconds, 3600)

    cond do
      not is_map(receipt) ->
        {:error, :receipt_missing}

      EnvelopePolicy.validate_receipt(receipt) != :ok ->
        {:error, :receipt_invalid}

      receipt["action"] != "commit_local" ->
        {:error, :unknown_action}

      receipt["verdict"] != "approved" ->
        {:error, :receipt_not_approved}

      receipt["repo"] != Map.get(opts, :repo) ->
        {:error, :receipt_repo_mismatch}

      receipt["envelope_hash"] != Map.get(opts, :envelope_hash) ->
        {:error, :receipt_envelope_mismatch}

      true ->
        case DateTime.from_iso8601(receipt["decided_at"] || "") do
          {:ok, decided_at, _} ->
            age = now - DateTime.to_unix(decided_at)

            cond do
              not (age >= -60 and age <= max_age) ->
                {:error, :receipt_stale}

              Map.get(opts, :require_audit_provenance, false) ->
                check_audit_provenance(receipt, audit_seq)

              true ->
                :ok
            end

          _ ->
            {:error, :receipt_invalid}
        end
    end
  end

  # Receipt provenance: the receipt hash is unkeyed,
  # so authenticity comes from the hash-chained audit
  # log — the whole chain must verify, and the
  # envelope_policy_decision entry at audit_seq must
  # carry the same decision_id, receipt_hash,
  # envelope_hash, action, repo and verdict plus the
  # daemon-stamped source/method/actor/verification
  # fields. A forged
  # or modified feed file has no matching chain entry
  # and refuses. Audit log down refuses too.
  defp check_audit_provenance(receipt, audit_seq) when is_integer(audit_seq) do
    with {:ok, _chain} <- Cybernetic.Audit.Log.verify_chain(),
         entries = Cybernetic.Audit.Log.entries_between(),
         entry when is_map(entry) <-
           Enum.find(entries, fn e ->
             e["seq"] == audit_seq and
               e["type"] == "envelope_policy_decision" and
               get_in(e, ["payload", "decision_id"]) == receipt["decision_id"]
           end),
         payload = entry["payload"],
         true <- payload["receipt_hash"] == receipt["receipt_hash"],
         true <- payload["envelope_hash"] == receipt["envelope_hash"],
         true <- payload["action"] == receipt["action"],
         true <- payload["repo"] == receipt["repo"],
         true <- payload["verdict"] == receipt["verdict"],
         true <- payload["source"] == "unix_socket",
         true <- payload["method"] == "hmac_sha256",
         true <- payload["actor"] == "local_operator",
         true <- payload["envelope_verification"] == "fleet_control_cli_local" do
      :ok
    else
      _ -> {:error, :receipt_provenance}
    end
  end

  defp check_audit_provenance(_receipt, _audit_seq), do: {:error, :receipt_provenance}

  # A declared path that exists but is not tracked
  # (ignored/untracked) refuses before mutation:
  # git apply could modify it and rollback could not
  # restore original bytes it never owned.
  defp check_declared_ownership(opts) do
    path = opts.checkout_path

    Enum.reduce_while(opts.files_changed, :ok, fn file, :ok ->
      exists = match?({:ok, _}, File.lstat(Path.join(path, file)))

      tracked =
        case HostGit.run(["ls-files", "--error-unmatch", "--", ":(literal)" <> file], path) do
          {_, 0} -> true
          _ -> false
        end

      if exists and not tracked,
        do: {:halt, {:error, :untracked_declared_file}},
        else: {:cont, :ok}
    end)
  end

  defp check_paths(opts) do
    files = Map.get(opts, :files_changed)

    cond do
      not is_list(files) or files == [] ->
        {:error, :no_files_changed}

      not Enum.all?(files, &safe_path?/1) ->
        {:error, :unsafe_path}

      patch_paths(opts.patch) != Enum.sort(files) ->
        {:error, :patch_files_mismatch}

      true ->
        :ok
    end
  end

  # The patch's actual changed paths (both sides of
  # every diff header, /dev/null excluded) must equal
  # the declared files_changed set exactly — an
  # undeclared tracked or untracked path refuses
  # before any mutation, so staging only declared
  # paths can never leave patch residue behind.
  defp patch_paths(patch) when is_binary(patch) do
    patch
    |> String.split("\n")
    |> Enum.flat_map(fn line ->
      cond do
        match = Regex.run(~r{^diff --git a/(.+) b/(.+)$}, line) ->
          tl(match)

        # Traditional unified-diff sections (no
        # diff --git header) are also accepted by
        # git apply; their ---/+++ paths count too.
        match = Regex.run(~r{^(?:---|\+\+\+) ([^\t]+)}, line) ->
          [match |> List.last() |> String.trim() |> strip_diff_prefix()]

        true ->
          []
      end
    end)
    |> Enum.reject(&(&1 == "/dev/null"))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp strip_diff_prefix("a/" <> path), do: path
  defp strip_diff_prefix("b/" <> path), do: path
  defp strip_diff_prefix(path), do: path

  defp patch_paths(_other), do: []

  defp safe_path?(path) when is_binary(path) do
    path != "" and Path.type(path) == :relative and
      not String.contains?(path, "..") and
      not String.starts_with?(path, ".git/")
  end

  defp safe_path?(_other), do: false

  defp check_checkout(opts) do
    path = Map.get(opts, :checkout_path)

    with true <- is_binary(path),
         {:ok, %File.Stat{type: :directory}} <- File.lstat(Path.join(path, ".git")),
         :ok <- check_checkout_fence(path),
         {status, 0} <- HostGit.run(["status", "--porcelain"], path),
         true <- String.trim(status) == "",
         {branch, 0} <- HostGit.run(["symbolic-ref", "--short", "HEAD"], path),
         {base, 0} <- HostGit.run(["rev-parse", "HEAD"], path) do
      {:ok, String.trim(branch), String.trim(base)}
    else
      _ -> {:error, :checkout_not_clean}
    end
  end

  # HostGit fence for this caller: the promotion
  # checkout is a dedicated clone, never sanitized in
  # place (it must keep its history), so instead the
  # executor refuses any checkout carrying remotes or
  # target-controlled driver config (filter/diff/merge
  # clean/smudge/process/textconv/command) before the
  # first mutating git call. Hooks/fsmonitor/pager/
  # credential surfaces are neutralized by HostGit.run
  # overrides on every call.
  defp check_checkout_fence(path) do
    with {remotes, 0} <- HostGit.run(["remote"], path),
         true <- String.trim(remotes) == "",
         {_drivers, 1} <-
           HostGit.run(
             [
               "config",
               "--get-regexp",
               "^(filter|diff|merge)\\..*\\.(clean|smudge|process|textconv|command)$"
             ],
             path
           ) do
      :ok
    else
      _ -> {:error, :checkout_fence}
    end
  end

  @doc """
  Deterministic promotion branch for an item+patch,
  so the pre-commit audit intent can name the exact
  branch and patch hash before the commit exists.
  """
  def promotion_branch(item_id, patch) do
    item =
      item_id
      |> to_string()
      |> String.replace(~r/[^A-Za-z0-9._-]/, "-")
      |> String.slice(0, 40)

    sha =
      :crypto.hash(:sha256, patch)
      |> Base.encode16(case: :lower)
      |> String.slice(0, 8)

    "vaos/promote-#{item}-#{sha}"
  end

  defp branch_name(opts), do: promotion_branch(opts.item_id, opts.patch)

  @doc """
  Pre-intent ownership check: checkout fence-clean
  and promotion branch absent, returning the base
  commit the intent must record. Intent is only
  recorded after this passes, so recovery can tell
  a branch this invocation created from a
  pre-existing one.
  """
  def promotion_preflight(checkout_path, branch) do
    with {:ok, base_branch, base} <-
           check_checkout(%{checkout_path: checkout_path}),
         {_, rc} when rc != 0 <-
           HostGit.run(
             ["show-ref", "--verify", "--quiet", "refs/heads/" <> branch],
             checkout_path
           ) do
      {:ok, %{base: base, base_branch: base_branch}}
    else
      {_, 0} -> {:error, :branch_exists}
      _ -> {:error, :checkout_not_clean}
    end
  end

  @doc """
  Read a promotion branch for crash reconciliation:
  {:ok, %{commit, parent, head}} when the branch
  exists, :absent when it does not, {:error, _}
  otherwise. Fence-checked like every checkout read.
  """
  def promotion_tip(checkout_path, branch) do
    with :ok <- check_checkout_fence(checkout_path),
         {head, 0} <- HostGit.run(["rev-parse", "HEAD"], checkout_path) do
      case HostGit.run(["rev-parse", "--verify", "--quiet", "refs/heads/" <> branch], checkout_path) do
        {tip, 0} ->
          commit = String.trim(tip)

          parent =
            case HostGit.run(["rev-parse", "--verify", "--quiet", commit <> "^"], checkout_path) do
              {parent, 0} -> String.trim(parent)
              _ -> nil
            end

          with {files, 0} <-
                 if(parent,
                   do: HostGit.run(["diff", "--name-only", parent, commit], checkout_path),
                   else: {"", 0}
                 ),
               {meta, 0} <-
                 HostGit.run(
                   ["log", "-1", "--format=%ae%n%B", commit],
                   checkout_path
                 ) do
            [author | message] = String.split(meta, "\n", parts: 2)

            {:ok,
             %{
               commit: commit,
               parent: parent,
               head: String.trim(head),
               files: files |> String.split("\n", trim: true) |> Enum.sort(),
               author_email: String.trim(author),
               message: message |> List.first("") |> String.trim()
             }}
          else
            _ -> {:error, :promotion_tip_unreadable}
          end

        _ ->
          :absent
      end
    else
      _ -> {:error, :promotion_tip_unreadable}
    end
  end

  @doc """
  Restore checkout to recorded base branch after a
  crash left HEAD on the promotion commit. Verifies
  base branch tip is intent base and tree clean
  before/after checkout.
  """
  def restore_base(checkout_path, base_branch, base) do
    with :ok <- check_checkout_fence(checkout_path),
         {status, 0} <- HostGit.run(["status", "--porcelain"], checkout_path),
         true <- String.trim(status) == "",
         {tip, 0} <-
           HostGit.run(["rev-parse", "refs/heads/" <> base_branch], checkout_path),
         true <- String.trim(tip) == base,
         {_, 0} <- HostGit.run(["checkout", base_branch], checkout_path),
         {head, 0} <- HostGit.run(["rev-parse", "HEAD"], checkout_path),
         true <- String.trim(head) == base,
         {status2, 0} <- HostGit.run(["status", "--porcelain"], checkout_path),
         true <- String.trim(status2) == "" do
      :ok
    else
      _ -> {:error, :restore_base_failed}
    end
  end

  @doc """
  Residue check for reconciliation: declared files
  must match the intent base exactly — a path absent
  in base must not exist now (ignored residue hides
  from git status), a path in base must be
  unmodified. Returns :clean or {:residue, paths}.
  """
  def promotion_residue(checkout_path, base, files) do
    with :ok <- check_checkout_fence(checkout_path) do
      residue =
        Enum.filter(files || [], fn file ->
          in_base =
            case HostGit.run(["ls-tree", base, "--", ":(literal)" <> file], checkout_path) do
              {out, 0} -> String.trim(out) != ""
              _ -> true
            end

          exists = match?({:ok, _}, File.lstat(Path.join(checkout_path, file)))

          cond do
            not in_base -> exists
            not exists -> true
            true ->
              case HostGit.run(["diff", "--quiet", base, "--", ":(literal)" <> file], checkout_path) do
                {_, 0} -> false
                _ -> true
              end
          end
        end)

      if residue == [], do: :clean, else: {:residue, residue}
    else
      _ -> {:residue, files || []}
    end
  end

  @doc """
  Roll back a promotion commit whose final audit
  write failed: delete the promotion branch only if
  its tip is exactly the commit this promotion
  created, with the checkout clean on the base
  branch. Anything else refuses and leaves the
  branch for reconciliation.
  """
  def rollback_promotion(checkout_path, branch, commit, base) do
    with :ok <- check_checkout_fence(checkout_path),
         {status, 0} <- HostGit.run(["status", "--porcelain"], checkout_path),
         true <- String.trim(status) == "",
         {head, 0} <- HostGit.run(["rev-parse", "HEAD"], checkout_path),
         true <- String.trim(head) == base,
         {tip, 0} <- HostGit.run(["rev-parse", "refs/heads/" <> branch], checkout_path),
         true <- String.trim(tip) == commit,
         {_, 0} <- HostGit.run(["branch", "-D", branch], checkout_path),
         {status2, 0} <- HostGit.run(["status", "--porcelain"], checkout_path),
         true <- String.trim(status2) == "" do
      :ok
    else
      _ -> {:error, :rollback_promotion_failed}
    end
  end

  defp commit_on_branch(opts, branch, base_branch, base) do
    path = opts.checkout_path
    patch_file = Path.join(System.tmp_dir!(), "vaos-promote-#{System.unique_integer([:positive])}.patch")

    # Ownership-aware: rollback runs ONLY if this
    # invocation created the branch. A failure before
    # branch creation (patch write, checkout -b)
    # leaves the checkout exactly as found — no
    # reset, no branch deletion of a branch this
    # invocation did not create.
    result =
      with :ok <- File.write(patch_file, opts.patch),
           {_, 0} <- HostGit.run(["checkout", "-b", branch], path) do
        commit_on_created_branch(opts, branch, base_branch, base, patch_file)
      else
        {:error, reason} -> {:error, reason}
        {output, status} -> {:error, {:git_failed, status, String.slice(output, 0, 200)}}
      end

    File.rm(patch_file)
    result
  end

  defp commit_on_created_branch(opts, branch, base_branch, base, patch_file) do
    path = opts.checkout_path

    # Ownership snapshot: declared paths that already
    # exist (tracked or ignored — status --porcelain
    # hides ignored files) are NOT rollback's to
    # delete. Only paths absent here and created by
    # the patch get cleaned on failure.
    pre_existing =
      MapSet.new(
        Enum.filter(opts.files_changed, &match?({:ok, _}, File.lstat(Path.join(path, &1))))
      )

    result =
      with {_, 0} <- HostGit.run(["apply", "--whitespace=nowarn", patch_file], path),
           {_, 0} <- HostGit.run(["add", "--"] ++ Enum.map(opts.files_changed, &(":(literal)" <> &1)), path),
           {_, 1} <- HostGit.run(["diff", "--cached", "--quiet"], path),
           {_, 0} <-
             HostGit.run(
               [
                 "-c",
                 "user.name=VAOS Fleet",
                 "-c",
                 "user.email=vaos-fleet@localhost",
                 "commit",
                 "--no-gpg-sign",
                 "-m",
                 commit_message(opts)
               ],
               path
             ),
           {commit, 0} <- HostGit.run(["rev-parse", "HEAD"], path),
           {names, 0} <-
             HostGit.run(
               ["diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD"],
               path
             ),
           {_, 0} <- HostGit.run(["checkout", base_branch], path),
           {status, 0} <- HostGit.run(["status", "--porcelain"], path),
           true <- String.trim(status) == "" do
        {:ok,
         %{
           branch: branch,
           commit: String.trim(commit),
           base: base,
           files: names |> String.split("\n", trim: true) |> Enum.sort()
         }}
      else
        {:error, reason} -> {:error, reason}
        {output, status} -> {:error, {:git_failed, status, String.slice(output, 0, 200)}}
        other -> {:error, other}
      end

    case result do
      {:ok, _} ->
        result

      {:error, reason} ->
        case rollback(path, branch, base_branch, base, opts.files_changed, pre_existing) do
          :ok -> result
          {:error, rb} -> {:error, {:promotion_failed_rollback_failed, reason, rb}}
        end
    end
  end

  defp rollback(path, branch, base_branch, base, files, pre_existing) do
    reset = HostGit.run(["reset", "--hard", base], path)
    checkout = HostGit.run(["checkout", base_branch], path)

    branch_delete =
      case HostGit.run(["show-ref", "--verify", "--quiet", "refs/heads/" <> branch], path) do
        {_, 0} -> HostGit.run(["branch", "-D", branch], path)
        _ -> {"", 0}
      end

    # Remove untracked files the patch created (only
    # the declared changed paths), then verify the
    # tree is actually clean — rollback success is
    # measured, not assumed.
    created = Enum.reject(files, &MapSet.member?(pre_existing, &1))

    clean =
      if created == [] do
        {"", 0}
      else
        HostGit.run(["clean", "-fx", "--"] ++ Enum.map(created, &(":(literal)" <> &1)), path)
      end
    {status, status_rc} = HostGit.run(["status", "--porcelain"], path)
    clean_check = if status_rc == 0 and String.trim(status) == "", do: {"", 0}, else: {status, 1}

    results = [reset, checkout, branch_delete, clean, clean_check]

    if Enum.all?(results, &match?({_, 0}, &1)) do
      :ok
    else
      {:error, Enum.map(results, &elem(&1, 1))}
    end
  end

  defp commit_message(opts) do
    decision = get_in(opts, [:receipt, "decision_id"]) || "unknown"

    """
    vaos: promote verified patch for item #{opts.item_id}

    Envelope decision #{decision} (commit_local, in-envelope).
    Patch sha256 #{:crypto.hash(:sha256, opts.patch) |> Base.encode16(case: :lower)}.
    Local promotion only; no push/merge (envelope-denied).
    """
    |> String.trim()
  end
end
