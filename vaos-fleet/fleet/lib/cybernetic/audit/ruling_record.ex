defmodule Cybernetic.Audit.RulingRecord do
  @moduledoc """
  Jay ruling record schema + fail-closed validation
  (UNI-f2i3), shared by the `fleet-control audit-append`
  CLI and the daemon's authenticated control road.

  Two shapes:

    * the operator's record file (built host-side around
      the signed envelope): carries
      `envelope_signature_b64` (the signature itself) and
      `prev_audit_hash` (the chain head when the record
      was drafted). `wire_record/2` cross-checks it
      against the signed envelope and converts it to the
      wire shape — the raw signature never crosses the
      socket and is never written to the audit log; only
      its SHA-256 is recorded. `prev_audit_hash` is
      dropped: the daemon assigns seq/prev_hash from its
      own chain state at append time, so a stale drafted
      head can neither fork nor falsely anchor the entry.

    * the wire record (`validate_wire/1`): exactly the
      fields below, re-validated by the daemon before
      the append. The daemon never loads key material,
      so it cannot verify the envelope signature itself;
      the CLI verifies the real signed envelope locally
      (`Cybernetic.Trust.EnvelopeVerify`) before sending,
      and the audit payload says so
      (`envelope_verification: "fleet_control_cli_local"`).
      Socket-secret possession is the operator authority,
      the same as stop/lift.

  This module creates no ruling and signs nothing.
  """

  @wire_fields ~w(
    id ruling_date ruling_voice ruling_text_sha256
    envelope_id envelope_full_coverage_hash
    envelope_signature_alg envelope_signature_sha256
    envelope_signer envelope_signed_at bounded_phase_ref
    autonomy_epics_blocked_until constitution_clauses
    recorded_by recorded_at
  )

  @file_fields ~w(
    id ruling_date ruling_voice ruling_text_sha256
    envelope_id envelope_signature_alg
    envelope_signature_b64 envelope_signer
    envelope_signed_at bounded_phase_ref
    autonomy_epics_blocked_until constitution_clauses
    recorded_by recorded_at prev_audit_hash
  )

  @required_clauses ~w(
    kill audited_budget audit_evidence sandbox_isolation
    secret_hygiene fail_closed rollback
  )

  @forbidden_recorders ~w(autonomy agent swarm bot)
  @algorithms ~w(hmac-sha256 ed25519)
  @max_text_bytes 256

  @doc "The exact wire-record field set, sorted."
  @spec wire_fields() :: [String.t()]
  def wire_fields, do: Enum.sort(@wire_fields)

  @doc """
  Convert an operator record file + its signed envelope
  into the wire record. Cross-checks signer, signed_at,
  algorithm, constitution clauses, and the signature
  itself against the envelope, so a record naming a
  different envelope than the one verified refuses.
  Returns `{:ok, wire}` or `{:error, reason_atom}`; no
  field value (least of all the signature) is carried in
  an error.
  """
  @spec wire_record(term(), term()) :: {:ok, map()} | {:error, atom()}
  def wire_record(record, envelope)
      when is_map(record) and is_map(envelope) do
    cond do
      Enum.sort(Map.keys(record)) != Enum.sort(@file_fields) ->
        {:error, :ruling_record_fields}

      not text?(record["envelope_signature_b64"], 4_096) ->
        {:error, :ruling_record_signature}

      record["envelope_signature_b64"] != envelope["signature"] ->
        {:error, :ruling_record_envelope_mismatch}

      record["envelope_signature_alg"] != envelope["signature_alg"] ->
        {:error, :ruling_record_envelope_mismatch}

      record["envelope_signer"] != envelope["signer"] ->
        {:error, :ruling_record_envelope_mismatch}

      record["envelope_signed_at"] != envelope["signed_at"] ->
        {:error, :ruling_record_envelope_mismatch}

      record["constitution_clauses"] != envelope["constitution_clauses"] ->
        {:error, :ruling_record_envelope_mismatch}

      true ->
        wire = %{
          "id" => record["id"],
          "ruling_date" => record["ruling_date"],
          "ruling_voice" => record["ruling_voice"],
          "ruling_text_sha256" => record["ruling_text_sha256"],
          "envelope_id" => record["envelope_id"],
          "envelope_full_coverage_hash" => envelope["full_coverage_hash"],
          "envelope_signature_alg" => record["envelope_signature_alg"],
          "envelope_signature_sha256" =>
            :crypto.hash(:sha256, record["envelope_signature_b64"])
            |> Base.encode16(case: :lower),
          "envelope_signer" => record["envelope_signer"],
          "envelope_signed_at" => record["envelope_signed_at"],
          "bounded_phase_ref" => record["bounded_phase_ref"],
          "autonomy_epics_blocked_until" => record["autonomy_epics_blocked_until"],
          "constitution_clauses" => record["constitution_clauses"],
          "recorded_by" => record["recorded_by"],
          "recorded_at" => record["recorded_at"]
        }

        case validate_wire(wire) do
          :ok -> {:ok, wire}
          {:error, _reason} = error -> error
        end
    end
  end

  def wire_record(_record, _envelope),
    do: {:error, :ruling_record_fields}

  @doc """
  Fail-closed validation of a wire record, run by the
  CLI before sending and again by the daemon before the
  audit append. Exact field set, bounded printable text,
  Jay's voice only, constitution clauses complete, no
  agent self-recording, autonomy stays blocked until
  the Transition Gate passes.
  """
  @spec validate_wire(term()) :: :ok | {:error, atom()}
  def validate_wire(record) when is_map(record) do
    cond do
      Enum.sort(Map.keys(record)) != wire_fields() ->
        {:error, :ruling_record_fields}

      not text?(record["id"], 128) ->
        {:error, :ruling_record_id}

      not iso_date?(record["ruling_date"]) ->
        {:error, :ruling_record_date}

      record["ruling_voice"] != "jay" ->
        {:error, :ruling_record_voice}

      not hex64?(record["ruling_text_sha256"]) ->
        {:error, :ruling_record_text_hash}

      not text?(record["envelope_id"], 128) ->
        {:error, :ruling_record_envelope_id}

      not coverage_hash?(record["envelope_full_coverage_hash"]) ->
        {:error, :ruling_record_coverage_hash}

      record["envelope_signature_alg"] not in @algorithms ->
        {:error, :ruling_record_algorithm}

      not hex64?(record["envelope_signature_sha256"]) ->
        {:error, :ruling_record_signature_hash}

      not text?(record["envelope_signer"], @max_text_bytes) ->
        {:error, :ruling_record_signer}

      not iso_timestamp?(record["envelope_signed_at"]) ->
        {:error, :ruling_record_signed_at}

      not text?(record["bounded_phase_ref"], 128) ->
        {:error, :ruling_record_phase_ref}

      record["autonomy_epics_blocked_until"] != "transition_gate_passed" ->
        {:error, :ruling_record_autonomy_block}

      not clauses_ok?(record["constitution_clauses"]) ->
        {:error, :ruling_record_clauses}

      not recorder_ok?(record["recorded_by"]) ->
        {:error, :ruling_record_recorded_by}

      not iso_timestamp?(record["recorded_at"]) ->
        {:error, :ruling_record_recorded_at}

      true ->
        :ok
    end
  end

  def validate_wire(_record), do: {:error, :ruling_record_fields}

  defp clauses_ok?(clauses) when is_list(clauses) do
    Enum.all?(clauses, &text?(&1, 64)) and
      length(clauses) == length(Enum.uniq(clauses)) and
      Enum.all?(@required_clauses, &(&1 in clauses))
  end

  defp clauses_ok?(_other), do: false

  defp recorder_ok?(recorded_by) do
    text?(recorded_by, @max_text_bytes) and
      String.downcase(String.trim(recorded_by)) not in @forbidden_recorders
  end

  defp text?(value, max_bytes) do
    is_binary(value) and value != "" and byte_size(value) <= max_bytes and
      String.valid?(value) and
      not String.contains?(value, ["\n", "\r", "\0"]) and
      not String.starts_with?(value, "JAY_FILL")
  end

  defp hex64?(value),
    do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp coverage_hash?("sha256:" <> hex), do: hex64?(hex)
  defp coverage_hash?(_other), do: false

  defp iso_date?(value) do
    is_binary(value) and match?({:ok, _date}, Date.from_iso8601(value))
  end

  defp iso_timestamp?(value) do
    is_binary(value) and
      match?({:ok, _dt, _offset}, DateTime.from_iso8601(value))
  end
end
