defmodule Cybernetic.VSM.System5.PolicyDraft do
  @moduledoc """
  The policy drafting arm of the §3.8 review loop (Q-09, Phase 3
  deviation #7): converts a Policy Gap finding into a draft policy
  artifact — the hop `PHASE-3-DESIGN-V2.md` §2.1 step 5 specified
  for both drafting arms but only the SOP arm ever got.

  The draft is registered under a dedicated kind, `:proposal`. Its
  compiled slot carries the finding's proposal sketch verbatim, and
  the kind is refused by construction:

  - the Pipeline's store inserts into its evaluation table only
    for kind `:access`, so a sketch is never evaluated;
  - `Pipeline.evaluate_version/4` answers `{:error, :not_evaluable}`
    for it — a designed refusal, not an evaluation failure;
  - shadow evaluation enumerates `:access` artifacts only, so no
    `:policy_shadow_verdict` can ever be recorded for a sketch;
  - §6.3 floor 1 requires such a verdict before `:shadow → :active`,
    so activation is permanently unreachable.

  The operator's road is unchanged: the authored policy is a later
  version of the same artifact id, registered as `:access` through
  `Pipeline.register/3` and promoted through §6.3 like any other.

  The converter never promotes and never invents content — the
  sketch's rules stay `"uncovered"`; no limit value, DSL text, or
  step is fabricated on the finding's behalf. It also drafts
  regardless of the judge's verdict (Q09-DESIGN-V2 §6): the judge
  output rides in the draft's provenance verbatim, as evidence for
  the operator, never as a veto — a conflicted, unavailable, or
  errored judge still drafts, and says so on the draft's face.

  Fail-closed (VG2): when the Pipeline is down — or dies between
  the availability check and the registration call —
  `from_finding/1` returns `{:error, :pipeline_unavailable}`
  instead of exiting its caller, so the review cycle degrades the
  drafting arm to a reported skip rather than dying mid-cycle.
  """

  require Logger

  alias Cybernetic.Intelligence.Policy.Pipeline

  @author "review_loop"

  @doc """
  Derive the artifact id a Policy Gap finding drafts under
  (Q09-DESIGN-V2 §7, D4): `review-loop/<resource_type>-<budget_key>`
  with each segment downcased and every character outside
  `[a-z0-9._-]` replaced with `-`. An empty segment after
  sanitisation is `{:error, :unsanitisable_id}` — the finding
  skips drafting rather than registering under a mangled id.
  """
  @spec artifact_id(map()) ::
          {:ok, String.t()} | {:error, :unsanitisable_id} | {:error, :not_a_policy_gap}
  def artifact_id(%{category: "Policy Gap", evidence: evidence}) when is_map(evidence) do
    resource = evidence |> Map.get(:resource_type) |> resource_key() |> sanitize()
    budget = evidence |> Map.get(:budget_key) |> sanitize()

    if resource == "" or budget == "" do
      {:error, :unsanitisable_id}
    else
      {:ok, "review-loop/#{resource}-#{budget}"}
    end
  end

  def artifact_id(_finding), do: {:error, :not_a_policy_gap}

  @doc """
  Convert a recorded Policy Gap finding into a `:proposal` draft
  artifact in the Pipeline, born `:draft`, author `"review_loop"`,
  provenance naming the source finding (seq, id, evidence range)
  and carrying the judge output verbatim.

  Returns `{:ok, %{artifact_id: id, version: version}}`. Errors:
  `:not_a_policy_gap` (wrong category or no proposal),
  `:unrecorded_finding` (no audit seq or finding id to cite — a
  draft that cannot name its finding is never registered),
  `:unsanitisable_id`, `:pipeline_unavailable`, or the Pipeline's
  own registration rejection.
  """
  @spec from_finding(map()) ::
          {:ok, %{artifact_id: String.t(), version: pos_integer()}} | {:error, term()}
  def from_finding(%{category: "Policy Gap", proposal: proposal} = finding)
      when is_map(proposal) do
    if is_integer(Map.get(finding, :seq)) and is_binary(Map.get(finding, :finding_id)) do
      with {:ok, artifact_id} <- artifact_id(finding),
           :ok <- pipeline_available() do
        register(finding, artifact_id, proposal)
      end
    else
      {:error, :unrecorded_finding}
    end
  end

  def from_finding(_finding), do: {:error, :not_a_policy_gap}

  # The registration call itself is bare (Pipeline.register_artifact/2
  # is a GenServer.call); the whereis check covers the down case and
  # the catch covers a Pipeline that dies between check and call.
  defp register(finding, artifact_id, proposal) do
    attrs = %{
      kind: :proposal,
      compiled: proposal,
      author: @author,
      provenance: provenance(finding)
    }

    case Pipeline.register_artifact(artifact_id, attrs) do
      {:ok, version} -> {:ok, %{artifact_id: artifact_id, version: version}}
      {:error, _reason} = error -> error
    end
  catch
    :exit, _reason -> {:error, :pipeline_unavailable}
  end

  defp pipeline_available do
    if Process.whereis(Pipeline) == nil do
      {:error, :pipeline_unavailable}
    else
      :ok
    end
  end

  defp provenance(finding) do
    %{
      "form" => "proposal_sketch",
      "created_by" => @author,
      "finding_seq" => finding.seq,
      "finding_id" => finding.finding_id,
      "finding_category" => finding.category,
      "evidence_seq_from" => finding.evidence.seq_from,
      "evidence_seq_to" => finding.evidence.seq_to,
      "judge" => Map.get(finding.evidence, :judge)
    }
  end

  # Mirrors ReviewCycle.resource_key/1: RateLimiter records
  # resource_type as inspect/1 of an atom (":llm"); the bare name
  # is the segment's raw material.
  defp resource_key(resource_type) when is_binary(resource_type) do
    String.trim_leading(resource_type, ":")
  end

  defp resource_key(other), do: inspect(other)

  defp sanitize(value) when is_binary(value) do
    value
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9._-]/, "-")
  end

  defp sanitize(value) when is_atom(value) and not is_nil(value) do
    value |> Atom.to_string() |> sanitize()
  end

  defp sanitize(_other), do: ""
end
