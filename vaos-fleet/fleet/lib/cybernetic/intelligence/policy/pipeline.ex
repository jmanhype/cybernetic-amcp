defmodule Cybernetic.Intelligence.Policy.Pipeline do
  @moduledoc """
  The canonical policy artifact store (Phase 3 §6, IP-13).

  A policy is an **artifact**: a versioned envelope

      %{
        id, version, kind (:access | :operational | :corpus | :proposal),
        source (canonical text), compiled, author, provenance,
        content_hash (sha256 over the canonical source),
        prev_version, status (:draft | :shadow | :active | :retired),
        created_at, signature (reserved, empty — §6.5)
      }

  stored in ETS beside the evaluation core. Registration is born
  `:draft` — a draft is evaluated by nothing, enforced by nothing,
  executed by nothing. Promotion runs through `set_status/3`, whose
  `:shadow → :active` transition enforces the §6.3 refusal floors
  (recorded shadow verdicts, a 24-hour shadow period, and a
  PolicyIntelligence detector pass recorded as
  `:policy_detector_findings`); a refusal returns `{:error, reasons}`,
  changes nothing, and — apart from a detector run that was reached
  and recorded — records nothing. Rollback is `set_active_version/2`
  to a version that has been active before.

  Every mutation is written to the audit log: `:policy_artifact`
  (the full artifact, on registration), `:policy_mode_changed`
  (status transitions, with the evidence snapshot for promotions),
  `:policy_artifact_rejected` (whole-map registration rejections).
  The corpus, with lineage, is reconstructible from the log: an
  artifact's source is its canonical text, its hash verifies it,
  and its compiled form is re-derivable from the source.

  `:operational` artifacts are normalized once, at registration,
  through the §6.4.1 ¶1 allowlist (`normalize_operational/1`): only
  the S3 map shape `%{type: :resource_limit, rules: %{...}}` with
  checker-read keys survives; anything else is rejected whole. When
  an operational artifact becomes active, the transition casts to
  `Cybernetic.VSM.System5.PolicyFeed`, which feeds S3 (§6.4.1 ¶2/¶3).

  `:corpus` artifacts are data for corpus readers (the governance
  rules seed, System5.Policy's delegated store): never fed to S3,
  never evaluated by the Runtime.

  Evaluations read directly from ETS without GenServer involvement.
  `evaluate/3` evaluates the active version and keeps the stats;
  `evaluate_version/4` (§6.4.1 ¶5) reads one named version, never
  touches the active/latest pointers, and does not increment the
  active evaluation stats — it is what shadow evaluation calls.

  (The A/B / traffic-split variant claim an earlier version of this
  moduledoc made is deleted, not built: shadow is the canary
  mechanism, §6.3; split-traffic experiments are a named non-goal.)
  """

  use GenServer
  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.Intelligence.Policy.{DSL, Runtime}
  alias Cybernetic.VSM.System3.ControlSupervisor
  alias Cybernetic.VSM.System5.PolicyFeed
  alias Cybernetic.VSM.System5.PolicyIntelligence

  @type policy_id :: String.t()
  @type version :: pos_integer()
  @type artifact :: map()

  # ETS table names
  @policies_table :policy_pipeline_policies
  @active_table :policy_pipeline_active
  @latest_table :policy_pipeline_latest
  @stats_table :policy_pipeline_stats
  @artifacts_table :policy_pipeline_artifacts

  @governance_id "governance_rules"

  # Public API

  @doc """
  Start the policy pipeline GenServer.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :permanent,
      type: :worker
    }
  end

  @doc """
  Register a policy artifact, born `:draft`.

  Kinds (opts `:kind`, default `:access`):

  - `:access` — `source` is DSL text; it is parsed and validated,
    and the full DSL policy map becomes `compiled` (§6.4.1 ¶5).
  - `:operational` — `source` is canonical JSON rules; it is
    decoded and passed through the ¶1 normalizer, and only the
    normalized S3 map is stored as `compiled`. Rejection is
    whole-map, fail-closed, and audit-recorded.
  - `:corpus` — data for corpus readers; requires opts `:compiled`.

  A fourth kind, `:proposal`, exists but is **not** registerable
  through this function: it is the review loop's policy sketch
  (Q-09), registered only via `register_artifact/2` by
  `Cybernetic.VSM.System5.PolicyDraft`. Its compiled slot carries
  the sketch verbatim and the kind is refused by construction —
  never inserted into the evaluation table, `evaluate_version/4`
  answers `{:error, :not_evaluable}` for it, shadow evaluation
  enumerates `:access` only, and the §6.3 floors can never be
  satisfied for it, so it can never become active. The authored
  policy is a later version of the same id, registered through
  this function as `:access`.

  Also accepts opts `:author` and `:provenance`.
  """
  @spec register(String.t(), String.t(), keyword()) :: {:ok, version()} | {:error, term()}
  def register(policy_id, source, opts \\ []) when is_binary(policy_id) and is_binary(source) do
    GenServer.call(__MODULE__, {:register, policy_id, source, opts})
  end

  @doc """
  Register a policy from a rules list (an `:access` artifact whose
  canonical source is the rules' canonical JSON).
  """
  @spec register_rules(String.t(), [tuple()], keyword()) :: {:ok, version()} | {:error, term()}
  def register_rules(policy_id, rules, opts \\ []) when is_binary(policy_id) and is_list(rules) do
    GenServer.call(__MODULE__, {:register_rules, policy_id, rules, opts})
  end

  @doc """
  Register an artifact from a pre-built envelope body (internal
  callers: the governance seed, System5.Policy's delegation).
  `attrs` carries `:kind`, `:source`, `:compiled`, `:author`,
  `:provenance`. `:operational` compiled maps pass through the ¶1
  normalizer here too — there is no registration path around it.
  """
  @spec register_artifact(String.t(), map()) :: {:ok, version()} | {:error, term()}
  def register_artifact(policy_id, attrs) when is_binary(policy_id) and is_map(attrs) do
    GenServer.call(__MODULE__, {:register_artifact, policy_id, attrs})
  end

  @doc """
  Fetch one artifact envelope (`{:ok, artifact} | {:error, :not_found}`).
  With no version, returns the latest.
  """
  @spec get_artifact(String.t(), version() | nil) :: {:ok, artifact()} | {:error, :not_found}
  def get_artifact(policy_id, version \\ nil) do
    version = version || latest_version(policy_id)

    case version && :ets.lookup(@artifacts_table, {policy_id, version}) do
      [{_key, artifact}] -> {:ok, artifact}
      _ -> {:error, :not_found}
    end
  rescue
    ArgumentError -> {:error, :not_found}
  end

  @doc """
  List artifact envelopes, optionally filtered by `:kind` and/or
  `:status`. Direct ETS read; `[]` when the store is not running.
  """
  @spec artifacts(keyword()) :: [artifact()]
  def artifacts(filters \\ []) do
    kind = Keyword.get(filters, :kind)
    status = Keyword.get(filters, :status)

    @artifacts_table
    |> :ets.tab2list()
    |> Enum.map(fn {_key, artifact} -> artifact end)
    |> Enum.filter(fn artifact ->
      (is_nil(kind) or artifact.kind == kind) and (is_nil(status) or artifact.status == status)
    end)
    |> Enum.sort_by(fn artifact -> {artifact.id, artifact.version} end)
  rescue
    ArgumentError -> []
  end

  @doc """
  The active corpus: `{:ok, [artifact]}` with status `:active`.
  This is the read §6.4.3's corpus readers (the review loop,
  PolicyIntelligence's detectors) consume.
  """
  @spec active_corpus() :: {:ok, [artifact()]} | {:error, :unavailable}
  def active_corpus do
    {:ok, artifacts(status: :active)}
  rescue
    ArgumentError -> {:error, :unavailable}
  end

  @doc """
  Move an artifact's status (`:draft | :shadow | :active | :retired`).

  Operates on the latest version unless opts carry `:version`. The
  `:shadow → :active` transition enforces the §6.3 floors inside
  this function — the status transition itself refuses, so a mix
  task and a direct API caller face the same gate:

  1. at least one `:policy_shadow_verdict` recorded for this
     artifact version;
  2. at least 24 hours between the `:draft → :shadow` audit entry
     and the promotion attempt, by audit timestamps against the
     real clock. There is deliberately no clock injection in this
     gate (Q-07): a caller-supplied attempt instant would let any
     caller backdate the floor;
  3. `recommend_governance/2` runs against the artifact and its
     output is recorded first as `:policy_detector_findings`; a
     conflict refuses promotion unless opts carry
     `:override_reason`, recorded verbatim in the
     `:policy_mode_changed` entry.

  On any refusal: `{:error, reasons}` with each failed floor named,
  nothing changes, and nothing is recorded (a detector run that was
  reached is recorded, per floor 3's own text). On success the
  `:policy_mode_changed` entry chains the evidence snapshot.
  Other opts: `:operator` (recorded; default `"operator"`).
  """
  @spec set_status(String.t(), atom(), keyword()) :: :ok | {:error, term()}
  def set_status(policy_id, status, opts \\ [])
      when is_binary(policy_id) and is_atom(status) do
    GenServer.call(__MODULE__, {:set_status, policy_id, status, opts}, 30_000)
  end

  @doc """
  Evaluate a policy's active version.

  Reads directly from ETS - no GenServer call, fully concurrent.
  A policy with no active version (e.g. still a draft) evaluates to
  `{:error, :policy_not_found}`: drafts are evaluated by nothing.
  """
  @spec evaluate(String.t(), Runtime.eval_context(), keyword()) :: Runtime.result()
  def evaluate(policy_id, eval_context, opts \\ []) when is_binary(policy_id) do
    start_time = System.monotonic_time(:microsecond)

    result =
      case get_policy_from_ets(policy_id) do
        {:ok, policy} ->
          Runtime.evaluate(policy, eval_context, opts)

        {:error, _} = error ->
          error
      end

    elapsed_us = System.monotonic_time(:microsecond) - start_time
    update_stats_atomic(result, elapsed_us)

    result
  end

  @doc """
  Evaluate one named version of a policy (§6.4.1 ¶5).

  A direct ETS read of `{policy_id, version}`: never touches the
  active/latest pointers and does not increment the active
  evaluation stats. This is what shadow evaluation calls, since
  `evaluate/3` resolves only the active version.
  """
  @spec evaluate_version(String.t(), version(), Runtime.eval_context(), keyword()) ::
          Runtime.result()
  def evaluate_version(policy_id, version, eval_context, opts \\ [])
      when is_binary(policy_id) and is_integer(version) do
    case :ets.lookup(@policies_table, {policy_id, version}) do
      [{_key, policy}] -> Runtime.evaluate(policy, eval_context, opts)
      [] -> version_error(policy_id, version)
    end
  rescue
    ArgumentError -> {:error, :not_found}
  end

  @doc """
  Evaluate multiple policies (active versions).

  Reads directly from ETS - no GenServer call, fully concurrent.
  """
  @spec evaluate_all([String.t()], Runtime.eval_context(), keyword()) :: Runtime.result()
  def evaluate_all(policy_ids, eval_context, opts \\ []) when is_list(policy_ids) do
    start_time = System.monotonic_time(:microsecond)

    policies =
      Enum.reduce_while(policy_ids, [], fn policy_id, acc ->
        case get_policy_from_ets(policy_id) do
          {:ok, policy} -> {:cont, [policy | acc]}
          {:error, _} = error -> {:halt, error}
        end
      end)

    result =
      case policies do
        {:error, _} = error ->
          error

        policies when is_list(policies) ->
          Runtime.evaluate_all(Enum.reverse(policies), eval_context, opts)
      end

    elapsed_us = System.monotonic_time(:microsecond) - start_time
    update_stats_atomic(result, elapsed_us)

    result
  end

  @doc """
  Get active version of a policy.
  """
  @spec get_active_version(String.t()) :: {:ok, version()} | {:error, :not_found}
  def get_active_version(policy_id) when is_binary(policy_id) do
    case :ets.lookup(@active_table, policy_id) do
      [{^policy_id, version}] -> {:ok, version}
      [] -> {:error, :not_found}
    end
  rescue
    ArgumentError -> {:error, :not_found}
  end

  @doc """
  Rollback/rollforward: set the active version to a version that
  has been active before (its envelope carries `ever_active`).
  First activation is not possible here — it is `set_status/3`'s
  gated transition. Records `:policy_mode_changed` and, for an
  `:operational` artifact, casts the feed (§6.4.1 ¶2).
  """
  @spec set_active_version(String.t(), version()) :: :ok | {:error, term()}
  def set_active_version(policy_id, version) when is_binary(policy_id) and is_integer(version) do
    GenServer.call(__MODULE__, {:set_active_version, policy_id, version})
  end

  @doc """
  List all versions of a policy.
  """
  @spec list_versions(String.t()) :: [version()]
  def list_versions(policy_id) when is_binary(policy_id) do
    :ets.match_object(@artifacts_table, {{policy_id, :_}, :_})
    |> Enum.map(fn {{^policy_id, version}, _artifact} -> version end)
    |> Enum.sort()
  rescue
    _ -> []
  end

  @doc """
  Delete a policy and all versions.
  """
  @spec delete(String.t()) :: :ok
  def delete(policy_id) when is_binary(policy_id) do
    GenServer.call(__MODULE__, {:delete, policy_id})
  end

  @doc """
  Get pipeline statistics.
  """
  @spec stats() :: map()
  def stats do
    evaluations = get_counter(:evaluations)
    allows = get_counter(:allows)
    denies = get_counter(:denies)
    errors = get_counter(:errors)
    total_time_us = get_counter(:total_time_us)

    avg_time =
      if evaluations > 0 do
        total_time_us / evaluations
      else
        0.0
      end

    %{
      evaluations: evaluations,
      allows: allows,
      denies: denies,
      errors: errors,
      avg_eval_time_us: avg_time,
      wasm_available: Runtime.wasm_available?()
    }
  end

  @doc """
  List all registered policy ids.
  """
  @spec list_policies() :: [String.t()]
  def list_policies do
    @artifacts_table
    |> :ets.tab2list()
    |> Enum.map(fn {{policy_id, _version}, _artifact} -> policy_id end)
    |> Enum.uniq()
  rescue
    _ -> []
  end

  @doc """
  The §6.4.1 ¶1 normalizer — the single string→atom translation
  for S3 policy data, used at registration and at S3's dispatch
  receiver. A fixed allowlist; it never calls String.to_atom/1 on
  input:

  - top-level keys: only `"type"` and `"rules"`;
  - `"type"`: only `"resource_limit"` has a checker; the stub
    types (`"operational"`, `"security"`, `"sla"`) are refused
    with `{:error, :no_checker_for_type}` (¶4);
  - `"rules"` keys: only `"max_cpu"` / `"max_memory"`, values
    numbers in (0, 1]. Every other key — including
    `"max_queue_depth"`, which appears in the repo's own stub
    shape but is read by no checker — is rejected.

  Rejection is whole-map and fail-closed:
  `{:error, {:invalid_operational_rules, details}}`.
  """
  @spec normalize_operational(term()) :: {:ok, map()} | {:error, term()}
  def normalize_operational(data) when is_map(data) do
    stringified = Map.new(data, fn {key, value} -> {to_string(key), value} end)

    with :ok <- check_top_keys(stringified),
         {:ok, type} <- normalize_type(Map.get(stringified, "type")),
         {:ok, rules} <- normalize_rules(Map.get(stringified, "rules")) do
      {:ok, %{type: type, rules: rules}}
    end
  end

  def normalize_operational(_other) do
    {:error, {:invalid_operational_rules, %{reason: "not_a_map"}}}
  end

  defp check_top_keys(stringified) do
    unknown = stringified |> Map.keys() |> Enum.reject(&(&1 in ["type", "rules"]))

    if unknown == [] do
      :ok
    else
      {:error, {:invalid_operational_rules, %{unknown_keys: unknown}}}
    end
  end

  defp normalize_type(nil) do
    {:error, {:invalid_operational_rules, %{missing: "type"}}}
  end

  defp normalize_type(type) do
    case to_string(type) do
      "resource_limit" ->
        {:ok, :resource_limit}

      stub when stub in ["operational", "security", "sla"] ->
        # ¶4: types whose checkers are one-line stubs are refused
        # distinctly — no artifact may claim a coverage that
        # doesn't exist.
        {:error, :no_checker_for_type}

      other ->
        {:error, {:invalid_operational_rules, %{unknown_type: other}}}
    end
  end

  defp normalize_rules(nil) do
    {:error, {:invalid_operational_rules, %{missing: "rules"}}}
  end

  defp normalize_rules(rules) when is_map(rules) do
    stringified = Map.new(rules, fn {key, value} -> {to_string(key), value} end)
    unknown = stringified |> Map.keys() |> Enum.reject(&(&1 in ["max_cpu", "max_memory"]))

    invalid_values =
      stringified
      |> Enum.filter(fn {_key, value} ->
        not (is_number(value) and value > 0 and value <= 1)
      end)
      |> Enum.map(fn {key, _value} -> key end)

    cond do
      unknown != [] ->
        {:error, {:invalid_operational_rules, %{unknown_keys: unknown}}}

      invalid_values != [] ->
        {:error, {:invalid_operational_rules, %{invalid_values: invalid_values}}}

      true ->
        {:ok,
         Map.new(stringified, fn {key, value} ->
           {String.to_existing_atom(key), value}
         end)}
    end
  end

  defp normalize_rules(_other) do
    {:error, {:invalid_operational_rules, %{rules_not_a_map: true}}}
  end

  @doc """
  Seed the governance rules as a corpus artifact (author
  `"system"`, §6.2). The seed is born `:shadow`, like every
  other artifact (Q-08): there is no boot bypass around the
  §6.3 floors, so the detectors read it through
  `governance_rules/0` only once it has been promoted like
  anything else; until then PolicyIntelligence falls back to
  its built-in defaults, which carry the same content. The
  seed is the detector corpus, not an enforcement policy — it
  is never fed to S3 and never evaluated. Idempotent.
  """
  @spec seed_governance_rules(list()) :: {:ok, version()} | {:ok, :already_seeded}
  def seed_governance_rules(rules) when is_list(rules) do
    GenServer.call(__MODULE__, {:seed_governance_rules, rules})
  end

  @doc """
  The active governance rules (the seed artifact's compiled form),
  or `:unavailable` when the store is absent or the seed has not
  been promoted out of `:shadow`. Direct ETS read — safe to call
  from PolicyIntelligence's detectors.
  """
  @spec governance_rules() :: {:ok, list()} | :unavailable
  def governance_rules do
    case :ets.lookup(@artifacts_table, {@governance_id, active_version!(@governance_id)}) do
      [{_key, %{status: :active, compiled: rules}}] when is_list(rules) -> {:ok, rules}
      _ -> :unavailable
    end
  rescue
    ArgumentError -> :unavailable
  end

  @doc """
  §6.3's verdict producer for `:operational` artifacts, called by
  the ReviewCycle's hourly pass (guarded, from branch 3): every
  `:shadow` operational artifact is evaluated against S3's current
  measurements (the D9 real readings, never the enforcement cache)
  and each evaluation is recorded as a `:policy_shadow_verdict`.
  Returns `{:ok, count}`, or `{:error, :measurements_unavailable}`
  (recording nothing) when no real reading exists.
  """
  @spec shadow_evaluate_operational() :: {:ok, non_neg_integer()} | {:error, term()}
  def shadow_evaluate_operational do
    GenServer.call(__MODULE__, :shadow_evaluate_operational, 30_000)
  end

  @doc """
  Canonical JSON for hashing and digests: map keys stringified and
  sorted recursively, tuples as lists, atoms as strings (except
  `true`/`false`/`nil`, which stay native). Deterministic for
  equal terms.
  """
  @spec canonical_json(term()) :: String.t()
  def canonical_json(term) do
    term |> canonical_term() |> Jason.encode!()
  end

  @doc """
  The content hash of a canonical source: lowercase hex sha256.
  """
  @spec content_hash(String.t()) :: String.t()
  def content_hash(source) when is_binary(source) do
    :sha256 |> :crypto.hash(source) |> Base.encode16(case: :lower)
  end

  # GenServer callbacks

  @impl true
  def init(_opts) do
    # Create ETS tables for concurrent reads
    # :protected = GenServer writes, anyone reads
    :ets.new(@policies_table, [
      :set,
      :protected,
      :named_table,
      read_concurrency: true
    ])

    :ets.new(@active_table, [
      :set,
      :protected,
      :named_table,
      read_concurrency: true
    ])

    :ets.new(@latest_table, [
      :set,
      :protected,
      :named_table,
      read_concurrency: true
    ])

    :ets.new(@artifacts_table, [
      :set,
      :protected,
      :named_table,
      read_concurrency: true
    ])

    # Stats table uses :public + write_concurrency for atomic updates
    :ets.new(@stats_table, [
      :set,
      :public,
      :named_table,
      write_concurrency: true
    ])

    # Initialize stat counters
    :ets.insert(@stats_table, {:evaluations, 0})
    :ets.insert(@stats_table, {:allows, 0})
    :ets.insert(@stats_table, {:denies, 0})
    :ets.insert(@stats_table, {:errors, 0})
    :ets.insert(@stats_table, {:total_time_us, 0})

    Logger.info("Policy pipeline started")
    {:ok, %{}}
  end

  @impl true
  def handle_call({:register, policy_id, source, opts}, _from, state) do
    kind = Keyword.get(opts, :kind, :access)

    result =
      case kind do
        :access -> compile_access(policy_id, source, opts)
        :operational -> compile_operational(policy_id, source)
        :corpus -> compile_corpus(policy_id, source, opts)
        other -> {:error, {:unknown_kind, other}}
      end

    case result do
      {:ok, compiled} ->
        artifact =
          store_artifact(state, policy_id, %{
            kind: kind,
            source: source,
            compiled: compiled,
            author: Keyword.get(opts, :author, "operator"),
            provenance: Keyword.get(opts, :provenance, %{})
          })

        {:reply, {:ok, artifact.version}, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:register_rules, policy_id, rules, opts}, _from, state) do
    case DSL.from_rules(rules, Keyword.merge(opts, name: policy_id)) do
      {:ok, policy} ->
        case DSL.validate(policy) do
          :ok ->
            artifact =
              store_artifact(state, policy_id, %{
                kind: :access,
                source: canonical_json(rules),
                compiled: policy,
                author: Keyword.get(opts, :author, "operator"),
                provenance: Keyword.get(opts, :provenance, %{})
              })

            {:reply, {:ok, artifact.version}, state}

          {:error, reason} ->
            {:reply, {:error, {:validation_failed, reason}}, state}
        end

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:register_artifact, policy_id, attrs}, _from, state) do
    kind = Map.get(attrs, :kind, :corpus)
    compiled = Map.get(attrs, :compiled)

    normalized =
      if kind == :operational do
        case normalize_operational(compiled) do
          {:ok, normalized} -> {:ok, normalized}
          {:error, reason} -> {:error, reason}
        end
      else
        {:ok, compiled}
      end

    case normalized do
      {:ok, compiled} ->
        source = Map.get(attrs, :source) || canonical_json(compiled)

        artifact =
          store_artifact(state, policy_id, %{
            kind: kind,
            source: source,
            compiled: compiled,
            author: Map.get(attrs, :author, "operator"),
            provenance: Map.get(attrs, :provenance, %{})
          })

        {:reply, {:ok, artifact.version}, state}

      {:error, reason} ->
        record_rejection(policy_id, reason)
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:set_status, policy_id, status, opts}, _from, state) do
    version = Keyword.get(opts, :version) || latest_version(policy_id)

    with {:ok, artifact} <- fetch_artifact(policy_id, version),
         :ok <- check_transition(artifact, status) do
      if status == :active do
        case promotion_refusal(artifact, opts) do
          {:pass, evidence} ->
            activation_opts = Keyword.put(opts, :evidence, evidence)
            {:reply, apply_activation(state, artifact, activation_opts), state}

          {:refuse, reasons} ->
            {:reply, {:error, reasons}, state}
        end
      else
        {:reply, apply_status(state, artifact, status, opts, nil), state}
      end
    else
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:set_active_version, policy_id, version}, _from, state) do
    case fetch_artifact(policy_id, version) do
      {:ok, %{ever_active: true} = artifact} ->
        {:reply, apply_activation(state, artifact, operator: "operator", via: "rollback"), state}

      {:ok, _artifact} ->
        {:reply, {:error, :never_active}, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:seed_governance_rules, rules}, _from, state) do
    if list_versions(@governance_id) != [] do
      {:reply, {:ok, :already_seeded}, state}
    else
      artifact =
        store_artifact(
          state,
          @governance_id,
          %{
            kind: :corpus,
            source: canonical_json(rules),
            compiled: rules,
            author: "system",
            provenance: %{seed: true}
          },
          status: :shadow
        )

      record_mode_changed(artifact, nil, :shadow, "system", %{seed: true}, nil)

      {:reply, {:ok, artifact.version}, state}
    end
  end

  @impl true
  def handle_call(:shadow_evaluate_operational, _from, state) do
    case current_measurements() do
      {:ok, measurements} ->
        count =
          Enum.count(artifacts(kind: :operational, status: :shadow), fn artifact ->
            record_operational_verdict(artifact, measurements)
          end)

        {:reply, {:ok, count}, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  @impl true
  def handle_call({:delete, policy_id}, _from, state) do
    # Delete all versions
    :ets.match_delete(@policies_table, {{policy_id, :_}, :_})
    :ets.match_delete(@artifacts_table, {{policy_id, :_}, :_})
    # Delete active version entry
    :ets.delete(@active_table, policy_id)
    # Delete latest version entry
    :ets.delete(@latest_table, policy_id)
    Logger.info("Policy deleted: #{policy_id}")
    {:reply, :ok, state}
  end

  # Registration compilation

  defp compile_access(policy_id, source, opts) do
    case DSL.parse(source, Keyword.merge(opts, name: policy_id)) do
      {:ok, policy} ->
        case DSL.validate(policy) do
          :ok -> {:ok, policy}
          {:error, reason} -> {:error, {:validation_failed, reason}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp compile_operational(policy_id, source) do
    case Jason.decode(source) do
      {:ok, decoded} ->
        case normalize_operational(decoded) do
          {:ok, normalized} ->
            {:ok, normalized}

          {:error, reason} ->
            record_rejection(policy_id, reason)
            {:error, reason}
        end

      {:error, _decode_error} ->
        reason = {:invalid_operational_rules, %{reason: "source_not_json"}}
        record_rejection(policy_id, reason)
        {:error, reason}
    end
  end

  defp compile_corpus(_policy_id, _source, opts) do
    case Keyword.fetch(opts, :compiled) do
      {:ok, compiled} -> {:ok, compiled}
      :error -> {:error, :compiled_required_for_corpus}
    end
  end

  # The store

  defp store_artifact(_state, policy_id, attrs, store_opts \\ []) do
    version = (latest_version(policy_id) || 0) + 1

    artifact = %{
      id: policy_id,
      version: version,
      kind: attrs.kind,
      source: attrs.source,
      compiled: attrs.compiled,
      author: attrs.author,
      provenance: attrs.provenance,
      content_hash: content_hash(attrs.source),
      prev_version: if(version > 1, do: version - 1),
      status: Keyword.get(store_opts, :status, :draft),
      ever_active: Keyword.get(store_opts, :ever_active, false),
      created_at: DateTime.utc_now() |> DateTime.to_iso8601(),
      signature: nil
    }

    :ets.insert(@artifacts_table, {{policy_id, version}, artifact})
    :ets.insert(@latest_table, {policy_id, version})

    if artifact.kind == :access do
      :ets.insert(
        @policies_table,
        {{policy_id, version}, Map.put(artifact.compiled, :version, version)}
      )
    end

    Log.record(:policy_artifact, record_form(artifact))
    Logger.info("Policy artifact registered: #{policy_id} v#{version} (#{artifact.kind})")
    artifact
  end

  # The record form of an artifact: the full envelope projected to
  # plain data (structs — the DSL map's DateTime metadata is the
  # live case — become their ISO/string forms, tuples become
  # lists, mirroring the audit log's own canonical form). The
  # artifact's source and content hash ride verbatim; the compiled
  # form is re-derivable from the source, which is what makes the
  # corpus reconstructible from the log.
  defp record_form(artifact), do: json_project(artifact)

  defp json_project(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)
  defp json_project(%NaiveDateTime{} = datetime), do: NaiveDateTime.to_iso8601(datetime)
  defp json_project(%Date{} = date), do: Date.to_iso8601(date)
  defp json_project(%Time{} = time), do: Time.to_iso8601(time)
  defp json_project(%_{} = struct), do: struct |> Map.from_struct() |> json_project()

  defp json_project(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {key, json_project(value)} end)
  end

  defp json_project(list) when is_list(list), do: Enum.map(list, &json_project/1)

  defp json_project(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> json_project()
  end

  defp json_project(other), do: other

  defp record_rejection(policy_id, reason) do
    Log.record(:policy_artifact_rejected, %{
      artifact_id: policy_id,
      reason: inspect(reason)
    })
  end

  # Status transitions

  defp check_transition(artifact, status) do
    allowed = %{
      draft: [:shadow, :retired],
      shadow: [:active, :retired],
      active: [:shadow, :retired],
      retired: []
    }

    if status in Map.get(allowed, artifact.status, []) do
      :ok
    else
      {:error, [:invalid_transition]}
    end
  end

  defp apply_status(_state, artifact, status, opts, evidence) do
    updated = %{artifact | status: status}
    :ets.insert(@artifacts_table, {{artifact.id, artifact.version}, updated})

    if status != :active and active_version!(artifact.id) == artifact.version do
      :ets.delete(@active_table, artifact.id)
    end

    record_mode_changed(
      updated,
      artifact.status,
      status,
      Keyword.get(opts, :operator, "operator"),
      evidence,
      Keyword.get(opts, :override_reason)
    )

    :ok
  end

  # Activation (promotion or rollback): move the pointer, demote
  # the previously active version to :shadow, record, and feed.
  defp apply_activation(state, artifact, opts) do
    previous_active = active_version!(artifact.id)

    if previous_active && previous_active != artifact.version do
      case fetch_artifact(artifact.id, previous_active) do
        {:ok, previous} ->
          :ets.insert(
            @artifacts_table,
            {{previous.id, previous.version}, %{previous | status: :shadow}}
          )

        _ ->
          :ok
      end
    end

    updated = %{artifact | status: :active, ever_active: true}
    :ets.insert(@artifacts_table, {{artifact.id, artifact.version}, updated})
    :ets.insert(@active_table, {artifact.id, artifact.version})

    evidence =
      case Keyword.get(opts, :via) do
        "rollback" -> %{via: "rollback"}
        _ -> Keyword.get(opts, :evidence)
      end

    record_mode_changed(
      updated,
      artifact.status,
      :active,
      Keyword.get(opts, :operator, "operator"),
      evidence,
      Keyword.get(opts, :override_reason)
    )

    notify_feed(updated)
    _ = state
    :ok
  end

  defp record_mode_changed(artifact, from, to, operator, evidence, override_reason) do
    Log.record(:policy_mode_changed, %{
      artifact_id: artifact.id,
      version: artifact.version,
      kind: artifact.kind,
      from: from,
      to: to,
      operator: operator,
      evidence: evidence,
      override_reason: override_reason
    })
  end

  defp notify_feed(%{kind: :operational} = artifact) do
    case Process.whereis(PolicyFeed) do
      nil -> :ok
      pid -> GenServer.cast(pid, {:active_operational_changed, artifact})
    end

    :ok
  end

  defp notify_feed(_artifact), do: :ok

  # The §6.3 floors. Floors 1–2 are pure reads of the audit log and
  # record nothing; the detector floor runs only once they pass.
  defp promotion_refusal(artifact, opts) do
    entries = Log.entries_between()

    verdicts =
      Enum.filter(entries, fn entry ->
        entry["type"] == "policy_shadow_verdict" and
          entry["payload"]["artifact_id"] == artifact.id and
          entry["payload"]["version"] == artifact.version
      end)

    reasons =
      []
      |> add_reason(verdicts == [], :no_shadow_verdicts)
      |> add_reason(not time_floor_met?(entries, artifact), :time_floor)

    if reasons != [] do
      {:refuse, Enum.reverse(reasons)}
    else
      detector_floor(artifact, opts, verdicts)
    end
  end

  defp add_reason(reasons, true, reason), do: [reason | reasons]
  defp add_reason(reasons, false, _reason), do: reasons

  defp time_floor_met?(entries, artifact) do
    shadow_ts =
      entries
      |> Enum.filter(fn entry ->
        entry["type"] == "policy_mode_changed" and
          entry["payload"]["artifact_id"] == artifact.id and
          entry["payload"]["version"] == artifact.version and
          entry["payload"]["to"] == "shadow"
      end)
      |> Enum.map(fn entry -> parse_ts(entry["ts"]) end)
      |> Enum.reject(&is_nil/1)
      |> Enum.max(DateTime, fn -> nil end)

    now = DateTime.utc_now()

    case shadow_ts do
      nil -> false
      ts -> DateTime.diff(now, ts, :second) >= 24 * 3600
    end
  end

  defp parse_ts(ts) when is_binary(ts) do
    case DateTime.from_iso8601(ts) do
      {:ok, datetime, _offset} -> datetime
      _ -> nil
    end
  end

  defp parse_ts(_other), do: nil

  defp detector_floor(artifact, opts, verdicts) do
    if Process.whereis(PolicyIntelligence) == nil do
      {:refuse, [:detector_unavailable]}
    else
      proposal = detector_proposal(artifact)
      {:ok, corpus_artifacts} = active_corpus()
      corpus = judge_corpus(corpus_artifacts)

      case PolicyIntelligence.recommend_governance(proposal, corpus) do
        {:ok, result} ->
          run_id = "detector_#{System.unique_integer([:positive])}"

          Log.record(:policy_detector_findings, %{
            artifact_id: artifact.id,
            version: artifact.version,
            corpus_versions: Enum.map(corpus_artifacts, &"#{&1.id}@#{&1.version}"),
            path: "policy_intelligence",
            conflicts: Map.get(result, :conflicts, []),
            overlaps: Map.get(result, :overlaps, []),
            run_id: run_id
          })

          seq = detector_findings_seq(run_id)
          conflicts = Map.get(result, :conflicts, [])

          if conflicts != [] and is_nil(Keyword.get(opts, :override_reason)) do
            {:refuse, [:detector_conflict]}
          else
            evidence = %{
              shadow_verdicts: length(verdicts),
              would_allow:
                Enum.count(verdicts, fn v ->
                  v["payload"]["verdict"] in ["allow", "would_allow"]
                end),
              would_deny:
                Enum.count(verdicts, fn v ->
                  v["payload"]["verdict"] in ["deny", "would_deny"]
                end),
              seq_from: verdicts |> Enum.map(& &1["seq"]) |> Enum.min(),
              seq_to: verdicts |> Enum.map(& &1["seq"]) |> Enum.max(),
              detector_findings_seq: seq
            }

            {:pass, evidence}
          end

        {:error, _reason} ->
          {:refuse, [:detector_unavailable]}
      end
    end
  rescue
    _ -> {:refuse, [:detector_unavailable]}
  end

  # The detector consumes governance-shaped policy maps: the
  # artifact's S3 type names the authority domain for :operational
  # artifacts; :access artifacts contribute no map-shaped rules
  # (their rules are DSL AST, a different shape — honestly, no
  # detector-visible conflicts can arise from them here).
  defp detector_proposal(artifact) do
    case artifact.kind do
      :operational ->
        %{
          "id" => artifact.id,
          "type" => to_string(artifact.compiled.type),
          "version" => artifact.version,
          "rules" =>
            Map.new(artifact.compiled.rules, fn {key, value} -> {to_string(key), value} end)
        }

      _other ->
        %{"id" => artifact.id, "type" => to_string(artifact.kind), "version" => artifact.version}
    end
  end

  defp judge_corpus(artifacts) do
    Enum.flat_map(artifacts, fn
      %{compiled: compiled} when is_map(compiled) -> [compiled]
      _other -> []
    end)
  end

  defp detector_findings_seq(run_id) do
    Log.entries_between()
    |> Enum.filter(fn entry ->
      entry["type"] == "policy_detector_findings" and
        entry["payload"]["run_id"] == run_id
    end)
    |> Enum.map(fn entry -> entry["seq"] end)
    |> List.first()
  end

  # Shadow evaluation of :operational artifacts (§6.3)

  defp current_measurements do
    cpu = ControlSupervisor.get_current_cpu_usage()
    memory = ControlSupervisor.get_current_memory_usage()

    if is_number(cpu) and is_number(memory) do
      {:ok, %{cpu: cpu, memory: memory}}
    else
      {:error, :measurements_unavailable}
    end
  rescue
    _ -> {:error, :measurements_unavailable}
  end

  defp record_operational_verdict(artifact, measurements) do
    verdict = operational_verdict(artifact.compiled, measurements)

    active_verdict =
      case fetch_artifact(artifact.id, active_version!(artifact.id)) do
        {:ok, %{version: active_version, compiled: compiled}}
        when active_version != artifact.version ->
          operational_verdict(compiled, measurements)

        _ ->
          nil
      end

    Log.record(:policy_shadow_verdict, %{
      artifact_id: artifact.id,
      version: artifact.version,
      seam: "review_cycle",
      verdict: verdict,
      input_digest: content_hash(canonical_json(measurements)),
      active_verdict: active_verdict
    })

    true
  end

  defp operational_verdict(%{rules: rules}, measurements) do
    breached? =
      (is_number(rules[:max_cpu]) and measurements.cpu > rules.max_cpu) or
        (is_number(rules[:max_memory]) and measurements.memory > rules.max_memory)

    if breached?, do: "would_deny", else: "would_allow"
  end

  defp operational_verdict(_compiled, _measurements), do: "unevaluable"

  # Private helpers - ETS operations

  defp fetch_artifact(policy_id, version) when is_integer(version) do
    case :ets.lookup(@artifacts_table, {policy_id, version}) do
      [{_key, artifact}] -> {:ok, artifact}
      [] -> {:error, :not_found}
    end
  end

  defp fetch_artifact(_policy_id, _version), do: {:error, :not_found}

  defp latest_version(policy_id) do
    case :ets.lookup(@latest_table, policy_id) do
      [{^policy_id, version}] -> version
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp active_version!(policy_id) do
    case :ets.lookup(@active_table, policy_id) do
      [{^policy_id, version}] -> version
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp version_error(policy_id, version) do
    case fetch_artifact(policy_id, version) do
      {:ok, _artifact} -> {:error, :not_evaluable}
      {:error, _reason} -> {:error, :version_not_found}
    end
  end

  defp get_policy_from_ets(policy_id) do
    case :ets.lookup(@active_table, policy_id) do
      [{^policy_id, version}] ->
        case :ets.lookup(@policies_table, {policy_id, version}) do
          [{_key, policy}] -> {:ok, policy}
          [] -> {:error, :version_not_found}
        end

      [] ->
        {:error, :policy_not_found}
    end
  end

  defp canonical_term(map) when is_map(map) do
    map
    |> Enum.map(fn {key, value} -> {to_string(key), canonical_term(value)} end)
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Map.new()
  end

  defp canonical_term(list) when is_list(list), do: Enum.map(list, &canonical_term/1)

  defp canonical_term(tuple) when is_tuple(tuple) do
    tuple |> Tuple.to_list() |> canonical_term()
  end

  defp canonical_term(atom) when is_atom(atom) and not is_boolean(atom) and not is_nil(atom) do
    Atom.to_string(atom)
  end

  defp canonical_term(other), do: other

  defp update_stats_atomic(result, elapsed_us) do
    # Atomic counter updates - no locking needed
    :ets.update_counter(@stats_table, :evaluations, 1)
    :ets.update_counter(@stats_table, :total_time_us, elapsed_us)

    case result do
      :allow -> :ets.update_counter(@stats_table, :allows, 1)
      :deny -> :ets.update_counter(@stats_table, :denies, 1)
      {:error, _} -> :ets.update_counter(@stats_table, :errors, 1)
    end
  rescue
    # ETS table might not exist in tests
    ArgumentError -> :ok
  end

  defp get_counter(key) do
    case :ets.lookup(@stats_table, key) do
      [{^key, value}] -> value
      [] -> 0
    end
  rescue
    ArgumentError -> 0
  end
end
