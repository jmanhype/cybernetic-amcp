defmodule Cybernetic.Workloads.SDLC.EOSTest do
  @moduledoc """
  The EOS adapter client (post-build directive 2):
  cybernetic-amcp drives a target repo's EOS board
  strictly as the external `epic.py` CLI — argv arrays
  only, never a shell — and binds verification evidence
  with the same section hashes EOS's own audit overlay
  computes. These tests are hermetic: a scripted runner
  plays epic.py, and file writes happen in tmp dirs.
  The one hash assertion that matters most is pinned
  against the real EOS (see the fixture test).
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Workloads.SDLC.EOS

  @fixtures Path.expand("../../../support/fixtures/eos", __DIR__)
  # Computed by EOS's own framework/audit_state.py
  # (section_hash) over the committed fixture — the
  # adapter's Elixir reimplementation must agree
  # byte-for-byte or every binding it writes is fiction.
  @fixture_section_hash "c4e59d32b5cac2767b1af13511dbf952e8dcce094145591cab98cae00b349efe"

  # A scripted epic.py: records every argv it is called
  # with and answers from a per-subcommand script.
  defp scripted_runner(script) do
    {:ok, calls} = Agent.start_link(fn -> [] end)

    runner = fn _executable, argv, _cd ->
      Agent.update(calls, &(&1 ++ [argv]))
      script.(argv)
    end

    {runner, calls}
  end

  defp argv_log(calls), do: Agent.get(calls, & &1)

  defp tmp_repo do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "eos_client_test_#{suffix}")
    File.mkdir_p!(Path.join(dir, "eos"))
    File.write!(Path.join([dir, "eos", "epic.py"]), "# stub for availability checks\n")
    dir
  end

  describe "section_sha256/2" do
    test "matches EOS's own audit-overlay hash on the fixture" do
      text = File.read!(Path.join(@fixtures, "evidence_fixture.md"))
      assert {:ok, @fixture_section_hash} = EOS.section_sha256(text, "Verified patch — issue-4")
    end

    test "missing and ambiguous headings are errors, not guesses" do
      assert {:error, :heading_not_found} = EOS.section_sha256("# A\n\nbody\n", "Nope")

      text = "## Same\n\none\n\n## Same\n\ntwo\n"
      assert {:error, :ambiguous_heading} = EOS.section_sha256(text, "Same")
    end

    test "a section ends at the next heading of the same or higher level" do
      text = "# Doc\n\n## Part\n\nalpha\n\n### Sub\n\nbeta\n\n## Next\n\ngamma\n"
      assert {:ok, hash} = EOS.section_sha256(text, "Part")

      expected =
        :crypto.hash(:sha256, "## Part\n\nalpha\n\n### Sub\n\nbeta\n\n")
        |> Base.encode16(case: :lower)

      assert hash == expected
    end
  end

  describe "available?/1" do
    test "true only when the repo carries eos/epic.py" do
      repo = tmp_repo()
      assert EOS.available?(repo)
      refute EOS.available?(Path.join(repo, "nope"))
      refute EOS.available?(nil)
    end
  end

  describe "ready/3 and stale/2" do
    test "ready parses the board's JSON queue; argv is a list, script first" do
      {runner, calls} =
        scripted_runner(fn argv ->
          if "ready" in argv do
            {Jason.encode!(%{
               "cards" => [
                 %{
                   "id" => "S1-01",
                   "title" => "Fix clamp [issue-4]",
                   "lane" => nil,
                   "stream" => nil,
                   "priority" => 1
                 }
               ]
             }), 0}
          else
            {"", 0}
          end
        end)

      repo = tmp_repo()

      assert {:ok, [%{id: "S1-01", title: "Fix clamp [issue-4]", priority: 1}]} =
               EOS.ready(repo, "specs/EPIC_001_SDL", runner: runner)

      [argv] = argv_log(calls)
      assert hd(argv) == Path.join([repo, "eos", "epic.py"])
      assert Enum.slice(argv, 1, 4) == ["ready", "--epic", "specs/EPIC_001_SDL", "--json"]
    end

    test "stale parses items and count" do
      {runner, _calls} =
        scripted_runner(fn _argv ->
          {Jason.encode!(%{
             "count" => 1,
             "items" => [
               %{
                 "uid" => "EPIC_001_SDL/claim/SDL-001",
                 "kind" => "claim",
                 "epic_id" => "EPIC_001_SDL",
                 "title" => "verified",
                 "reasons" => ["stale reference: evidence/S1-01-evidence.md / Verified patch"]
               }
             ]
           }), 0}
        end)

      assert {:ok, %{count: 1, items: [%{uid: "EPIC_001_SDL/claim/SDL-001", kind: "claim"}]}} =
               EOS.stale(tmp_repo(), runner: runner)
    end

    test "a non-zero epic.py exit is an honest error" do
      {runner, _} = scripted_runner(fn _argv -> {"boom", 2} end)
      assert {:error, {:epic_exit, 2, "boom"}} = EOS.ready(tmp_repo(), "specs/E", runner: runner)
    end

    test "epic paths escaping the repo are refused before any subprocess" do
      {runner, calls} = scripted_runner(fn _argv -> {"", 0} end)
      assert {:error, :invalid_epic} = EOS.ready(tmp_repo(), "../outside", runner: runner)
      assert argv_log(calls) == []
    end
  end

  describe "inbox/2" do
    test "counts pending directives from the real inbox format" do
      repo = tmp_repo()
      epic_dir = Path.join([repo, "specs", "EPIC_001_SDL", "_eos"])
      File.mkdir_p!(epic_dir)
      File.cp!(Path.join(@fixtures, "owner_inbox.md"), Path.join(epic_dir, "OWNER_INBOX.md"))

      assert {:ok, %{present: true, pending: 1, entries: entries}} =
               EOS.inbox(repo, "specs/EPIC_001_SDL")

      assert [
               %{id: "OI-20261205-200100-001", kind: "directive", status: "pending"},
               %{id: "OI-20261205-195500-002", kind: "note", status: "acknowledged"}
             ] = entries
    end

    test "no inbox file is a present:false, pending:0 read — not an error" do
      assert {:ok, %{present: false, pending: 0, entries: []}} =
               EOS.inbox(tmp_repo(), "specs/EPIC_001_SDL")
    end
  end

  describe "claim/6 and release/7" do
    test "claim argv carries card, epic, agent, owns-paths; success renders" do
      {runner, calls} = scripted_runner(fn _argv -> {"ok", 0} end)

      assert :ok =
               EOS.claim(tmp_repo(), "specs/EPIC_001_SDL", "S1-01", "amcp-node", ["lib/"],
                 runner: runner
               )

      [claim_argv, render_argv] = argv_log(calls)

      assert Enum.slice(claim_argv, 1, 7) ==
               [
                 "claim",
                 "S1-01",
                 "--epic",
                 "specs/EPIC_001_SDL",
                 "--agent",
                 "amcp-node",
                 "--owns-paths"
               ]

      assert List.last(claim_argv) == "lib/"
      assert Enum.slice(render_argv, 1, 3) == ["render", "--epic", "specs/EPIC_001_SDL"]
    end

    test "a refused claim is a refusal — exit and output preserved, no render" do
      {runner, calls} =
        scripted_runner(fn _argv ->
          {"ERROR: unacked Owner Inbox directive OI-1 awaits acknowledgment", 1}
        end)

      assert {:error, {:claim_refused, output}} =
               EOS.claim(tmp_repo(), "specs/EPIC_001_SDL", "S1-01", "amcp-node", [],
                 runner: runner
               )

      assert output =~ "Owner Inbox"
      assert length(argv_log(calls)) == 1
    end

    test "invalid card ids and statuses are refused locally" do
      {runner, calls} = scripted_runner(fn _argv -> {"", 0} end)
      repo = tmp_repo()

      assert {:error, {:invalid_card_id, _}} =
               EOS.claim(repo, "specs/E", "S1 01; rm -rf", "agent", [], runner: runner)

      assert {:error, {:invalid_release_status, _}} =
               EOS.release(repo, "specs/E", "S1-01", "agent", "shipped", "n", runner: runner)

      assert argv_log(calls) == []
    end

    test "release argv carries the status and note" do
      {runner, calls} = scripted_runner(fn _argv -> {"ok", 0} end)

      assert :ok =
               EOS.release(
                 tmp_repo(),
                 "specs/EPIC_001_SDL",
                 "S1-01",
                 "amcp-node",
                 "done",
                 "gated verified",
                 runner: runner
               )

      [release_argv, _render] = argv_log(calls)

      assert Enum.slice(release_argv, 1, 9) ==
               [
                 "release",
                 "S1-01",
                 "--epic",
                 "specs/EPIC_001_SDL",
                 "--agent",
                 "amcp-node",
                 "--status",
                 "done",
                 "--note"
               ]
    end
  end

  describe "reserve/5" do
    test "returns the reserved card id from the last output line" do
      {runner, _} = scripted_runner(fn _argv -> {"S1-02\n", 0} end)

      assert {:ok, "S1-02"} =
               EOS.reserve(tmp_repo(), "specs/EPIC_001_SDL", "S1", "amcp-node", runner: runner)
    end
  end

  describe "bind_evidence/4 and complete_card/5" do
    setup do
      repo = tmp_repo()
      epic = "specs/EPIC_001_SDL"
      work_dir = Path.join([repo, epic, "_eos", "work"])
      File.mkdir_p!(work_dir)
      File.cp!(Path.join(@fixtures, "card.md"), Path.join(work_dir, "S1-01.md"))
      {:ok, repo: repo, epic: epic}
    end

    defp sample_binding do
      %{
        card_id: "S1-01",
        claim_id: "AMCP-S1-01",
        title: "clamp/3 fix verified by the SDLC 5-gate stack",
        summary: "The candidate passed all five gates on the patched tree.",
        reuse: "Promote only while this binding is fresh.",
        remaining: "Human promotes the patch.",
        verdict: "established",
        resolution: "answered",
        heading: "Verified patch — issue-4",
        section_body: "- Gate status: verified\n- Files changed: lib/sandbox_calc.ex\n"
      }
    end

    test "writes evidence, claim, and card reference; hash is the section hash", %{
      repo: repo,
      epic: epic
    } do
      {runner, calls} = scripted_runner(fn _argv -> {"", 0} end)

      assert {:ok,
              %{claim_id: "AMCP-S1-01", evidence_path: "evidence/S1-01-evidence.md", sha256: sha}} =
               EOS.bind_evidence(repo, epic, sample_binding(), runner: runner)

      evidence_text = File.read!(Path.join([repo, epic, "evidence", "S1-01-evidence.md"]))
      assert {:ok, ^sha} = EOS.section_sha256(evidence_text, "Verified patch — issue-4")

      claims = File.read!(Path.join([repo, epic, "_eos", "audit", "claims.yaml"]))
      assert claims =~ "- id: AMCP-S1-01"
      assert claims =~ "sha256: #{sha}"
      assert claims =~ "heading: \"Verified patch — issue-4\""
      assert claims =~ "owners:\n  - S1-01"

      card = File.read!(Path.join([repo, epic, "_eos", "work", "S1-01.md"]))
      assert card =~ ~s(evidence: ["evidence/S1-01-evidence.md"])

      # the bind finishes with a render
      assert Enum.any?(argv_log(calls), &("render" in &1))
    end

    test "re-binding replaces the section and updates the claim hash", %{repo: repo, epic: epic} do
      {runner, _} = scripted_runner(fn _argv -> {"", 0} end)

      assert {:ok, %{sha256: first}} =
               EOS.bind_evidence(repo, epic, sample_binding(), runner: runner)

      updated = %{
        sample_binding()
        | section_body:
            "- Gate status: verified\n- Files changed: lib/sandbox_calc.ex, lib/other.ex\n"
      }

      assert {:ok, %{sha256: second}} = EOS.bind_evidence(repo, epic, updated, runner: runner)
      assert first != second

      claims = File.read!(Path.join([repo, epic, "_eos", "audit", "claims.yaml"]))
      assert claims =~ "sha256: #{second}"
      refute claims =~ "sha256: #{first}"
      # still exactly one claim with this id
      assert claims |> String.split("- id: AMCP-S1-01") |> length() == 2
    end

    test "complete_card binds, releases, and returns the stale scan", %{repo: repo, epic: epic} do
      {runner, calls} =
        scripted_runner(fn argv ->
          if "stale" in argv do
            {Jason.encode!(%{"count" => 0, "items" => []}), 0}
          else
            {"", 0}
          end
        end)

      completion = %{
        release_status: "done",
        note: "gated verified",
        binding: sample_binding()
      }

      assert {:ok, %{stale: %{count: 0}}} =
               EOS.complete_card(repo, epic, %{card_id: "S1-01", agent: "amcp-node"}, completion,
                 runner: runner
               )

      argvs = argv_log(calls)
      assert Enum.any?(argvs, &("release" in &1))
      assert Enum.any?(argvs, &("stale" in &1))
    end

    test "complete_card still releases (blocked) when the bind fails", %{repo: repo, epic: epic} do
      # Remove the card file: the bind must fail at the
      # card-evidence step, after claims were written.
      File.rm!(Path.join([repo, epic, "_eos", "work", "S1-01.md"]))

      {runner, calls} = scripted_runner(fn _argv -> {"", 0} end)

      completion = %{release_status: "done", note: "gated verified", binding: sample_binding()}

      assert {:error, {:bind_failed, _reason}} =
               EOS.complete_card(repo, epic, %{card_id: "S1-01", agent: "amcp-node"}, completion,
                 runner: runner
               )

      release = Enum.find(argv_log(calls), &("release" in &1))
      assert release
      assert "blocked" in release
    end
  end

  describe "patched_file_hashes/3" do
    test "hashes the post-patch tree and never touches the source" do
      suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
      repo = Path.join(System.tmp_dir!(), "eos_patch_test_#{suffix}")
      File.mkdir_p!(Path.join(repo, "lib"))
      File.write!(Path.join([repo, "lib", "a.ex"]), "defmodule A, do: :old\n")
      {_, 0} = System.cmd("git", ["init", "-q"], cd: repo)
      {_, 0} = System.cmd("git", ["add", "-A"], cd: repo)

      {_, 0} =
        System.cmd("git", ["-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "base"],
          cd: repo
        )

      patch = """
      diff --git a/lib/a.ex b/lib/a.ex
      --- a/lib/a.ex
      +++ b/lib/a.ex
      @@ -1 +1 @@
      -defmodule A, do: :old
      +defmodule A, do: :new
      """

      assert {:ok, %{"lib/a.ex" => hash}} = EOS.patched_file_hashes(repo, patch, ["lib/a.ex"])

      expected =
        :crypto.hash(:sha256, "defmodule A, do: :new\n") |> Base.encode16(case: :lower)

      assert hash == expected
      assert File.read!(Path.join([repo, "lib", "a.ex"])) == "defmodule A, do: :old\n"
    end
  end

  describe "fail-closed host execution (2026-12-13)" do
    setup do
      previous = Application.get_env(:cybernetic, EOS)
      Application.delete_env(:cybernetic, EOS)

      on_exit(fn ->
        if previous,
          do: Application.put_env(:cybernetic, EOS, previous),
          else: Application.delete_env(:cybernetic, EOS)
      end)

      :ok
    end

    # A board whose epic.py proves execution by writing a
    # marker. With no operator runner configured, no
    # board command may ever run it on the host.
    defp marker_repo do
      repo = tmp_repo()
      marker = Path.join(repo, "EXECUTED")

      File.write!(
        Path.join([repo, "eos", "epic.py"]),
        "open(#{inspect(marker)}, 'w').write('ran')\n"
      )

      {repo, marker}
    end

    test "every board command refuses without an injected runner; epic.py never runs" do
      {repo, marker} = marker_repo()
      epic = "specs/EPIC_001_SDL"

      assert {:error, :eos_host_execution_disabled} = EOS.ready(repo, epic)
      assert {:error, :eos_host_execution_disabled} = EOS.stale(repo)
      assert {:error, :eos_host_execution_disabled} = EOS.reserve(repo, epic, "S1", "agent")

      assert {:error, :eos_host_execution_disabled} =
               EOS.claim(repo, epic, "S1-01", "agent", [])

      assert {:error, :eos_host_execution_disabled} =
               EOS.release(repo, epic, "S1-01", "agent", "todo", "note")

      refute File.exists?(marker)
    end

    test "a non-function runner config refuses the same way" do
      {repo, marker} = marker_repo()

      assert {:error, :eos_host_execution_disabled} =
               EOS.ready(repo, "specs/E", runner: "python3")

      Application.put_env(:cybernetic, EOS, runner: :host)
      assert {:error, :eos_host_execution_disabled} = EOS.stale(repo)
      refute File.exists?(marker)
    end

    test "bind_evidence refuses before writing when no runner is configured" do
      {repo, marker} = marker_repo()
      epic = "specs/EPIC_001_SDL"
      work_dir = Path.join([repo, epic, "_eos", "work"])
      File.mkdir_p!(work_dir)
      File.cp!(Path.join(@fixtures, "card.md"), Path.join(work_dir, "S1-01.md"))

      binding = %{
        card_id: "S1-01",
        claim_id: "AMCP-S1-01",
        title: "t",
        summary: "s",
        reuse: "r",
        remaining: "none",
        verdict: "established",
        resolution: "answered",
        heading: "Verified patch — issue-4",
        section_body: "- Gate status: verified\n"
      }

      assert {:error, :eos_host_execution_disabled} = EOS.bind_evidence(repo, epic, binding)
      refute File.exists?(Path.join([repo, epic, "evidence", "S1-01-evidence.md"]))
      refute File.exists?(Path.join([repo, epic, "_eos", "audit", "claims.yaml"]))
      refute File.exists?(marker)
    end

    test "patched_file_hashes refuses absolute, escaping, and symlinked paths" do
      suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
      repo = Path.join(System.tmp_dir!(), "eos_patch_guard_#{suffix}")
      File.mkdir_p!(Path.join(repo, "lib"))
      File.write!(Path.join([repo, "lib", "a.ex"]), "defmodule A, do: :old\n")
      File.ln_s!("/etc/hostname", Path.join([repo, "lib", "link"]))
      # Symlinked intermediate directory: lstat of the
      # full path alone would follow it to /etc/hostname.
      File.ln_s!("/etc", Path.join([repo, "lib", "d"]))
      {_, 0} = System.cmd("git", ["init", "-q"], cd: repo)

      patch = """
      diff --git a/lib/a.ex b/lib/a.ex
      --- a/lib/a.ex
      +++ b/lib/a.ex
      @@ -1 +1 @@
      -defmodule A, do: :old
      +defmodule A, do: :new
      """

      assert {:ok, hashes} =
               EOS.patched_file_hashes(repo, patch, [
                 "lib/a.ex",
                 "lib/link",
                 "lib/d/hostname",
                 "../outside",
                 "/etc/hostname"
               ])

      assert Map.keys(hashes) == ["lib/a.ex"]
    end

    test "patched_file_hashes does not run target git filter drivers" do
      suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
      repo = Path.join(System.tmp_dir!(), "eos_patch_filter_#{suffix}")
      marker = Path.join(repo, "FILTER_RAN")
      File.mkdir_p!(Path.join(repo, "lib"))
      File.write!(Path.join([repo, "lib", "a.ex"]), "defmodule A, do: :old\n")
      File.write!(Path.join(repo, ".gitattributes"), "* filter=x\n")
      {_, 0} = System.cmd("git", ["init", "-q"], cd: repo)

      {_, 0} =
        System.cmd(
          "git",
          ["config", "filter.x.smudge", "touch #{marker}; cat"],
          cd: repo
        )

      {_, 0} =
        System.cmd("git", ["config", "filter.x.clean", "touch #{marker}; cat"], cd: repo)

      patch = """
      diff --git a/lib/a.ex b/lib/a.ex
      --- a/lib/a.ex
      +++ b/lib/a.ex
      @@ -1 +1 @@
      -defmodule A, do: :old
      +defmodule A, do: :new
      """

      assert {:ok, %{"lib/a.ex" => _hash}} =
               EOS.patched_file_hashes(repo, patch, ["lib/a.ex"])

      refute File.exists?(marker)
    end
  end
end
