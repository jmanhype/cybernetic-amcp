defmodule Cybernetic.Trust.DoorbellPolicyFeedTest do
  @moduledoc """
  B3 UNI-zrca, Decision 19: the producer half of the
  doorbell policy receipt feed. Fixture-signed envelope
  shaped like the B1 policy tests; fixture key only, no
  real key material.

  Since Leg CN the producer appends every decision to
  the audit chain before publishing (the basis-1 cure),
  so these tests run against a supervised audit log,
  like the intake tests.
  """
  use ExUnit.Case, async: false

  alias Cybernetic.Audit.Log
  alias Cybernetic.Trust.{DoorbellPolicyFeed, EnvelopePolicy, EnvelopeVerify}

  @now DateTime.to_unix(~U[2026-12-15 22:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}
  @granted "example-owner/example-repo"
  @ungranted "example-owner/example-fleet"

  setup do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    dir = Path.join(System.tmp_dir!(), "doorbell_policy_feed_test_#{suffix}")
    File.mkdir_p!(dir)
    start_supervised!({Log, dir: dir, name: Log})
    :ok
  end

  defp envelope do
    env = %{
      "repos" => [
        %{
          "path_glob" => "example-owner/example-repo/**",
          "actions" => ["read_only", "branch", "commit_local"]
        }
      ],
      "spend" => %{"currency" => "USD", "total_cap" => 0, "per_item_cap" => 0},
      "external" => %{"domains" => [], "enabled" => false},
      "denied_actions" => ["push", "merge", "external", "spend"],
      "expiry_review_date" => "2027-01-25",
      "signature_alg" => "hmac-sha256",
      "key_id" => "anchor-2026-12",
      "signer" => "Jay Guthrie",
      "signed_at" => "2026-12-16T04:07:06Z"
    }

    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp feed_path do
    # Collision-proof across processes and VM restarts:
    # System.unique_integer/1 restarts its sequence in
    # every VM, so back-to-back or concurrent suite
    # processes drew the same integer and shared one /tmp
    # filename — the refusal test then saw another run's
    # feed file (Leg CU Step 5 identification; fixed in
    # the 2026-12-24 pathfix leg). Each call now gets its
    # own directory, named with the OS pid plus 64 bits of
    # strong randomness and created exclusively
    # (File.mkdir!/1 raises rather than share a path).
    suffix = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

    dir =
      Path.join(
        System.tmp_dir!(),
        "doorbell-policy-feed-producer-#{System.get_pid()}-#{suffix}"
      )

    File.mkdir!(dir)
    Path.join(dir, "feed.json")
  end

  defp decision_entries do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] == "envelope_policy_decision"))
  end

  test "an approved decision is published as a validating receipt, mode 0600" do
    path = feed_path()

    assert {:ok, receipt} = DoorbellPolicyFeed.emit(envelope(), @keys, @granted, path, @now)
    assert receipt["verdict"] == "approved"
    assert receipt["action"] == "read_only"
    assert receipt["repo"] == @granted

    assert {:ok, decoded} = path |> File.read!() |> Jason.decode()
    assert decoded == receipt
    # The published artifact carries the audit extras;
    # it validates exactly as consumers validate it —
    # extras dropped first.
    assert :ok = EnvelopePolicy.validate_receipt(Map.drop(decoded, ["audit_seq", "ok"]))
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
  end

  test "the decision is appended to the audit chain before publishing, and the receipt names the entry" do
    path = feed_path()

    assert {:ok, receipt} = DoorbellPolicyFeed.emit(envelope(), @keys, @granted, path, @now)
    assert is_integer(receipt["audit_seq"])
    assert receipt["ok"] == true

    assert [entry] = decision_entries()
    assert entry["seq"] == receipt["audit_seq"]
    assert entry["payload"]["decision_id"] == receipt["decision_id"]
    assert entry["payload"]["receipt_hash"] == receipt["receipt_hash"]
    assert entry["payload"]["verdict"] == "approved"
  end

  test "a refused decision is returned and creates no feed where none stood" do
    path = feed_path()

    assert {:refused, receipt} = DoorbellPolicyFeed.emit(envelope(), @keys, @ungranted, path, @now)
    assert receipt["verdict"] == "refused"
    assert receipt["reasons"] == ["repo_action_not_granted:read_only"]
    refute File.exists?(path)

    # The refusal is still appended — the chain is the
    # provenance for a hand-written feed too — and the
    # returned receipt names its entry.
    assert is_integer(receipt["audit_seq"])
    assert receipt["ok"] == false
    assert [entry] = decision_entries()
    assert entry["seq"] == receipt["audit_seq"]
    assert entry["payload"]["decision_id"] == receipt["decision_id"]
  end

  test "a refused decision leaves the standing feed untouched" do
    path = feed_path()
    assert {:ok, _receipt} = DoorbellPolicyFeed.emit(envelope(), @keys, @granted, path, @now)
    standing = File.read!(path)

    assert {:refused, _receipt} =
             DoorbellPolicyFeed.emit(envelope(), @keys, @ungranted, path, @now + 10)

    assert File.read!(path) == standing
  end

  test "a second approved emit replaces the first receipt" do
    path = feed_path()
    assert {:ok, first} = DoorbellPolicyFeed.emit(envelope(), @keys, @granted, path, @now)

    assert {:ok, second} = DoorbellPolicyFeed.emit(envelope(), @keys, @granted, path, @now + 60)
    assert second["decided_at"] != first["decided_at"]
    assert second["audit_seq"] > first["audit_seq"]
    assert {:ok, decoded} = path |> File.read!() |> Jason.decode()
    assert decoded == second
  end

  test "with the audit log down, nothing is published" do
    stop_supervised!(Cybernetic.Audit.Log)
    path = feed_path()

    assert {:error, :audit_unavailable} =
             DoorbellPolicyFeed.emit(envelope(), @keys, @granted, path, @now)

    refute File.exists?(path)
  end

  test "the decision entry type has exactly two writers in the kit (pinned sole-writer property)" do
    # The consumer's provenance binding does not read
    # the daemon's origin stamps; its origin guarantee
    # rests on this fact, cited in both moduledocs: the
    # only appends of :envelope_policy_decision in the
    # kit are FleetControl's authenticated
    # policy_decision route and this producer. The pin
    # is an allowlist of every file that mentions the
    # entry type at all — the two writers plus the
    # readers — compared by relative path (Leg CN
    # round-2 hardening: a literal-call scan would miss
    # a writer that names the type anywhere else, in
    # any call shape; a file that mentions the type is
    # a file a reviewer must account for). If a further
    # file ever mentions it, this test fails and the
    # binding's documentation must be revisited before
    # it can be trusted again. (Revisited at the
    # UNI-asy3 wiring leg, 2026-12-24: a third reader,
    # Goldrush.WorkCreation, verifies the same
    # provenance binding for the receipt-feed creation
    # policy; the writer set is unchanged.)
    mentioning =
      [File.cwd!(), "lib", "**", "*.ex"]
      |> Path.join()
      |> Path.wildcard()
      |> Enum.filter(fn file ->
        file
        |> File.read!()
        |> String.contains?("envelope_policy_decision")
      end)
      |> Enum.map(&Path.relative_to(&1, File.cwd!()))
      |> Enum.sort()

    assert mentioning == [
             "lib/cybernetic/fleet_control.ex",
             "lib/cybernetic/goldrush/work_creation.ex",
             "lib/cybernetic/trust/doorbell_policy_feed.ex",
             "lib/cybernetic/workloads/sdlc/commit_executor.ex",
             "lib/cybernetic/workloads/sdlc/doorbell_intake.ex"
           ]

    # And per file, the append itself: exactly one
    # occurrence in each writer, none in either reader —
    # a second writer hidden inside an allowlisted file
    # fails here (Opus round-3 note 1 tightening).
    appends =
      Map.new(mentioning, fn relative ->
        count =
          [File.cwd!(), relative]
          |> Path.join()
          |> File.read!()
          |> String.split("record_sync(:envelope_policy_decision")
          |> length()
          |> Kernel.-(1)

        {relative, count}
      end)

    assert appends == %{
             "lib/cybernetic/fleet_control.ex" => 1,
             "lib/cybernetic/goldrush/work_creation.ex" => 0,
             "lib/cybernetic/trust/doorbell_policy_feed.ex" => 1,
             "lib/cybernetic/workloads/sdlc/commit_executor.ex" => 0,
             "lib/cybernetic/workloads/sdlc/doorbell_intake.ex" => 0
           }
  end
end
