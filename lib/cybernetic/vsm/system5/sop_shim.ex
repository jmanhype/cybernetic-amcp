defmodule Cybernetic.VSM.System5.SOPShim do
  @moduledoc """
  The drafting arm of the §3.8 review loop (Phase 3 §2/§4, IP-38).

  Converts S4 intelligence analysis (and, via the review loop,
  audit-derived findings) into structured SOPs and stores them via
  SOPEngine. Every SOP this module produces lands as a **draft with
  provenance** — episode, provider, model, trace id — and stays inert
  until an operator promotes it through `SOPEngine.promote/2`. Since
  the Phase 3 §4 reroute, this is the *only* path by which
  S4-originated SOPs reach the engine: LLMBridge calls `from_s4/2`
  here instead of sending raw suggestions to SOPEngine.
  """

  require Logger
  alias Cybernetic.VSM.System5.SOPEngine

  @doc """
  Convert S4 analysis result into SOPs and store them.

  ## Parameters

  - episode: The analyzed episode
  - s4_result: Result from S4 provider analysis

  ## Returns

  {:ok, sop_ids} | {:error, reason}
  """
  def from_s4(episode, s4_result) do
    case extract_sop_suggestions(s4_result) do
      [] ->
        {:ok, []}

      sop_suggestions ->
        sops =
          Enum.map(sop_suggestions, fn suggestion ->
            convert_suggestion_to_sop(episode, s4_result, suggestion)
          end)

        {:ok, sop_ids} = store_sops(sops)
        Logger.info("Created #{length(sop_ids)} SOPs from S4 analysis of episode #{episode.id}")
        {:ok, sop_ids}
    end
  end

  @doc """
  Extract SOP suggestions from S4 analysis result.
  """
  def extract_sop_suggestions(s4_result) do
    case s4_result do
      %{sop_suggestions: suggestions} when is_list(suggestions) ->
        suggestions

      %{"sop_suggestions" => suggestions} when is_list(suggestions) ->
        suggestions

      _ ->
        # Fallback: create generic SOP from summary if no specific suggestions
        case s4_result do
          %{summary: summary} when is_binary(summary) ->
            [create_generic_sop_suggestion(summary)]

          %{"summary" => summary} when is_binary(summary) ->
            [create_generic_sop_suggestion(summary)]

          _ ->
            []
        end
    end
  end

  @doc """
  Convert S4 suggestion to SOP format.
  """
  def convert_suggestion_to_sop(episode, s4_result, suggestion) do
    trace_id = get_trace_id()
    provider_info = extract_provider_info(s4_result)
    steps = extract_steps(suggestion)

    %{
      "id" => generate_sop_id(),
      "title" => Map.get(suggestion, "title", "SOP from S4 Analysis"),
      "category" => Map.get(suggestion, "category", "operational"),
      "priority" => Map.get(suggestion, "priority", "medium"),
      "description" =>
        Map.get(suggestion, "description", "Generated from S4 intelligence analysis"),
      "triggers" => Map.get(suggestion, "triggers", ["episode analysis"]),
      "actions" => Map.get(suggestion, "actions", ["follow SOP guidelines"]),
      # The canonical key execute/2 reads (§4, WC A1): the suggestion's
      # own "steps" if present, else its map-shaped "actions" entries.
      # Free-text actions stay as description only — a suggestion with
      # no machine-readable steps drafts visibly unrunnable
      # (executable_steps: 0) instead of silently inert.
      "steps" => steps,
      "status" => "draft",
      "version" => "1.0",
      "created_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "metadata" => %{
        "source" => "s4_intelligence",
        "episode_id" => episode.id,
        "episode_kind" => episode.kind,
        "source_system" => episode.source_system,
        "analysis_provider" => provider_info.provider,
        "analysis_model" => provider_info.model,
        "trace_id" => trace_id,
        "confidence" => Map.get(s4_result, :confidence, 0.7),
        "risk_level" => Map.get(s4_result, :risk_level, "medium"),
        "automation_potential" => Map.get(suggestion, "automation_potential", "medium"),
        "local_processing" => Map.get(suggestion, "local_processing", false),
        "privacy_level" => Map.get(suggestion, "privacy_level", "medium"),
        "executable_steps" => length(steps)
      },
      "provenance" => %{
        "created_by" => "s4_intelligence",
        "created_from" => "episode_analysis",
        "provider" => provider_info.provider,
        "model" => provider_info.model,
        "trace_id" => trace_id,
        "analysis_timestamp" => DateTime.utc_now() |> DateTime.to_iso8601()
      }
    }
  end

  @doc """
  Store SOPs via the SOP Engine.
  """
  def store_sops(sops) do
    results =
      Enum.map(sops, fn sop ->
        case SOPEngine.create(sop) do
          {:ok, %{id: id}} -> {:ok, id}
          {:error, reason} -> {:error, reason}
        end
      end)

    case Enum.split_with(results, &match?({:ok, _}, &1)) do
      {successes, []} ->
        sop_ids = Enum.map(successes, fn {:ok, id} -> id end)
        {:ok, sop_ids}

      {successes, failures} ->
        sop_ids = Enum.map(successes, fn {:ok, id} -> id end)

        Logger.warning(
          "Partial SOP storage success: #{length(sop_ids)} succeeded, #{length(failures)} failed"
        )

        {:ok, sop_ids}
    end
  end

  @doc """
  Get current OpenTelemetry trace ID if available.
  """
  def get_trace_id do
    try do
      case OpenTelemetry.Tracer.current_span_ctx() do
        span_ctx when span_ctx != :undefined ->
          # Extract trace ID from span context
          case :otel_span.trace_id(span_ctx) do
            trace_id when trace_id != 0 ->
              trace_id |> Integer.to_string(16) |> String.pad_leading(32, "0")

            _ ->
              nil
          end

        _ ->
          nil
      end
    rescue
      _ -> nil
    end
  end

  @doc """
  Extract provider information from S4 result.
  """
  def extract_provider_info(s4_result) do
    # Try to extract from metadata or fallback to defaults
    provider =
      case s4_result do
        %{provider: provider} -> provider
        %{"provider" => provider} -> provider
        _ -> "unknown"
      end

    model =
      case s4_result do
        %{model: model} -> model
        %{"model" => model} -> model
        _ -> "unknown"
      end

    %{provider: provider, model: model}
  end

  @doc """
  Generate a unique SOP ID.
  """
  def generate_sop_id do
    timestamp = System.system_time(:millisecond)
    random = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
    "sop_s4_#{timestamp}_#{random}"
  end

  @doc """
  Create a generic SOP suggestion from summary text.
  """
  def create_generic_sop_suggestion(summary) do
    %{
      "title" => "Review and Action from Analysis",
      "category" => "operational",
      "priority" => "medium",
      "description" => "Review the following analysis and take appropriate action: #{summary}",
      "triggers" => ["analysis complete"],
      "actions" => [
        "Review analysis results",
        "Identify actionable items",
        "Implement recommended changes",
        "Monitor outcomes"
      ]
    }
  end

  @doc """
  Enrich episode with SOP context for future analysis.
  """
  def enrich_episode_with_sops(episode, sop_ids) do
    sop_metadata = %{
      "related_sops" => sop_ids,
      "sop_creation_timestamp" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "sop_count" => length(sop_ids)
    }

    updated_metadata = Map.merge(episode.metadata, sop_metadata)
    %{episode | metadata: updated_metadata}
  end

  @doc """
  Convert a review-loop finding into a draft SOP and store it
  (Phase 3 §2.1 step 5 — the loop's drafting arm, second intake).

  The finding implies a procedure; the draft carries the finding's
  summary as its description and the finding's audit seq in its
  provenance. Steps are empty: the loop does not invent
  machine-readable steps for a procedure it inferred, and
  `executable_steps: 0` keeps the draft visibly unrunnable until an
  operator writes real steps, dry-runs them, and promotes. The loop
  never promotes; this function only ever creates drafts.
  """
  def from_finding(finding) do
    sop = %{
      "id" => generate_sop_id(),
      "title" => "Draft from #{finding.category} finding",
      "category" => "operational",
      "priority" => "medium",
      "description" => finding.summary,
      "triggers" => [],
      "actions" => [],
      "steps" => [],
      "status" => "draft",
      "provenance" => %{
        "created_by" => "review_loop",
        "finding_seq" => finding.seq,
        "finding_id" => finding.finding_id,
        "finding_category" => finding.category,
        "evidence_seq_from" => finding.evidence.seq_from,
        "evidence_seq_to" => finding.evidence.seq_to
      },
      "metadata" => %{
        "executable_steps" => 0,
        "finding_seq" => finding.seq
      }
    }

    case SOPEngine.create(sop) do
      {:ok, %{id: id}} -> {:ok, id}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Extract the machine-readable steps from a suggestion: its `"steps"`
  list if present, else the map-shaped entries of its `"actions"`
  list. Free-text action strings are description, not steps.
  """
  def extract_steps(suggestion) do
    cond do
      is_list(suggestion["steps"]) ->
        Enum.filter(suggestion["steps"], &is_map/1)

      is_list(suggestion["actions"]) ->
        Enum.filter(suggestion["actions"], &is_map/1)

      true ->
        []
    end
  end

  @doc """
  Get SOPs created from a specific episode (via `SOPEngine.list/0`,
  added in Phase 3 §4 — the TODO this function waited on).
  """
  def get_sops_for_episode(episode_id) do
    case SOPEngine.list() do
      {:ok, sops} ->
        {:ok,
         Enum.filter(sops, fn sop ->
           get_in(sop, ["metadata", "episode_id"]) == episode_id
         end)}
    end
  end

  @doc """
  Validate SOP suggestion structure.
  """
  def validate_sop_suggestion(suggestion) do
    required_fields = ["title", "description", "actions"]

    missing_fields =
      Enum.filter(required_fields, fn field ->
        not Map.has_key?(suggestion, field) or is_nil(Map.get(suggestion, field))
      end)

    case missing_fields do
      [] -> :ok
      fields -> {:error, {:missing_fields, fields}}
    end
  end
end
