defmodule Cybernetic.Workloads.SDLC.HostGit do
  @moduledoc """
  The one host-side `git` boundary for target-repo copies
  (filter-driver hardening, 2026-12-13).

  The executors and gates run a handful of git plumbing
  commands on the host against a throwaway copy of the
  target checkout (`reset --hard`, `clean`, `add`,
  `diff --cached`, `ls-files`, `apply`). A target
  checkout's `.git` is target-controlled input: its
  `config` can name clean/smudge/process filter drivers,
  textconv and external diff drivers, an fsmonitor
  command, hooks, credential helpers and pagers, and
  `.gitattributes` (in the tree, or `.git/info/attributes`)
  binds those drivers to files. Plain `git add -A` in
  such a copy executes the clean filter on the host;
  `reset --hard` executes smudge; `diff` executes
  textconv/external-diff. `-c` overrides cannot close
  this: filter/diff driver names are arbitrary
  (`filter.<any>.clean`), so there is no wildcard
  override to pass.

  The fence is therefore two-part, and every host git
  call in the SDLC workloads goes through here:

    1. `sanitize_copy/2` rewrites the copy's `.git`
       before the first git call: `config` is replaced
       with an allowlisted minimal config (repository
       format, bare=false, and a few non-executing core
       booleans — no filter/diff/merge drivers, no
       fsmonitor, no hooksPath, no credential helper, no
       pager, no remotes, no includes), `hooks/`,
       `config.worktree`, `commondir`,
       `objects/info/alternates` and `info/attributes`
       are removed, and symlinked `.git` internals are
       removed rather than followed. A `.git` that is
       not a real directory (symlink, or a `gitdir:`
       pointer file) refuses: git would operate on a
       directory outside the copy. With driver commands
       gone, `.gitattributes` driver names are inert —
       git ignores an undefined filter driver — so
       filter processing (including Git LFS) does not
       happen in these copies; candidate patches are
       raw-tree diffs. Repos needing dropped
       extensions (reftable, partial clone,
       worktreeConfig) or a `gitdir:`-pointer checkout
       fail closed. That is the stated cost.
    2. `run/2` invokes git with belt-and-braces `-c`
       overrides (hooksPath, fsmonitor, pager,
       credential helper, external diff, ext transport)
       and an environment that neutralizes system/global
       config and inherited `GIT_*` redirection
       (`GIT_DIR`, `GIT_INDEX_FILE`, env-config, …).

  Residual, stated plainly (Opus H-B, 2026-12-13):
  sanitize-then-run assumes nothing is concurrently
  writing the copy. The opencode agent runs as an
  unsandboxed host process by design, so it is already
  host-trusted and this fence is against the target
  repo's config, not against the agent. A future
  sandboxed runner that mounts the copy in must
  guarantee its process tree is dead before capture
  (or capture through a host-private git-dir); a
  background process re-planting `.git/config` between
  sanitize and git startup would otherwise win. Note
  the environment delta in that race: `run/2` inherits
  the BEAM environment (only `GIT_*` is scrubbed),
  while the agent process gets `CommandEnv`'s filtered
  environment, so a won race would hand a filter the
  BEAM's env.

  Contract: no other module under
  `lib/cybernetic/workloads/` may call
  `System.cmd("git", …)` (or spawn git via Port/:os.cmd)
  directly — `host_git_test.exs` scans the tree and
  fails if one appears outside this module.
  """

  # `-c` overrides applied to every host git call. These
  # neutralize the fixed-name execution hooks; the
  # arbitrary-name drivers (filter.*, diff.*.textconv)
  # are closed by sanitize_copy/2 removing their config.
  @config_overrides [
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "core.fsmonitor=false",
    "-c",
    "core.pager=cat",
    "-c",
    "core.attributesFile=/dev/null",
    "-c",
    "core.excludesFile=/dev/null",
    "-c",
    "credential.helper=",
    "-c",
    "diff.external=",
    "-c",
    "protocol.ext.allow=never",
    "-c",
    "core.sshCommand=",
    "-c",
    "core.gitProxy=",
    # Replace refs must never substitute objects: a
    # planted refs/replace/<sha> would otherwise make
    # read-tree/diff/show resolve a different tree than
    # the one validated, while pack-objects ignores the
    # replacement on push (Opus 5.5 seat, Leg AO
    # 2026-12-18). GIT_NO_REPLACE_OBJECTS in @env is
    # the second belt on the same strap.
    "-c",
    "core.useReplaceRefs=false",
    # A copy root shaped like a bare repo (committed
    # HEAD/objects/refs/config) must not be discovered
    # as GIT_DIR when .git is absent/stripped (Opus
    # H-A, 2026-12-13). Command-line config is
    # protected config for this key.
    "-c",
    "safe.bareRepository=explicit"
  ]

  # Inherited GIT_* variables that could redirect git
  # outside the copy or reintroduce driver config.
  # GIT_CONFIG_COUNT=0 (not unset) so any inherited
  # GIT_CONFIG_KEY_n/VALUE_n pairs are ignored wholesale.
  @env [
    {"GIT_CONFIG_NOSYSTEM", "1"},
    {"GIT_CONFIG_GLOBAL", "/dev/null"},
    {"GIT_CONFIG_COUNT", "0"},
    {"GIT_TERMINAL_PROMPT", "0"},
    {"GIT_DIR", nil},
    {"GIT_WORK_TREE", nil},
    {"GIT_COMMON_DIR", nil},
    {"GIT_INDEX_FILE", nil},
    {"GIT_OBJECT_DIRECTORY", nil},
    {"GIT_ALTERNATE_OBJECT_DIRECTORIES", nil},
    {"GIT_NAMESPACE", nil},
    {"GIT_EXTERNAL_DIFF", nil},
    {"GIT_PAGER", nil},
    {"GIT_SSH_COMMAND", nil},
    {"GIT_ASKPASS", nil},
    {"GIT_ATTR_SOURCE", nil},
    {"GIT_ATTR_NOSYSTEM", "1"},
    {"GIT_CONFIG_PARAMETERS", nil},
    {"GIT_EXEC_PATH", nil},
    {"GIT_SSH", nil},
    {"GIT_PROXY_COMMAND", nil},
    {"GIT_REPLACE_REF_BASE", nil},
    {"GIT_NO_REPLACE_OBJECTS", "1"}
  ]

  @doc """
  Run one git command in `cd` (a sanitized copy, or a
  plain tree with `.git` stripped) with the safe config
  overrides and environment. Returns `{output, status}`
  like `System.cmd/3`.
  """
  @spec run([String.t()], Path.t()) :: {String.t(), non_neg_integer()}
  def run(args, cd), do: run(args, cd, [])

  @doc """
  `run/2` with options:

    * `:env` — extra environment pairs, restricted to
      `@caller_env_allowlist` (index redirection and
      author/committer identity); anything else is
      dropped, never passed through;
    * `:operator_repo` — the repo is the operator's
      OWN clone (the merge-exception executor's
      dedicated clone of the operator's repo), not a
      target-controlled copy: the credential-helper
      blanking and the global-config null are lifted
      so the operator's configured credential helper
      can authenticate the one authorized push. Every
      other override and scrub still applies, and the
      clone's own config is git-written from a fresh
      clone of the pinned URL — never target-supplied.
  """
  @caller_env_allowlist ~w(GIT_INDEX_FILE GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
                           GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL)
  @spec run([String.t()], Path.t(), keyword()) :: {String.t(), non_neg_integer()}
  def run(args, cd, opts) when is_list(args) and is_binary(cd) and is_list(opts) do
    if bare_shaped_root?(cd) do
      # No .git, but the root is shaped like a bare repo
      # (HEAD + objects/ + refs/): git would discover it
      # as GIT_DIR and read its config. safe.bareRepository
      # only guards git >= 2.38, so refuse outright —
      # version-independent fail-closed (Opus M-C).
      {"host git refused: bare-shaped copy root", 128}
    else
      run_git(args, cd, opts)
    end
  end

  defp bare_shaped_root?(cd) do
    not File.exists?(Path.join(cd, ".git")) and
      match?({:ok, %File.Stat{type: :regular}}, File.lstat(Path.join(cd, "HEAD"))) and
      File.dir?(Path.join(cd, "objects")) and
      File.dir?(Path.join(cd, "refs"))
  end

  defp run_git(args, cd, opts \\ []) do
    # GIT_CEILING_DIRECTORIES: a plain tree (no .git,
    # gates/EOS apply) must not let git discover a
    # repository above the copy and honor its config.
    operator? = Keyword.get(opts, :operator_repo, false)

    overrides =
      if operator?,
        do: drop_override(@config_overrides, "credential.helper="),
        else: @config_overrides

    base_env =
      if operator?,
        do: Enum.reject(@env, fn {key, _} -> key == "GIT_CONFIG_GLOBAL" end),
        else: @env

    caller_env =
      opts
      |> Keyword.get(:env, [])
      |> Enum.filter(fn {key, _value} -> key in @caller_env_allowlist end)

    # Caller-supplied allowlisted keys replace the
    # scrub entries outright (no duplicate keys in the
    # child env, whose resolution order is not ours to
    # rely on).
    caller_keys = Enum.map(caller_env, &elem(&1, 0))
    base_env = Enum.reject(base_env, fn {key, _} -> key in caller_keys end)

    env = [{"GIT_CEILING_DIRECTORIES", Path.dirname(cd)}] ++ base_env ++ caller_env

    System.cmd("git", overrides ++ args, cd: cd, env: env, stderr_to_stdout: true)
  end

  defp drop_override([], _pair), do: []
  defp drop_override(["-c", pair | rest], pair), do: rest
  defp drop_override([head | rest], pair), do: [head | drop_override(rest, pair)]

  @doc """
  Sanitize the `.git` of an isolated copy before any
  host git call runs in it. `require_repo: true` (the
  executors) refuses a copy with no `.git`; the gates
  pass `false` because `git apply` works on a plain
  tree. A `.git` that is a symlink or a `gitdir:`
  pointer file always refuses — git would read config
  (and write refs/index/objects) outside the copy.
  """
  @spec sanitize_copy(Path.t(), keyword()) :: :ok | {:error, term()}
  def sanitize_copy(workdir, opts \\ []) do
    git_dir = Path.join(workdir, ".git")

    case File.lstat(git_dir) do
      {:error, :enoent} ->
        if Keyword.get(opts, :require_repo, false),
          do: {:error, :not_a_git_repo},
          else: :ok

      {:ok, %File.Stat{type: :directory}} ->
        sanitize_git_dir(git_dir)

      {:ok, %File.Stat{type: type}} ->
        {:error, {:unsafe_git_dir, type}}

      {:error, reason} ->
        {:error, {:unsafe_git_dir, reason}}
    end
  end

  defp sanitize_git_dir(git_dir) do
    # A read-only .git (modes preserved by the copy)
    # must not make removals silently fail and leave
    # symlinks/hooks in place (Opus M-A, 2026-12-13).
    chmod_writable(git_dir)
    config = read_allowlisted_config(Path.join(git_dir, "config"))

    # Remove every target-controlled execution/redirect
    # surface. remove_path/1 never follows a symlink.
    for rel <- [
          "hooks",
          "config.worktree",
          "commondir",
          "info/attributes",
          "objects/info/alternates",
          "objects/info/http-alternates"
        ] do
      remove_path(Path.join(git_dir, rel))
    end

    # Symlinked .git internals (HEAD, refs, objects,
    # index, packed-refs, …) would let git read/write
    # outside the copy; remove the link. The repo then
    # fails closed on the missing piece instead of
    # operating on a host path.
    remove_symlinks(git_dir)
    remove_symlinks(Path.join(git_dir, "refs"))
    remove_symlinks(Path.join([git_dir, "objects", "info"]))

    # Fail closed if a removal did not take (read-only
    # .git): a surviving hooks/commondir/alternates is
    # exactly the surface this fence exists to remove.
    survivors =
      Enum.filter(
        [
          "hooks",
          "config.worktree",
          "commondir",
          "info/attributes",
          "objects/info/alternates",
          "objects/info/http-alternates"
        ],
        &match?({:ok, _}, File.lstat(Path.join(git_dir, &1)))
      )

    cond do
      survivors != [] ->
        {:error, {:git_sanitize_failed, survivors}}

      symlink_survivors?(git_dir) ->
        {:error, {:git_sanitize_failed, :symlinks_remain}}

      true ->
        write_config(Path.join(git_dir, "config"), config)
    end
  end

  # Only these non-executing settings survive, each
  # strictly validated; everything else in the target's
  # config — drivers, hooks, remotes, includes,
  # credential helpers, pagers, fsmonitor — is dropped.
  @core_booleans ~w(filemode ignorecase symlinks safecrlf)
  @core_enums %{
    "autocrlf" => ~w(true false input),
    "eol" => ~w(lf crlf native)
  }

  defp read_allowlisted_config(path) do
    with {:ok, %File.Stat{type: :regular}} <- File.lstat(path),
         {:ok, text} <- File.read(path) do
      %{
        repositoryformatversion: config_value(text, "core", "repositoryformatversion", ~w(0 1)),
        objectformat: config_value(text, "extensions", "objectformat", ~w(sha1 sha256)),
        booleans:
          Map.new(@core_booleans, fn key ->
            {key, config_value(text, "core", key, ~w(true false))}
          end),
        enums:
          Map.new(@core_enums, fn {key, allowed} ->
            {key, config_value(text, "core", key, allowed)}
          end)
      }
    else
      _ -> %{repositoryformatversion: nil, objectformat: nil, booleans: %{}, enums: %{}}
    end
  end

  # A deliberately narrow reader: section headers and
  # `key = value` lines only, value must be in the
  # allowlist verbatim (case-insensitive). Anything it
  # cannot parse is dropped, never guessed.
  defp config_value(text, section, key, allowed) do
    text
    |> String.split("\n")
    |> Enum.reduce({nil, nil}, fn line, {current, found} ->
      trimmed = String.trim(line)

      cond do
        String.starts_with?(trimmed, "[") ->
          {section_name(trimmed), found}

        current == section ->
          case Regex.run(~r/^([A-Za-z][A-Za-z0-9-]*)\s*=\s*(\S+)\s*$/, trimmed) do
            [_, ^key, value] ->
              value = String.downcase(value)

              # Credo waiver: Allowlist check is nested in the config-line reduce/case that parses section
              # and key; nesting mirrors the parse state.
              # credo:disable-for-next-line Credo.Check.Refactor.Nesting
              if value in allowed, do: {current, value}, else: {current, found}

            _ ->
              {current, found}
          end

        true ->
          {current, found}
      end
    end)
    |> elem(1)
  end

  defp section_name("[" <> rest) do
    rest
    |> String.trim_trailing("]")
    |> String.trim()
    |> String.downcase()
    |> String.split(~r/\s+/, parts: 2)
    |> hd()
  end

  defp write_config(path, config) do
    # Never write through a symlink: remove whatever is
    # there (link or file) and write a fresh regular file.
    remove_path(path)

    core =
      [
        {"repositoryformatversion", config.repositoryformatversion || "0"},
        {"bare", "false"}
      ] ++
        present(config.booleans) ++ present(config.enums)

    extensions =
      if config.objectformat,
        do: "\n[extensions]\n\tobjectformat = #{config.objectformat}\n",
        else: ""

    body =
      "[core]\n" <>
        Enum.map_join(core, "", fn {key, value} -> "\t#{key} = #{value}\n" end) <>
        extensions

    # Exclusive create: if the removal above failed
    # (e.g. a read-only .git holding a symlinked
    # config), this fails closed instead of writing
    # through the link.
    case File.write(path, body, [:exclusive]) do
      :ok -> :ok
      {:error, reason} -> {:error, {:git_config_write_failed, reason}}
    end
  end

  defp present(map) do
    for {key, value} <- Enum.sort(map), not is_nil(value), do: {key, value}
  end

  defp remove_symlinks(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.each(entries, fn entry ->
          path = Path.join(dir, entry)

          # Credo waiver: Recursive symlink removal: per-entry lstat dispatch is inherently inside the
          # directory listing iteration.
          # credo:disable-for-next-line Credo.Check.Refactor.Nesting
          case File.lstat(path) do
            {:ok, %File.Stat{type: :symlink}} -> File.rm(path)
            {:ok, %File.Stat{type: :directory}} -> remove_symlinks(path)
            _ -> :ok
          end
        end)

      _ ->
        :ok
    end
  end

  defp chmod_writable(dir) do
    File.chmod(dir, 0o700)

    case File.ls(dir) do
      {:ok, entries} ->
        Enum.each(entries, fn entry ->
          path = Path.join(dir, entry)

          # Credo waiver: Recursive chmod: per-entry lstat dispatch is inherently inside the directory
          # listing iteration.
          # credo:disable-for-next-line Credo.Check.Refactor.Nesting
          case File.lstat(path) do
            {:ok, %File.Stat{type: :directory}} -> chmod_writable(path)
            {:ok, %File.Stat{type: :regular}} -> File.chmod(path, 0o600)
            _ -> :ok
          end
        end)

      _ ->
        :ok
    end
  end

  defp symlink_survivors?(dir) do
    case File.ls(dir) do
      {:ok, entries} ->
        Enum.any?(entries, fn entry ->
          path = Path.join(dir, entry)

          # Credo waiver: Recursive symlink scan: per-entry lstat dispatch is inherently inside the
          # directory listing iteration.
          # credo:disable-for-next-line Credo.Check.Refactor.Nesting
          case File.lstat(path) do
            {:ok, %File.Stat{type: :symlink}} -> true
            {:ok, %File.Stat{type: :directory}} -> symlink_survivors?(path)
            _ -> false
          end
        end)

      {:error, _} ->
        # An unreadable directory is not a clean one.
        true
    end
  end

  defp remove_path(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :directory}} -> File.rm_rf(path)
      {:ok, _stat} -> File.rm(path)
      {:error, _} -> :ok
    end
  end
end
