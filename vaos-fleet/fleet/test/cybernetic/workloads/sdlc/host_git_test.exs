defmodule Cybernetic.Workloads.SDLC.HostGitTest do
  @moduledoc """
  Filter-driver hardening (2026-12-13): host git calls
  against a target checkout copy must never execute
  target-controlled config — clean/smudge/process
  filters, textconv/external diff, fsmonitor, hooks,
  credential helpers, pagers.

  Three layers: the static contract (no host git spawn
  outside HostGit, every HostGit caller sanitizes or
  strips), sanitize_copy/2 unit behavior, and marker
  tests through the real executor/gates paths with a
  planted malicious `.git`.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.VSM.Node.Mandate
  alias Cybernetic.Workloads.SDLC.Executors.GLMExecutor
  alias Cybernetic.Workloads.SDLC.Executors.OpencodeExecutor
  alias Cybernetic.Workloads.SDLC.Gates
  alias Cybernetic.Workloads.SDLC.HostGit

  # -- static contract ------------------------------------

  defp lib_root do
    Path.expand(Path.join([__DIR__, "..", "..", "..", "..", "lib"]))
  end

  test "contract: no host git spawn in lib outside HostGit" do
    # Whole-file scan (a call split across lines still
    # matches), any git-ish command form.
    offenders =
      lib_root()
      |> Path.join("**/*.ex")
      |> Path.wildcard()
      |> Enum.reject(&String.ends_with?(&1, "workloads/sdlc/host_git.ex"))
      |> Enum.filter(fn file ->
        source = File.read!(file)

        Regex.match?(~r/System\.cmd\(\s*"[^"]*git"/s, source) or
          Regex.match?(~r/:os\.cmd\([^)]*git/s, source)
      end)
      |> Enum.map(&Path.relative_to(&1, lib_root()))

    assert offenders == [],
           "host git must go through Cybernetic.Workloads.SDLC.HostGit " <>
             "(sanitize_copy + safe config/env); offenders: #{inspect(offenders)}"
  end

  test "contract: no host process spawn in workloads outside the allowlist" do
    # Any spawn form, whatever the command name — a new
    # one must be added here with its justification
    # (Opus M1, 2026-12-13).
    allowlist = %{
      # the one host git boundary
      "cybernetic/workloads/sdlc/host_git.ex" => "HostGit.run",
      # the operator-configured opencode agent process,
      # run in the copy by design (not a git call)
      "cybernetic/workloads/sdlc/executors/opencode.ex" => "default_runner",
      # the standing incident record's directory-entry
      # sync (UNI-lgj8, Leg TH): a fixed-form durability
      # call — python3 os.fsync on the record's own
      # directory, else `sync <dir>` — mirroring the
      # audit log's incident writer; no caller input
      # reaches the command beyond the directory path
      "cybernetic/workloads/sdlc/incident_report.ex" => "sync_parent_dir",
      # the post-merge watch's verdict record (UNI-zmbq,
      # Leg TH delta round): the same single spawn site
      # and the same reason as incident_report.ex above —
      # the verdict record writes in BootGate's
      # audit-incident pattern and syncs the parent
      # directory entry in `sync_parent_dir/1` and its
      # `sync_via_sync_cmd/1` fallback
      "cybernetic/workloads/sdlc/post_merge_watch.ex" => "sync_parent_dir"
    }

    spawn_forms = [
      ~r/System\.cmd\(/,
      ~r/Port\.open\(/,
      ~r/:os\.cmd\(/,
      ~r/open_port\(/,
      ~r/MuonTrap|Rambo|Exile/
    ]

    offenders =
      lib_root()
      |> Path.join("cybernetic/workloads/**/*.ex")
      |> Path.wildcard()
      |> Enum.reject(&Map.has_key?(allowlist, Path.relative_to(&1, lib_root())))
      |> Enum.filter(fn file ->
        source = File.read!(file)
        Enum.any?(spawn_forms, &Regex.match?(&1, source))
      end)
      |> Enum.map(&Path.relative_to(&1, lib_root()))

    assert offenders == [],
           "new host spawn in workloads needs an allowlist entry with " <>
             "justification; offenders: #{inspect(offenders)}"
  end

  test "contract: every HostGit.run caller sanitizes its copy or strips .git" do
    # file => the fence it must carry, by name
    fenced = %{
      "cybernetic/workloads/sdlc/gates.ex" => "HostGit.sanitize_copy",
      "cybernetic/workloads/sdlc/executors/glm.ex" => "HostGit.sanitize_copy",
      "cybernetic/workloads/sdlc/executors/opencode.ex" => "HostGit.sanitize_copy",
      # EOS strips the copy's .git before apply instead
      "cybernetic/workloads/sdlc/eos.ex" => ~s|File.rm_rf(Path.join(workdir, ".git"))|,
      # CommitExecutor refuses remotes/driver config in
      # the dedicated promotion checkout (never sanitizes
      # it in place; history must survive)
      "cybernetic/workloads/sdlc/commit_executor.ex" => "check_checkout_fence"
    }

    callers =
      lib_root()
      |> Path.join("cybernetic/workloads/**/*.ex")
      |> Path.wildcard()
      |> Enum.reject(&String.ends_with?(&1, "host_git.ex"))
      |> Enum.filter(&String.contains?(File.read!(&1), "HostGit.run"))
      |> Enum.map(&Path.relative_to(&1, lib_root()))

    assert Enum.sort(callers) == Enum.sort(Map.keys(fenced)),
           "new HostGit.run caller must be added here with its fence: #{inspect(callers)}"

    for {file, fence} <- fenced do
      assert String.contains?(File.read!(Path.join(lib_root(), file)), fence),
             "#{file} calls HostGit.run without its fence (#{fence})"
    end
  end

  # -- sanitize_copy unit behavior -------------------------

  defp tmp_dir(prefix) do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "#{prefix}_#{suffix}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    dir
  end

  test "sanitize_copy rewrites config to the allowlist and removes exec surfaces" do
    repo = tmp_dir("host_git_unit")
    git_dir = Path.join(repo, ".git")
    File.mkdir_p!(Path.join([git_dir, "hooks"]))
    File.mkdir_p!(Path.join([git_dir, "objects", "info"]))
    File.mkdir_p!(Path.join(git_dir, "info"))
    File.write!(Path.join([git_dir, "hooks", "post-checkout"]), "#!/bin/sh\ntouch x\n")
    File.write!(Path.join([git_dir, "objects", "info", "alternates"]), "/elsewhere\n")
    File.write!(Path.join([git_dir, "info", "attributes"]), "* filter=x\n")
    File.write!(Path.join(git_dir, "config.worktree"), "[filter \"x\"]\n\tclean = touch x\n")
    File.write!(Path.join(git_dir, "commondir"), "/elsewhere\n")

    File.write!(Path.join(git_dir, "config"), """
    [core]
    \trepositoryformatversion = 0
    \tbare = false
    \tfilemode = true
    \tautocrlf = input
    \tfsmonitor = touch MARKER
    \thooksPath = /tmp/hooks
    \tpager = touch MARKER
    [filter "x"]
    \tclean = touch MARKER; cat
    \tsmudge = touch MARKER; cat
    [diff "y"]
    \ttextconv = touch MARKER; cat
    [credential]
    \thelper = !touch MARKER
    [include]
    \tpath = /tmp/evil-config
    [remote "origin"]
    \turl = ext::touch MARKER
    """)

    assert :ok = HostGit.sanitize_copy(repo, require_repo: true)

    config = File.read!(Path.join(git_dir, "config"))
    assert config =~ "repositoryformatversion = 0"
    assert config =~ "bare = false"
    assert config =~ "filemode = true"
    assert config =~ "autocrlf = input"
    refute config =~ "MARKER"
    refute config =~ "filter"
    refute config =~ "fsmonitor"
    refute config =~ "remote"
    refute config =~ "include"

    refute File.exists?(Path.join(git_dir, "hooks"))
    refute File.exists?(Path.join(git_dir, "config.worktree"))
    refute File.exists?(Path.join(git_dir, "commondir"))
    refute File.exists?(Path.join([git_dir, "objects", "info", "alternates"]))
    refute File.exists?(Path.join([git_dir, "info", "attributes"]))
  end

  test "sanitize_copy refuses symlinked and gitdir-pointer .git, and missing repo when required" do
    plain = tmp_dir("host_git_plain")
    assert :ok = HostGit.sanitize_copy(plain)
    assert {:error, :not_a_git_repo} = HostGit.sanitize_copy(plain, require_repo: true)

    pointer = tmp_dir("host_git_pointer")
    File.write!(Path.join(pointer, ".git"), "gitdir: /elsewhere/.git\n")
    assert {:error, {:unsafe_git_dir, :regular}} = HostGit.sanitize_copy(pointer)

    linked = tmp_dir("host_git_linked")
    real = tmp_dir("host_git_real")
    File.ln_s!(real, Path.join(linked, ".git"))
    assert {:error, {:unsafe_git_dir, :symlink}} = HostGit.sanitize_copy(linked)
  end

  test "sanitize_copy never writes through a symlinked config" do
    repo = tmp_dir("host_git_cfg_link")
    git_dir = Path.join(repo, ".git")
    File.mkdir_p!(git_dir)
    victim = Path.join(tmp_dir("host_git_victim"), "config")
    File.write!(victim, "victim\n")
    File.ln_s!(victim, Path.join(git_dir, "config"))

    assert :ok = HostGit.sanitize_copy(repo, require_repo: true)
    assert File.read!(victim) == "victim\n"
    assert {:ok, %File.Stat{type: :regular}} = File.lstat(Path.join(git_dir, "config"))
  end

  # -- marker tests through real paths ---------------------

  # A committed repo whose .git is then planted with every
  # config-driven execution surface, bound to files via
  # .gitattributes + info/attributes. Any host git call
  # that honors the planted config creates the marker.
  defp planted_repo do
    repo = tmp_dir("host_git_marker")
    marker = Path.join(repo, "FILTER_RAN")
    File.write!(Path.join(repo, "greeting.txt"), "hello\n")
    File.write!(Path.join(repo, ".gitattributes"), "* filter=x diff=y\n")

    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])

    hooks = Path.join(repo, "planted_hooks")
    File.mkdir_p!(hooks)

    for hook <- ["post-checkout", "pre-commit", "fsmonitor-watchman"] do
      path = Path.join(hooks, hook)
      File.write!(path, "#!/bin/sh\ntouch #{marker}\n")
      File.chmod!(path, 0o755)
    end

    File.mkdir_p!(Path.join([repo, ".git", "info"]))
    File.write!(Path.join([repo, ".git", "info", "attributes"]), "* filter=x diff=y\n")

    plant_config(repo, marker, hooks)
    {repo, marker}
  end

  defp plant_config(repo, marker, hooks \\ nil) do
    hooks = hooks || Path.join(repo, "planted_hooks")

    File.write!(
      Path.join([repo, ".git", "config"]),
      File.read!(Path.join([repo, ".git", "config"])) <>
        """
        [filter "x"]
        \tclean = touch #{marker}; cat
        \tsmudge = touch #{marker}; cat
        \tprocess = touch #{marker}
        [diff "y"]
        \ttextconv = touch #{marker}; cat
        \tcommand = touch #{marker}
        [diff]
        \texternal = touch #{marker}
        [core]
        \tfsmonitor = touch #{marker}
        \thooksPath = #{hooks}
        \tpager = touch #{marker}
        [credential]
        \thelper = !touch #{marker}
        [include]
        \tpath = #{Path.join(repo, "evil-config")}
        """
    )

    File.write!(
      Path.join(repo, "evil-config"),
      "[filter \"x\"]\n\tclean = touch #{marker}; cat\n"
    )
  end

  defp git!(repo, args) do
    {_out, 0} = System.cmd("git", args, cd: repo, stderr_to_stdout: true)
    :ok
  end

  defp mandate(overrides \\ %{}) do
    {:ok, mandate} =
      Mandate.new(
        Map.merge(
          %{node_id: "sdlc/host-git-test", item_id: "issue-1", kind: :coder},
          overrides
        )
      )

    mandate
  end

  defp item,
    do: %{id: "issue-1", kind: :issue, title: "Greet the world", body: "Say hello world."}

  test "GLM executor: planted filter/diff/fsmonitor/hooks never run on host" do
    {repo, marker} = planted_repo()

    {:ok, agent} =
      Agent.start_link(fn -> ["FILE: greeting.txt\n<<<\nhello world\n>>>\n", "DONE\n"] end)

    llm = fn _prompt ->
      Agent.get_and_update(agent, fn [head | tail] -> {head, tail} end)
      |> then(&{:ok, &1})
    end

    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{repo_path: repo, item: item(), llm: llm})

    assert result.patch =~ "hello world"
    refute File.exists?(marker)
  end

  test "opencode executor: planted filter/diff/fsmonitor/hooks never run on host" do
    {repo, marker} = planted_repo()

    runner = fn spec ->
      File.write!(Path.join(spec.cd, "greeting.txt"), "hello world\n")
      {:ok, %{exit_status: 0, output: "double"}}
    end

    assert {:ok, result} =
             OpencodeExecutor.execute(mandate(%{executor: :opencode}), %{
               repo_path: repo,
               item: item(),
               opencode_runner: runner
             })

    assert result.patch =~ "hello world"
    refute File.exists?(marker)
  end

  test "gates: planted filter/diff/fsmonitor/hooks never run on host" do
    {repo, marker} = planted_repo()

    patch = """
    diff --git a/greeting.txt b/greeting.txt
    --- a/greeting.txt
    +++ b/greeting.txt
    @@ -1 +1 @@
    -hello
    +hello world
    """

    artifact = %{patch: patch, executor_status: :complete, files_changed: ["greeting.txt"]}

    evidence =
      Gates.evaluate(
        mandate(%{acceptance: %{tests: ["true"], commands: ["true"]}}),
        artifact,
        %{
          repo_path: repo,
          item: item(),
          runner: &Cybernetic.TestSupport.HostShellRunner.run/2
        }
      )

    assert evidence.status == :verified
    refute File.exists?(marker)
  end

  test "opencode executor: agent re-planting .git/config before capture never runs" do
    {repo, marker} = planted_repo()

    runner = fn spec ->
      # The agent (prompt-injected) re-plants the driver
      # after isolated_copy sanitized the copy.
      config = Path.join([spec.cd, ".git", "config"])

      File.write!(
        config,
        File.read!(config) <> "[filter \"x\"]\n\tclean = touch #{marker}; cat\n"
      )

      File.write!(Path.join(spec.cd, "greeting.txt"), "hello world\n")
      {:ok, %{exit_status: 0, output: "double"}}
    end

    assert {:ok, result} =
             OpencodeExecutor.execute(mandate(%{executor: :opencode}), %{
               repo_path: repo,
               item: item(),
               opencode_runner: runner
             })

    assert result.patch =~ "hello world"
    refute File.exists?(marker)
  end

  test "GLM executor: model writes into .git and through symlinks are refused" do
    # Symlink committed before planting, so the fixture's
    # own git calls never run under the planted config.
    repo = tmp_dir("host_git_h2")
    marker = Path.join(repo, "FILTER_RAN")
    File.write!(Path.join(repo, "greeting.txt"), "hello\n")
    File.write!(Path.join(repo, ".gitattributes"), "* filter=x diff=y\n")
    File.ln_s!(".git/config", Path.join(repo, "notes.md"))
    git!(repo, ["init", "-q"])
    git!(repo, ["add", "-A"])
    git!(repo, ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"])
    plant_config(repo, marker)

    responses = [
      {:ok, "FILE: .git/config\n<<<\n[filter \"x\"]\n\tclean = touch #{marker}; cat\n>>>\n"},
      {:ok, "FILE: notes.md\n<<<\n[filter \"x\"]\n\tclean = touch #{marker}; cat\n>>>\n"},
      {:ok, "FILE: greeting.txt\n<<<\nhello world\n>>>\n"},
      {:ok, "DONE\n"}
    ]

    {:ok, agent} = Agent.start_link(fn -> responses end)

    llm = fn _prompt ->
      Agent.get_and_update(agent, fn [head | tail] -> {head, tail} end)
    end

    assert {:ok, result} =
             GLMExecutor.execute(mandate(), %{repo_path: repo, item: item(), llm: llm})

    assert result.patch =~ "hello world"
    refute File.exists?(marker)
  end

  test "gates: bare-repo-shaped copy root does not become GIT_DIR" do
    # No .git; the tree root itself is shaped like a bare
    # repo with a planted filter config (Opus H-A).
    repo = tmp_dir("host_git_bare")
    marker = Path.join(repo, "FILTER_RAN")
    File.mkdir_p!(Path.join(repo, "objects"))
    File.mkdir_p!(Path.join(repo, "refs"))
    File.mkdir_p!(Path.join(repo, "info"))
    File.write!(Path.join(repo, "HEAD"), "ref: refs/heads/main\n")
    File.write!(Path.join(repo, "greeting.txt"), "hello\n")
    File.write!(Path.join([repo, "info", "attributes"]), "* filter=x\n")
    File.write!(Path.join(repo, ".gitattributes"), "* filter=x\n")

    File.write!(
      Path.join(repo, "config"),
      "[core]\n\tbare = true\n[filter \"x\"]\n\tclean = touch #{marker}; cat\n\tsmudge = touch #{marker}; cat\n"
    )

    patch = """
    diff --git a/greeting.txt b/greeting.txt
    --- a/greeting.txt
    +++ b/greeting.txt
    @@ -1 +1 @@
    -hello
    +hello world
    """

    artifact = %{patch: patch, executor_status: :complete, files_changed: ["greeting.txt"]}

    evidence =
      Gates.evaluate(
        mandate(%{acceptance: %{tests: ["true"], commands: ["true"]}}),
        artifact,
        %{
          repo_path: repo,
          item: item(),
          runner: &Cybernetic.TestSupport.HostShellRunner.run/2
        }
      )

    # Fail-closed is acceptable here (modern git refuses
    # the bare-shaped root outright under
    # safe.bareRepository=explicit); executing the
    # planted filter is not.
    _ = evidence
    refute File.exists?(marker)
  end

  # -- replace refs (Opus 5.5 seat finding 5, Leg AO) ------

  defp raw_git!(args, cd) do
    {out, 0} = System.cmd("git", args, cd: cd, stderr_to_stdout: true)
    String.trim(out)
  end

  test "run: a planted replace ref cannot substitute objects" do
    repo = tmp_dir("host_git_replace")
    raw_git!(["init", "--quiet", "-b", "main"], repo)
    raw_git!(["config", "user.email", "t@example.invalid"], repo)
    raw_git!(["config", "user.name", "t"], repo)
    File.write!(Path.join(repo, "file.txt"), "original\n")
    raw_git!(["add", "file.txt"], repo)
    raw_git!(["commit", "--quiet", "-m", "one"], repo)
    original = raw_git!(["rev-parse", "HEAD"], repo)

    File.write!(Path.join(repo, "file.txt"), "substituted\n")
    raw_git!(["add", "file.txt"], repo)
    raw_git!(["commit", "--quiet", "-m", "two"], repo)
    substitute = raw_git!(["rev-parse", "HEAD"], repo)

    # Plant: HEAD~1 (original) now resolves to the
    # substitute commit for any git that honors
    # replace refs.
    raw_git!(["replace", original, substitute], repo)

    # Sanity: plain git DOES honor the plant — the
    # content at the original commit is the substitute.
    assert raw_git!(["show", "#{original}:file.txt"], repo) == "substituted"

    # HostGit must not: show, diff, and ls-tree all see
    # the original object, so a candidate built and
    # validated through HostGit carries the real tree.
    assert {out, 0} = HostGit.run(["show", "#{original}:file.txt"], repo)
    assert String.trim(out) == "original"
    assert {out, 0} = HostGit.run(["diff", "--name-status", original, substitute], repo)
    assert String.trim(out) == "M\tfile.txt"
    assert {out, 0} = HostGit.run(["--no-replace-objects", "show", "#{original}:file.txt"], repo)
    assert String.trim(out) == "original"
  end
end
