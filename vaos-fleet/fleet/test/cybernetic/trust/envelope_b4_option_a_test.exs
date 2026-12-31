defmodule Cybernetic.Trust.EnvelopeB4OptionATest do
  @moduledoc """
  B4 Option A amendment fixtures (Jay-ruled 2026-12-24,
  auto-PR only, merge stays Jay's). Fixture key only; the
  envelope shapes mirror the live 485ec425 envelope and the
  prepared unsigned B4 amendment (hash 24c437e5…).

  Proves, against the amended verifier/policy:
    (a) an envelope weakened BEYOND the ruling is refused
        (merge, external, or spend dropped from denied);
    (b) the amended envelope (denied = merge/external/spend,
        push_branch/pr_create granted on the two repos)
        verifies, and the policy gate approves exactly the
        named repo actions inside their globs — while the
        generic `push` action, `merge`, any external
        request, and push_branch on an ungranted repo all
        still refuse; and the push-shaped actions enforce
        the promotion clause's vaos/* branch name in code
        (B4 cure, Opus HOLD basis): push_branch to main or
        master refuses, a missing branch refuses, and
        pr_create's head branch is held to the same rule;
        and the name is validated as a whole ref name, so
        refspec spellings like vaos/x:main — whose git
        destination is the default branch — refuse too
        (B4 cure follow-up, Opus delta HOLD basis);
    (c) the current live envelope (485ec425 shape, denied
        still including push) still verifies and decides
        exactly as before.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Trust.{EnvelopePolicy, EnvelopeVerify}

  @now DateTime.to_unix(~U[2026-12-24 23:00:00Z])
  @key String.duplicate("k", 32)
  @keys %{hmac_keyring: [%{key_id: "anchor-2026-12", key: @key, status: :active}]}

  defp sign(env) do
    {:ok, hash} = EnvelopeVerify.full_coverage_hash(env)
    signature = :crypto.mac(:hmac, :sha256, @key, hash) |> Base.encode16(case: :lower)
    Map.merge(env, %{"full_coverage_hash" => hash, "signature" => signature})
  end

  defp base(overrides) do
    Map.merge(
      %{
        "repos" => [
          %{
            "path_glob" => "cybernetic-amcp/**",
            "actions" => ["read_only", "branch", "commit_local"]
          },
          %{"path_glob" => "vaos-fleet-jay-test/**", "actions" => ["read_only"]},
          %{
            "path_glob" => "recastroom-studio/**",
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
        "signed_at" => "2026-12-24T23:00:00Z"
      },
      overrides
    )
  end

  # The B4 Option A amendment shape: push dropped from
  # denied; push_branch/pr_create granted on the two repos.
  defp amended(overrides \\ %{}) do
    grants = ["read_only", "branch", "commit_local", "push_branch", "pr_create"]

    base(
      Map.merge(
        %{
          "repos" => [
            %{"path_glob" => "cybernetic-amcp/**", "actions" => grants},
            %{"path_glob" => "vaos-fleet-jay-test/**", "actions" => ["read_only"]},
            %{"path_glob" => "recastroom-studio/**", "actions" => grants}
          ],
          "denied_actions" => ["merge", "external", "spend"]
        },
        overrides
      )
    )
    |> sign()
  end

  test "(c) current live envelope shape still verifies under the amended verifier" do
    env = base(%{}) |> sign()
    assert :ok = EnvelopeVerify.verify(env, @keys, @now)

    assert {:approved, _} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "commit_local", "repo" => "cybernetic-amcp/fleet"},
               @keys,
               @now
             )

    # push still envelope-denied under the live shape.
    assert {:refused, receipt} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "push", "repo" => "cybernetic-amcp"},
               @keys,
               @now
             )

    assert receipt["reasons"] == ["denied_action:push"]
  end

  test "(b) amended envelope verifies" do
    assert :ok = EnvelopeVerify.verify(amended(), @keys, @now)
  end

  test "(a) weakened beyond the ruling refuses: merge/external/spend are still required-denied" do
    for dropped <- ["merge", "external", "spend"] do
      denied = ["merge", "external", "spend"] -- [dropped]
      env = amended(%{"denied_actions" => denied})

      assert {:error, :denied_actions_weakened} = EnvelopeVerify.verify(env, @keys, @now),
             "dropping #{dropped} from denied must refuse"
    end

    # The pre-ruling required list is not smuggled back either:
    # an envelope denying nothing at all refuses the same way.
    env = amended(%{"denied_actions" => []})
    assert {:error, :denied_actions_weakened} = EnvelopeVerify.verify(env, @keys, @now)
  end

  test "(b) policy gate: named repo actions approve inside their globs only" do
    env = amended()

    # The push-shaped actions carry their vaos/* branch
    # (branch for push_branch, head for pr_create — the
    # branch-name enforcement proven separately below);
    # these cases isolate the glob grant itself.
    for {action, repo, branch_field} <- [
          {"push_branch", "cybernetic-amcp/fleet", "branch"},
          {"push_branch", "recastroom-studio/studio", "branch"},
          {"pr_create", "cybernetic-amcp", "head"},
          {"pr_create", "recastroom-studio", "head"}
        ] do
      request = %{"action" => action, "repo" => repo, branch_field => "vaos/x"}

      assert {:approved, receipt} = EnvelopePolicy.decide(env, request, @keys, @now),
             "#{action} on #{repo} must approve"

      assert receipt["reasons"] == []
    end

    # vaos-fleet-jay-test/** is read_only in the amendment:
    # push_branch there is not granted.
    assert {:refused, r} =
             EnvelopePolicy.decide(
               env,
               %{
                 "action" => "push_branch",
                 "repo" => "vaos-fleet-jay-test/fleet",
                 "branch" => "vaos/x"
               },
               @keys,
               @now
             )

    assert r["reasons"] == ["repo_action_not_granted:push_branch"]

    # Ungranted repo refuses too.
    assert {:refused, r2} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "pr_create", "repo" => "other-repo/x", "head" => "vaos/x"},
               @keys,
               @now
             )

    assert r2["reasons"] == ["repo_action_not_granted:pr_create"]
  end

  test "(b) push_branch/pr_create are NOT a general external grant" do
    env = amended()

    # The generic push action is not a repo action: refused,
    # never approved, even under the amended envelope.
    assert {:refused, r1} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "push", "repo" => "cybernetic-amcp"},
               @keys,
               @now
             )

    assert r1["reasons"] == ["unknown_action"]

    # merge stays envelope-denied.
    assert {:refused, r2} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "merge", "repo" => "cybernetic-amcp"},
               @keys,
               @now
             )

    assert r2["reasons"] == ["denied_action:merge"]

    # An external call riding on an approved repo action
    # still refuses: external stays disabled. (The vaos/*
    # branch is valid, so the external refusal is the only
    # reason — this case isolates the external check.)
    assert {:refused, r3} =
             EnvelopePolicy.decide(
               env,
               %{
                 "action" => "push_branch",
                 "repo" => "cybernetic-amcp",
                 "branch" => "vaos/x",
                 "external_domain" => "api.github.com"
               },
               @keys,
               @now
             )

    assert r3["reasons"] == ["external_disabled"]

    # The external action itself stays envelope-denied.
    assert {:refused, r4} =
             EnvelopePolicy.decide(env, %{"action" => "external"}, @keys, @now)

    assert r4["reasons"] == ["denied_action:external"]
  end

  # Branch-name enforcement fixtures (B4 cure, Opus HOLD
  # basis 2026-12-24): before the cure, check_repo_action
  # approved push_branch to ANY branch — a direct push to
  # the default branch would effect a merge without Jay's
  # tap, which Option A rules out. The promotion clause's
  # vaos/* requirement is now enforced in code.

  test "(b) push_branch to a default branch refuses: main and master" do
    env = amended()

    for branch <- ["main", "master"] do
      assert {:refused, receipt} =
               EnvelopePolicy.decide(
                 env,
                 %{
                   "action" => "push_branch",
                   "repo" => "cybernetic-amcp",
                   "branch" => branch
                 },
                 @keys,
                 @now
               ),
             "push_branch to #{branch} must refuse"

      assert receipt["reasons"] == ["branch_is_default"]
      # The refusal receipt still validates, so it can be
      # audited in the established pattern.
      assert :ok = EnvelopePolicy.validate_receipt(receipt)
    end
  end

  test "(b) push_branch with no branch refuses; malformed branches refuse" do
    env = amended()

    # No branch field at all.
    assert {:refused, r1} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "push_branch", "repo" => "cybernetic-amcp"},
               @keys,
               @now
             )

    assert r1["reasons"] == ["branch_required"]

    # Branches that are not vaos/<name>: another prefix, a
    # bare vaos, vaos/ with no name, an empty string.
    for branch <- ["feature/x", "vaos", "vaos/", ""] do
      assert {:refused, receipt} =
               EnvelopePolicy.decide(
                 env,
                 %{
                   "action" => "push_branch",
                   "repo" => "cybernetic-amcp",
                   "branch" => branch
                 },
                 @keys,
                 @now
               ),
             "push_branch to #{inspect(branch)} must refuse"

      assert receipt["reasons"] == ["branch_malformed"]
    end
  end

  test "(b) push_branch to a vaos/* branch approves" do
    env = amended()

    assert {:approved, receipt} =
             EnvelopePolicy.decide(
               env,
               %{
                 "action" => "push_branch",
                 "repo" => "cybernetic-amcp",
                 "branch" => "vaos/x"
               },
               @keys,
               @now
             )

    assert receipt["reasons"] == []
  end

  test "(b) pr_create head must be vaos/*: non-vaos head refuses, vaos head approves" do
    env = amended()

    # Non-vaos/* head refuses as malformed.
    assert {:refused, r1} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "pr_create", "repo" => "cybernetic-amcp", "head" => "feature/x"},
               @keys,
               @now
             )

    assert r1["reasons"] == ["branch_malformed"]

    # A default-branch head refuses with the default reason.
    assert {:refused, r2} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "pr_create", "repo" => "cybernetic-amcp", "head" => "main"},
               @keys,
               @now
             )

    assert r2["reasons"] == ["branch_is_default"]

    # No head at all refuses as required.
    assert {:refused, r3} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "pr_create", "repo" => "cybernetic-amcp"},
               @keys,
               @now
             )

    assert r3["reasons"] == ["branch_required"]

    # A vaos/* head approves.
    assert {:approved, receipt} =
             EnvelopePolicy.decide(
               env,
               %{"action" => "pr_create", "repo" => "cybernetic-amcp", "head" => "vaos/x"},
               @keys,
               @now
             )

    assert receipt["reasons"] == []
  end

  # Whole-string ref-name fixtures (B4 cure follow-up,
  # Opus delta HOLD basis 2026-12-24): the first cure
  # checked only the vaos/ prefix (split on the first
  # "/"), so spellings whose remainder is not a branch
  # name at all still approved — above all vaos/x:main,
  # a git refspec whose destination is main: a push to
  # the default branch in another spelling, the original
  # defect reachable through the colon. The check is now
  # over the whole string: exactly vaos/<name>, with
  # <name> a valid, unambiguous branch ref name.
  @refspec_shapes [
    # a git refspec whose destination is the default branch
    "vaos/x:main",
    "vaos/x:refs/heads/main",
    # whitespace — two refspecs if an executor interpolates
    "vaos/x main",
    # dot-dot traversal out of the vaos namespace
    "vaos/../main",
    # trailing slash — ends mid-path
    "vaos/x/",
    # empty path component
    "vaos/x//y",
    # trailing dot
    "vaos/x.",
    # .lock suffix, and .lock as a path component
    "vaos/x.lock",
    "vaos/x.lock/y",
    # reflog syntax
    "vaos/@{x}"
  ]

  test "(b) push_branch: refspec and ambiguous branch spellings refuse as malformed" do
    env = amended()

    for branch <- @refspec_shapes do
      assert {:refused, receipt} =
               EnvelopePolicy.decide(
                 env,
                 %{
                   "action" => "push_branch",
                   "repo" => "cybernetic-amcp",
                   "branch" => branch
                 },
                 @keys,
                 @now
               ),
             "push_branch to #{inspect(branch)} must refuse"

      assert receipt["reasons"] == ["branch_malformed"]
      # The refusal receipt still validates, so it can be
      # audited in the established pattern; the untrusted
      # branch text never enters it.
      assert :ok = EnvelopePolicy.validate_receipt(receipt)
    end
  end

  test "(b) pr_create: refspec and ambiguous head spellings refuse as malformed" do
    env = amended()

    for head <- @refspec_shapes do
      assert {:refused, receipt} =
               EnvelopePolicy.decide(
                 env,
                 %{
                   "action" => "pr_create",
                   "repo" => "cybernetic-amcp",
                   "head" => head
                 },
                 @keys,
                 @now
               ),
             "pr_create with head #{inspect(head)} must refuse"

      assert receipt["reasons"] == ["branch_malformed"]
      assert :ok = EnvelopePolicy.validate_receipt(receipt)
    end
  end

  test "(b) push_branch/pr_create approve well-formed vaos names" do
    env = amended()

    for {action, branch_field} <- [{"push_branch", "branch"}, {"pr_create", "head"}],
        branch <- ["vaos/x", "vaos/fix-123.a"] do
      request = %{"action" => action, "repo" => "cybernetic-amcp", branch_field => branch}

      assert {:approved, receipt} = EnvelopePolicy.decide(env, request, @keys, @now),
             "#{action} with #{branch_field} #{inspect(branch)} must approve"

      assert receipt["reasons"] == []
    end
  end
end
