defmodule Vaos.Ledger.Epistemic.Stage1CorrectnessTest do
  @moduledoc """
  Tests for the "Proper and Whole" program, Stage 1 (P0 items 1-7).

  See ~/workspace/research_notes/ledger-proper-whole-20261209/report.md.
  """
  use ExUnit.Case

  alias Vaos.Ledger.Epistemic.{Ledger, Models}

  defp tmp_path(tag) do
    Path.join(System.tmp_dir!(), "ledger_stage1_#{tag}_#{:rand.uniform(999_999)}.json")
  end

  defp stop_if_running(name) do
    if pid = GenServer.whereis(name) do
      try do
        GenServer.stop(pid)
      catch
        :exit, _ -> :ok
      end
    end
  end

  setup do
    stop_if_running(Ledger)
    :ok
  end

  # GenServer init returning {:stop, reason} also sends an exit signal to
  # the linked caller; trap exits so the {:error, reason} return value of
  # start_link/1 (the host-facing surface) can be asserted.
  defp start_corrupt(path, name) do
    Process.flag(:trap_exit, true)
    result = Ledger.start_link(path: path, name: name)
    Process.flag(:trap_exit, false)
    result
  end

  describe "item 3/4: construction-time clamping and strict clamp/1" do
    test "Evidence.new clamps strength and confidence to [0, 1]" do
      ev = Models.Evidence.new(claim_id: "c", summary: "s", strength: 5.0, confidence: -3.0)
      assert ev.strength == 1.0
      assert ev.confidence == 0.0
    end

    test "Assumption.new clamps risk" do
      a = Models.Assumption.new(claim_id: "c", text: "t", risk: 2.5)
      assert a.risk == 1.0
    end

    test "Attack.new clamps severity" do
      atk = Models.Attack.new(claim_id: "c", description: "d", severity: -3.0)
      assert atk.severity == 0.0
    end

    test "EvalRun.new clamps score" do
      run = Models.EvalRun.new(claim_id: "c", score: 5.0)
      assert run.score == 1.0
    end

    test "InnovationHypothesis.new clamps its score fields" do
      hyp =
        Models.InnovationHypothesis.new(
          title: "h",
          overall_score: 7.0,
          leverage: -1.0,
          testability: 0.5
        )

      assert hyp.overall_score == 1.0
      assert hyp.leverage == 0.0
      assert hyp.testability == 0.5
    end

    test "Models.clamp/1 raises an explicit error on non-numeric input" do
      assert_raise ArgumentError, fn -> Models.clamp("high") end
      assert_raise ArgumentError, fn -> Models.clamp(nil) end
    end

    test "construction with non-numeric [0,1] field raises instead of coercing" do
      assert_raise ArgumentError, fn ->
        Models.Evidence.new(claim_id: "c", summary: "s", strength: "strong")
      end
    end
  end

  describe "item 2: neutral prior at zero evidence" do
    test "Claim.new defaults confidence to the neutral prior 0.5" do
      claim = Models.Claim.new(title: "T", statement: "S")
      assert claim.confidence == 0.5
    end

    test "metrics for a claim with no evidence: belief 0.5, ignorance 1.0, disagreement 0.0" do
      path = tmp_path("no_evidence")
      {:ok, _} = Ledger.start_link(path: path)
      claim = Ledger.add_claim(title: "T", statement: "S")

      metrics = Ledger.claim_metrics(claim.id)
      assert metrics["belief"] == 0.5
      assert metrics["ignorance"] == 1.0
      assert metrics["disagreement"] == 0.0

      stop_if_running(Ledger)
      File.rm(path)
    end

    test "balanced support and contradict yields high disagreement, lower ignorance" do
      path = tmp_path("balanced")
      {:ok, _} = Ledger.start_link(path: path)
      claim = Ledger.add_claim(title: "T", statement: "S")

      Ledger.add_evidence(
        claim_id: claim.id,
        summary: "for",
        direction: :support,
        strength: 0.9,
        confidence: 0.8
      )

      Ledger.add_evidence(
        claim_id: claim.id,
        summary: "against",
        direction: :contradict,
        strength: 0.9,
        confidence: 0.8
      )

      metrics = Ledger.claim_metrics(claim.id)
      assert metrics["disagreement"] > 0.9
      assert metrics["ignorance"] < 0.5
      assert metrics["belief"] == 0.5

      stop_if_running(Ledger)
      File.rm(path)
    end
  end

  describe "item 1: refresh is a pure function of the evidence set" do
    test "confidence matches the closed-form update and is idempotent under saves/refresh/reload" do
      path = tmp_path("idempotent")
      {:ok, _} = Ledger.start_link(path: path)
      claim = Ledger.add_claim(title: "T", statement: "S")

      Ledger.add_evidence(
        claim_id: claim.id,
        summary: "E",
        direction: :support,
        strength: 0.8,
        confidence: 0.9
      )

      # manual source ceiling caps confidence at 0.8, so weight = 0.8 * 0.8 = 0.64
      # posterior = (2/(2+0.64)) * 0.5 + (0.64/(2+0.64)) * 1.0 = 0.62121...
      {:ok, claim1} = Ledger.get_claim(claim.id)
      c1 = claim1.confidence
      assert_in_delta c1, 0.6212, 0.001

      # Repeated saves and refreshes must not move confidence.
      Ledger.save()
      Ledger.save()
      Ledger.refresh_all()
      Ledger.refresh_claim(claim.id)
      {:ok, claim_again} = Ledger.get_claim(claim.id)
      assert claim_again.confidence == c1

      # Nor must a reload.
      stop_if_running(Ledger)
      {:ok, _} = Ledger.start_link(path: path)
      {:ok, claim_reloaded} = Ledger.get_claim(claim.id)
      assert claim_reloaded.confidence == c1

      stop_if_running(Ledger)
      File.rm(path)
    end
  end

  describe "item 5: persisted enum values are whitelisted, never atomized" do
    test "unknown persisted enum strings fall back to defaults and create no atoms" do
      path = tmp_path("atoms")
      marker = "zz_no_such_status_#{:rand.uniform(999_999)}"

      payload = %{
        "schema_version" => 7,
        "claims" => [
          %{
            "id" => "claim_x",
            "title" => "T",
            "statement" => "S",
            "status" => marker,
            "confidence" => 0.5
          }
        ],
        "evidence" => [
          %{
            "id" => "evid_x",
            "claim_id" => "claim_x",
            "summary" => "E",
            "direction" => marker,
            "strength" => 0.5,
            "confidence" => 0.5
          }
        ]
      }

      File.write!(path, Jason.encode!(payload))
      {:ok, _} = Ledger.start_link(path: path)

      {:ok, claim} = Ledger.get_claim("claim_x")
      assert claim.status == :proposed

      [ev] = Ledger.evidence_for_claim("claim_x")
      assert ev.direction == :inconclusive

      # The marker strings must not have been turned into atoms.
      assert_raise ArgumentError, fn -> String.to_existing_atom(marker) end

      stop_if_running(Ledger)
      File.rm(path)
    end
  end

  describe "items 6/7: corrupt or foreign files are a hard error, never a silent empty start" do
    test "undecodable file: start fails, file is quarantined" do
      path = tmp_path("corrupt")
      File.write!(path, "this is not json {{{")

      assert {:error, reason} = start_corrupt(path, LedgerCorruptA)
      assert inspect(reason) =~ "corrupt"

      quarantined = Path.wildcard(path <> ".corrupt.*")
      assert quarantined != []
      Enum.each(quarantined, &File.rm/1)
      File.rm(path)
    end

    test "unsupported schema_version: start fails" do
      path = tmp_path("schema")
      File.write!(path, Jason.encode!(%{"schema_version" => 999, "claims" => []}))

      assert {:error, reason} = start_corrupt(path, LedgerCorruptB)
      assert inspect(reason) =~ "schema_version"

      Enum.each(Path.wildcard(path <> ".corrupt.*"), &File.rm/1)
      File.rm(path)
    end

    test "structurally invalid payload (claims not a list): start fails" do
      path = tmp_path("shape")
      File.write!(path, Jason.encode!(%{"schema_version" => 7, "claims" => %{"oops" => true}}))

      assert {:error, _reason} = start_corrupt(path, LedgerCorruptC)

      Enum.each(Path.wildcard(path <> ".corrupt.*"), &File.rm/1)
      File.rm(path)
    end
  end
end
