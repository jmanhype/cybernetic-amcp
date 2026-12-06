defmodule Cybernetic.VSM.Node.Mandate do
  @moduledoc """
  The per-task mandate: the DSH-shaped spec one unit of
  worker-kind work runs under (producing-S1 build, step 1;
  design: `RESEARCH-PRODUCING-S1.md` §2.2b).

  The ChildS5 grant governs the *node* — its purpose and
  envelope for its whole life. The mandate governs one
  *task*: which node, which queue item, which worker kind,
  which repo and base ref, the scope the task may touch,
  the acceptance checks its output must pass, its strength
  (`:explicit` — a human created or assigned the task;
  `:inferred` — the node noticed the work itself, the
  observe-rung default), its budget, and — for `:coder`
  tasks — which executor's hands do the work (`:executor`;
  `:glm` by default, `:opencode` for the oh-my-opencode
  harness, track C). The executor is a per-task choice,
  not a node property: the same node may run one task
  through each.

  Budgets are capped by the program ceilings settled in
  RESEARCH-SIX-QUESTIONS.md (Q5): 40 turns, 2M tokens,
  30 minutes wall-clock, $1.00 metered-equivalent per task.
  The caps are the defaults *and* the maximums — a mandate
  asking for more is invalid, so no caller can widen a
  task's budget past the program's posture by construction.
  Widening a mandate's scope mid-task is not an edit: it is
  a new mandate (DSH's rule), which is why this struct is
  built once by `new/1` and treated as immutable.

  The mandate is what the workload audit-records at
  admission (`:s1_task_accepted`), so the record of what a
  node was asked to do — and under what limits — survives
  independently of what the worker produced.
  """

  alias Cybernetic.VSM.Node.Worker

  @caps %{
    max_turns: 40,
    max_tokens: 2_000_000,
    max_wall_ms: 1_800_000,
    max_cost_cents: 100
  }

  # The closed executor vocabulary for `:coder` tasks:
  # a mandate names one of these, never a module — queue
  # text and task data cannot mint executors.
  @executors [:glm, :opencode]

  @enforce_keys [:node_id, :item_id, :kind]
  defstruct [
    :node_id,
    :item_id,
    :kind,
    :repo,
    :base_ref,
    :policy_version,
    scope: %{paths: [], max_files: nil},
    acceptance: %{tests: [], commands: []},
    strength: :inferred,
    budget: @caps,
    executor: :glm
  ]

  @type t :: %__MODULE__{
          node_id: String.t(),
          item_id: term(),
          kind: atom(),
          repo: String.t() | nil,
          base_ref: String.t() | nil,
          policy_version: term(),
          scope: %{paths: [String.t()], max_files: non_neg_integer() | nil},
          acceptance: %{
            required(:tests) => [String.t()],
            required(:commands) => [String.t()],
            optional(:db_checks) => [String.t()]
          },
          strength: :explicit | :inferred,
          executor: :glm | :opencode,
          budget: %{
            max_turns: pos_integer(),
            max_tokens: pos_integer(),
            max_wall_ms: pos_integer(),
            max_cost_cents: non_neg_integer()
          }
        }

  @doc "The program's per-task budget ceilings (RESEARCH-SIX-QUESTIONS Q5). A mandate's budget defaults to, and may never exceed, these values."
  @spec caps() :: map()
  def caps, do: @caps

  @doc """
  Build and validate a mandate from attributes. A partial
  `budget` merges over the caps (so naming one field keeps
  the others at their ceilings); any budget field above
  its cap refuses the mandate with
  `{:error, {:invalid_mandate, :budget_exceeds_caps}}`.
  """
  @spec new(map()) :: {:ok, t()} | {:error, {:invalid_mandate, atom()}}
  def new(attrs) when is_map(attrs) do
    budget = Map.merge(@caps, Map.get(attrs, :budget) || %{})

    mandate = struct(__MODULE__, Map.put(attrs, :budget, budget))
    validate(mandate)
  end

  @doc "Validate a mandate, however it was built."
  @spec validate(t()) :: {:ok, t()} | {:error, {:invalid_mandate, atom()}}
  def validate(%__MODULE__{} = mandate) do
    cond do
      not non_empty_string?(mandate.node_id) ->
        {:error, {:invalid_mandate, :node_id_required}}

      is_nil(mandate.item_id) or mandate.item_id == "" ->
        {:error, {:invalid_mandate, :item_id_required}}

      mandate.kind not in Worker.kinds() ->
        {:error, {:invalid_mandate, :invalid_kind}}

      mandate.strength not in [:explicit, :inferred] ->
        {:error, {:invalid_mandate, :invalid_strength}}

      not valid_budget?(mandate.budget) ->
        {:error, {:invalid_mandate, :invalid_budget}}

      budget_exceeds_caps?(mandate.budget) ->
        {:error, {:invalid_mandate, :budget_exceeds_caps}}

      true ->
        validate_executor(mandate)
    end
  end

  # Checked last so the error precedence of every
  # pre-existing refusal is unchanged: a mandate that
  # fails an older check reports that check, exactly as
  # before the executor field existed.
  defp validate_executor(%__MODULE__{executor: executor} = mandate)
       when executor in @executors,
       do: {:ok, mandate}

  defp validate_executor(_mandate), do: {:error, {:invalid_mandate, :invalid_executor}}

  @doc """
  Render the mandate for the audit log: the identity,
  kind, strength, scope, acceptance, and budget fields, in
  a JSON-safe map (the log Jason-encodes its payloads).
  """
  @spec to_audit(t()) :: map()
  def to_audit(%__MODULE__{} = mandate) do
    %{
      node_id: mandate.node_id,
      item_id: json_safe(mandate.item_id),
      kind: mandate.kind,
      repo: mandate.repo,
      base_ref: mandate.base_ref,
      scope: %{
        paths: mandate.scope.paths,
        max_files: mandate.scope.max_files
      },
      acceptance: %{
        tests: mandate.acceptance.tests,
        commands: mandate.acceptance.commands,
        db_checks: Map.get(mandate.acceptance, :db_checks, [])
      },
      strength: mandate.strength,
      executor: mandate.executor,
      policy_version: json_safe(mandate.policy_version),
      budget: mandate.budget
    }
  end

  defp valid_budget?(budget) when is_map(budget) do
    Enum.all?(@caps, fn {field, _cap} ->
      value = Map.get(budget, field)
      is_integer(value) and value >= 0
    end)
  end

  defp valid_budget?(_other), do: false

  defp budget_exceeds_caps?(budget) do
    Enum.any?(@caps, fn {field, cap} -> Map.get(budget, field, 0) > cap end)
  end

  defp non_empty_string?(value), do: is_binary(value) and value != ""

  # Audit payloads must be JSON-safe (the log Jason-encodes
  # them); anything that is not already a JSON scalar is
  # recorded inspected.
  defp json_safe(value) when is_binary(value) or is_atom(value) or is_number(value),
    do: value

  defp json_safe(value), do: inspect(value)
end
