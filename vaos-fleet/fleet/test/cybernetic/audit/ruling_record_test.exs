defmodule Cybernetic.Audit.RulingRecordTest do
  @moduledoc """
  UNI-f2i3 ruling record: wire validation + record-file
  to wire conversion. Fixture signature only; the raw
  signature must never appear in the wire record.
  """
  use ExUnit.Case, async: true

  alias Cybernetic.Audit.RulingRecord

  @clauses ~w(kill audited_budget audit_evidence sandbox_isolation
              secret_hygiene fail_closed rollback)
  @signature String.duplicate("ab", 32)

  defp envelope(overrides \\ %{}) do
    Map.merge(
      %{
        "full_coverage_hash" => "sha256:" <> String.duplicate("1", 64),
        "signature" => @signature,
        "signature_alg" => "hmac-sha256",
        "signer" => "Jay Guthrie",
        "signed_at" => "2026-12-15T20:10:50Z",
        "constitution_clauses" => @clauses
      },
      overrides
    )
  end

  defp record_file(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "ruling-fixture-1",
        "ruling_date" => "2026-12-15",
        "ruling_voice" => "jay",
        "ruling_text_sha256" => String.duplicate("2", 64),
        "envelope_id" => "UNI-s6uv",
        "envelope_signature_alg" => "hmac-sha256",
        "envelope_signature_b64" => @signature,
        "envelope_signer" => "Jay Guthrie",
        "envelope_signed_at" => "2026-12-15T20:10:50Z",
        "bounded_phase_ref" => "UNI-s6uv/bounded-28",
        "autonomy_epics_blocked_until" => "transition_gate_passed",
        "constitution_clauses" => @clauses,
        "recorded_by" => "host under Jay authorization",
        "recorded_at" => "2026-12-15T20:10:50Z",
        "prev_audit_hash" => String.duplicate("3", 64)
      },
      overrides
    )
  end

  test "wire_record drops raw signature and stale prev hash, keeps hash" do
    assert {:ok, wire} = RulingRecord.wire_record(record_file(), envelope())
    assert Enum.sort(Map.keys(wire)) == RulingRecord.wire_fields()
    refute Map.has_key?(wire, "envelope_signature_b64")
    refute Map.has_key?(wire, "prev_audit_hash")
    refute inspect(wire) =~ @signature

    assert wire["envelope_signature_sha256"] ==
             :crypto.hash(:sha256, @signature) |> Base.encode16(case: :lower)

    assert wire["envelope_full_coverage_hash"] ==
             "sha256:" <> String.duplicate("1", 64)

    assert :ok = RulingRecord.validate_wire(wire)
  end

  test "record/envelope mismatch refuses" do
    assert {:error, :ruling_record_envelope_mismatch} =
             RulingRecord.wire_record(
               record_file(%{"envelope_signer" => "someone else"}),
               envelope()
             )

    assert {:error, :ruling_record_envelope_mismatch} =
             RulingRecord.wire_record(
               record_file(),
               envelope(%{"signature" => String.duplicate("cd", 32)})
             )

    assert {:error, :ruling_record_fields} =
             RulingRecord.wire_record(Map.delete(record_file(), "id"), envelope())

    assert {:error, :ruling_record_fields} =
             RulingRecord.wire_record(
               Map.put(record_file(), "extra", "x"),
               envelope()
             )
  end

  test "validate_wire fails closed on voice, clauses, recorder, hashes" do
    {:ok, wire} = RulingRecord.wire_record(record_file(), envelope())

    for {field, value} <- [
          {"ruling_voice", "agent"},
          {"constitution_clauses", ["kill"]},
          {"recorded_by", "agent"},
          {"recorded_by", "swarm"},
          {"ruling_text_sha256", "not-hex"},
          {"envelope_full_coverage_hash", String.duplicate("1", 64)},
          {"autonomy_epics_blocked_until", "now"},
          {"envelope_signature_alg", "none"},
          {"ruling_date", "15/12/2026"},
          {"recorded_at", "yesterday"}
        ] do
      assert {:error, _reason} =
               RulingRecord.validate_wire(Map.put(wire, field, value)),
             "expected refusal for #{field}=#{inspect(value)}"
    end

    assert {:error, :ruling_record_fields} =
             RulingRecord.validate_wire(Map.put(wire, "signature", @signature))
  end
end
