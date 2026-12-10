defmodule Cybernetic.Workloads.SDLC.Intake do
  @moduledoc """
  Event intake for fleet proactivity (spec §§3–5, §9.3):
  the stage that turns a GitHub event into a recorded
  decision.

  Every Trigger — one immutable event concerning one Item
  — is gated by a deterministic, fail-closed gate (§4.1),
  assessed against the standing Rules (§4.2), and given
  **exactly one disposition** from the closed set of §2,
  recorded in the audit record as `:fleet_trigger_received`
  and `:fleet_trigger_disposition`. There is no silent
  drop anywhere in intake.

  ## Dedupe (§3.2)

  The SeenSet remains the only seen/attempted authority,
  and the audit record is the only trigger registry — no
  second store is created here. A Trigger is `duplicate`
  when its identity was already received (redelivery), or
  when the Item's current version already stands in the
  SeenSet (terminal, dead-lettered, or attempted). A prior
  `unavailable` disposition is the one exception: it is
  the bounded retry path of §10.1 (2 re-offers), not a
  duplicate.

  ## Observe integrity (§11, Phase 1)

  By default **intake admits nothing.** A positive
  assessment in an `observe` Category is recorded as
  `would_accept`; a Category configured `auto` is clamped
  to observe (`effective_mode` says so) unless the context
  carries an `:admission` callback -- supplied only by the
  Fleet boot-trigger path when admission is explicitly
  enabled with trust clients (see
  `Cybernetic.Workloads.SDLC.Admission`), never by
  `context_for/1` or poll discovery. The
  would-acts themselves are transcribed into Jay's ledger
  by the main-chat flow from the run artifact — this
  module's dispositions are the canonical source (§5.2).

  ## The global stop (§9.3)

  Stop state is derived from the audit record — the
  latest of `:fleet_global_stop` /
  `:fleet_global_stop_lifted` wins — never from a side
  file. While a stop stands, intake records the Trigger
  and halts it: `ignored_filtered` with reason
  `global_stop`, no assessment, no admission, on either
  path.
  """

  require Logger

  alias Cybernetic.Audit.Log
  alias Cybernetic.VSM.Node.Config
  alias Cybernetic.Workloads.SDLC.GitHubFeed
  alias Cybernetic.Workloads.SDLC.Rules
  alias Cybernetic.Workloads.SDLC.SeenSet

  @identity_prefix "fleet:v1"
  @max_unavailable_retries 2

  @type trigger :: %{
          identity: binary(),
          event_type: binary(),
          action: binary() | nil,
          repo: binary(),
          number: integer() | nil,
          version: binary(),
          sender: binary() | nil,
          sender_type: binary() | nil,
          transport: binary(),
          item: map()
        }

  @type context :: %{
          required(:configs) => [Config.t()],
          required(:rules) => Rules.t(),
          required(:modes) => map(),
          required(:producing_repos) => [binary()],
          optional(:run_id) => binary() | nil,
          optional(:admission) => function()
        }

  @type disposition :: %{
          trigger_id: binary(),
          disposition: binary(),
          filter_reason: binary() | nil,
          matched_rule: binary() | nil,
          matched_rule_version: pos_integer() | nil,
          rules_version: pos_integer(),
          category: {binary(), atom()} | nil,
          accept_mode: binary() | nil,
          effective_mode: binary() | nil,
          strength: binary() | nil,
          seen_state: binary() | nil
        }

  # ------------------------------------------------------------------
  # Trigger construction
  # ------------------------------------------------------------------

  @doc """
  Build a Trigger from a GitHub webhook event: the event
  name (`"issues"` / `"pull_request"`) and the decoded
  event payload. The Item is built by the feed's own
  mapping, so an event and a pass see the same Item.
  """
  @spec trigger_from_event(binary(), map()) :: {:ok, trigger()} | {:error, term()}
  def trigger_from_event(event_name, payload)
      when event_name in ["issues", "pull_request"] and is_map(payload) do
    source_key = if event_name == "issues", do: "issue", else: "pull_request"

    with %{} = object <- Map.get(payload, source_key),
         %{"full_name" => repo} <- Map.get(payload, "repository") do
      item = event_item(event_name, object)
      version = item[:version] || SeenSet.version(item)

      {:ok,
       %{
         identity: "#{@identity_prefix}:#{repo}:#{event_name}:#{item[:number]}:#{version}",
         event_type: event_name,
         action: payload["action"],
         repo: repo,
         number: item[:number],
         version: version,
         sender: get_in(payload, ["sender", "login"]),
         sender_type: get_in(payload, ["sender", "type"]),
         transport: "github_event",
         item: item
       }}
    else
      _other -> {:error, :malformed_event}
    end
  end

  def trigger_from_event(_event_name, _payload), do: {:error, :unsupported_event}

  @doc """
  Build a Trigger for the poll-discovery transport
  (§3.3's implementation choice for repos whose events
  cannot reach this workflow): an Item the backstop pass
  discovered, with the Item's author as its sender.
  """
  @spec trigger_from_discovery(map(), binary()) :: trigger()
  def trigger_from_discovery(item, repo) do
    event_type = if item[:kind] == :pr, do: "pull_request", else: "issues"
    version = SeenSet.version(item)

    %{
      identity: "#{@identity_prefix}:#{repo}:#{event_type}:#{item[:number]}:#{version}",
      event_type: event_type,
      action: "discovered",
      repo: repo,
      number: item[:number],
      version: version,
      sender: item[:author],
      sender_type: "User",
      transport: "poll_discovery",
      item: item
    }
  end

  # The list endpoint marks PRs with a `pull_request` key
  # on the entry; a pull_request *event* payload is the PR
  # itself and carries no such key. Supply it so the feed's
  # one mapping yields the PR item either way.
  defp event_item("pull_request", object),
    do: GitHubFeed.item_from_payload(Map.put(object, "pull_request", %{}))

  defp event_item(_event_name, object), do: GitHubFeed.item_from_payload(object)

  # ------------------------------------------------------------------
  # The global stop (§9.3)
  # ------------------------------------------------------------------

  @doc """
  Whether a global stop currently stands, derived from
  the audit record: the latest stop/lift record wins.
  """
  @spec stopped?() :: boolean()
  def stopped? do
    Log.entries_between()
    |> Enum.filter(&(&1["type"] in ["fleet_global_stop", "fleet_global_stop_lifted"]))
    |> List.last()
    |> case do
      %{"type" => "fleet_global_stop"} -> true
      _other -> false
    end
  end

  # ------------------------------------------------------------------
  # Processing
  # ------------------------------------------------------------------

  @doc """
  Process one Trigger end to end: record its receipt,
  gate it, assess it, record its one disposition, and
  return that disposition.
  """
  @spec process_trigger(trigger(), context()) :: {:ok, disposition()}
  def process_trigger(trigger, context) do
    Log.record(:fleet_trigger_received, %{
      trigger_id: trigger.identity,
      event_type: trigger.event_type,
      action: trigger.action,
      sender: trigger.sender,
      repo: trigger.repo,
      item_id: SeenSet.key(trigger.item),
      transport: trigger.transport,
      run_id: context[:run_id]
    })

    disposition = decide(trigger, context)

    Log.record(:fleet_trigger_disposition, Map.put(disposition, :trigger_id, trigger.identity))

    {:ok, Map.put(disposition, :trigger_id, trigger.identity)}
  end

  @doc """
  Build an intake context for a set of node configs: the
  standing Rules from the shipped file, the mode table and
  producing list from the Intake app env (runtime.exs
  fills them from the `SDLC_FLEET_*` variables), and the
  current run id when the fleet runs under Actions.
  """
  @spec context_for([Config.t()]) :: context()
  def context_for(configs) do
    env = Application.get_env(:cybernetic, __MODULE__, [])

    modes =
      Map.new(Keyword.get(env, :accept_modes, []), fn {repo, kind, mode} ->
        {{repo, kind}, mode}
      end)

    %{
      configs: configs,
      rules: Rules.load!(),
      modes: modes,
      producing_repos: Keyword.get(env, :producing_repos, []),
      run_id: System.get_env("GITHUB_RUN_ID")
    }
  end

  @doc """
  Record discovery triggers for a backstop pass's new
  items (§3.3 transport for cross-repo repos): exactly
  one trigger per Item version — an Item version the
  SeenSet already tracks, or whose trigger the record
  already holds, is not re-synthesized. Best-effort, like
  every recording seam: a failure here never changes the
  cycle that called it. The context is built for the
  calling node's own config — the discovery road only
  ever speaks for the repo it discovered in.
  """
  @spec record_discovery([map()], Config.t()) :: :ok
  def record_discovery(items, %Config{} = config) do
    context = context_for([config])
    repo = Map.get(config.target, :repo)
    seen = SeenSet.restore(config)

    Enum.each(items, fn item ->
      trigger = trigger_from_discovery(item, repo)

      unless seen_version?(seen, item) or trigger_recorded?(trigger.identity) do
        process_trigger(trigger, context)
      end
    end)

    :ok
  rescue
    _ -> :ok
  catch
    :exit, _ -> :ok
  end

  # ------------------------------------------------------------------
  # The decision pipeline
  # ------------------------------------------------------------------

  defp decide(trigger, context) do
    base = %{
      disposition: nil,
      filter_reason: nil,
      matched_rule: nil,
      matched_rule_version: nil,
      rules_version: context.rules.rules_version,
      category: nil,
      accept_mode: nil,
      effective_mode: nil,
      strength: nil,
      seen_state: nil
    }

    cond do
      stopped?() ->
        %{base | disposition: "ignored_filtered", filter_reason: "global_stop"}

      self_originated?(trigger) ->
        %{base | disposition: "ignored_filtered", filter_reason: "self_originated"}

      trigger.sender != "jmanhype" ->
        %{base | disposition: "ignored_filtered", filter_reason: "sender_not_jay"}

      true ->
        gate_and_assess(trigger, context, base)
    end
  end

  defp self_originated?(%{sender: "github-actions[bot]", sender_type: "Bot"}), do: true
  defp self_originated?(_trigger), do: false

  defp gate_and_assess(trigger, context, base) do
    case Enum.find(context.configs, &(Map.get(&1.target, :repo) == trigger.repo)) do
      nil ->
        %{base | disposition: "ignored_filtered", filter_reason: "repo_not_in_fleet"}

      config ->
        case seen_gate(trigger, config) do
          {:duplicate, seen_state} ->
            %{base | disposition: "duplicate", seen_state: seen_state}

          :pass ->
            assess(trigger, context, config, base)
        end
    end
  end

  # Gate cases 4 (§4.1) + trigger dedupe (§3.2): what the
  # record and the SeenSet already know about this Item
  # version decides before any assessment runs.
  defp seen_gate(trigger, config) do
    prior = prior_dispositions(trigger.identity)

    cond do
      retryable_unavailable?(prior) ->
        :pass

      prior != [] ->
        {:duplicate, "trigger_recorded"}

      true ->
        case seen_state(SeenSet.restore(config), trigger.item) do
          nil -> :pass
          state -> {:duplicate, state}
        end
    end
  end

  defp prior_dispositions(identity) do
    Log.entries_between()
    |> Enum.filter(fn entry ->
      entry["type"] == "fleet_trigger_disposition" and
        entry["payload"]["trigger_id"] == identity
    end)
    |> Enum.map(& &1["payload"]["disposition"])
  end

  # §10.1: an `unavailable` disposition is retried, not
  # deduplicated — bounded at 2 re-offers.
  defp retryable_unavailable?(prior) do
    prior != [] and
      Enum.all?(prior, &(&1 == "unavailable")) and
      length(prior) <= @max_unavailable_retries
  end

  defp seen_state(seen, item) do
    case Map.get(seen, SeenSet.key(item)) do
      %{version: version} = entry ->
        if version == SeenSet.version(item), do: entry_state(entry)

      _other ->
        nil
    end
  end

  defp entry_state(%{terminal: true}), do: "terminal"
  defp entry_state(%{dead_lettered: true}), do: "dead_lettered"
  defp entry_state(_entry), do: "attempted"

  defp seen_version?(seen, item) do
    case Map.get(seen, SeenSet.key(item)) do
      %{version: version} -> version == SeenSet.version(item)
      _other -> false
    end
  end

  defp trigger_recorded?(identity) do
    Log.entries_between()
    |> Enum.any?(fn entry ->
      entry["type"] == "fleet_trigger_received" and
        entry["payload"]["trigger_id"] == identity
    end)
  end

  # ------------------------------------------------------------------
  # Assessment (§4.2)
  # ------------------------------------------------------------------

  defp assess(trigger, context, config, base) do
    item = trigger.item
    hint_complete? = complete_hint?(item)
    candidate_kind = candidate_kind(trigger, item, hint_complete?)
    category = {trigger.repo, candidate_kind}
    mode = Map.get(context.modes, category, :observe)
    base = %{base | category: category, accept_mode: Atom.to_string(mode)}

    if mode == :off do
      # §5.1: `off` governs the event path — its candidates
      # are not assessed and are filtered with the named
      # reason. (Jay's own filings still arrive via the
      # backstop under their existing autonomy; that is the
      # other path, not this disposition.)
      %{base | disposition: "ignored_filtered", filter_reason: "category_off"}
    else
      judge(trigger, context, config, base, candidate_kind, hint_complete?)
    end
  end

  defp candidate_kind(_trigger, item, true), do: item[:work]
  defp candidate_kind(%{event_type: "pull_request"}, _item, false), do: :reviewer
  defp candidate_kind(_trigger, _item, false), do: :triage

  defp judge(trigger, context, config, base, candidate_kind, hint_complete?) do
    producing? = trigger.repo in context.producing_repos

    case match_rules(trigger, context, config, candidate_kind, hint_complete?, producing?) do
      {:rule, rule, kind} ->
        positive = %{
          base
          | disposition: "would_accept",
            matched_rule: rule.id,
            matched_rule_version: rule.version,
            category: {trigger.repo, kind},
            strength: strength(trigger.item),
            effective_mode: "observe"
        }

        maybe_admit(trigger, context, config, positive, %{
          kind: kind,
          rule_id: rule.id,
          rule_version: rule.version,
          hint_complete?: hint_complete?
        })

      :hint_path ->
        positive = %{
          base
          | disposition: "would_accept",
            strength: "explicit",
            effective_mode: "observe"
        }

        maybe_admit(trigger, context, config, positive, %{
          kind: candidate_kind,
          rule_id: nil,
          rule_version: nil,
          hint_complete?: hint_complete?
        })

      :inert ->
        %{
          base
          | disposition: "deferred_to_backstop",
            filter_reason: "rule_outside_envelope"
        }

      :no_match ->
        %{base | disposition: "deferred_to_backstop"}
    end
  end

  # The admission seam, and only it: a callback present AND
  # the FINAL {repo, kind} Category configured auto (a
  # fixed-kind rule may have moved the kind). Anything else
  # returns today's would_accept map untouched. The callback
  # is total here -- a raise/exit becomes one unavailable
  # disposition, so exactly-one survives it.
  defp maybe_admit(trigger, context, config, positive, assessment) do
    callback = context[:admission]

    if is_function(callback, 3) and
         Map.get(context.modes, {trigger.repo, assessment.kind}, :observe) == :auto do
      assessment =
        Map.merge(assessment, %{
          base: positive,
          rules_version: context.rules.rules_version,
          producing_repos: context.producing_repos
        })

      try do
        case callback.(config, trigger, assessment) do
          %{} = disposition -> disposition
          _other -> unavailable(positive, "admission_callback_invalid")
        end
      rescue
        error -> unavailable(positive, Exception.message(error))
      catch
        :exit, reason -> unavailable(positive, inspect(reason))
        :throw, reason -> unavailable(positive, inspect(reason))
      end
    else
      positive
    end
  end

  defp unavailable(positive, reason) do
    %{positive | disposition: "unavailable", filter_reason: reason, effective_mode: "auto"}
  end

  # Every enabled Rule is judged exactly once (§4.2). A
  # complete hint block with no matching Rule still
  # positively assesses via the hint pre-authorization
  # path — the existing granted autonomy arriving by a
  # new road — and says so on the record.
  defp match_rules(trigger, context, config, candidate_kind, hint_complete?, producing?) do
    match_context = %{
      event_type: trigger.event_type,
      repo: trigger.repo,
      candidate_kind: candidate_kind,
      hint_complete?: hint_complete?,
      producing?: producing?
    }

    results =
      Enum.map(context.rules.rules, fn rule ->
        {rule, Rules.match(rule, match_context, config.worker_kinds)}
      end)

    cond do
      match = Enum.find(results, fn {_rule, result} -> match?({:match, _kind}, result) end) ->
        {rule, {:match, kind}} = match
        {:rule, rule, kind}

      hint_complete? ->
        :hint_path

      Enum.any?(results, fn {_rule, result} -> match?({:inert, _reason}, result) end) ->
        :inert

      true ->
        :no_match
    end
  end

  # A complete hint block (§4.1 case 3): kind, scope
  # paths, and acceptance — the static pre-authorization
  # Jay files with the Item.
  @doc "Whether an item carries a complete hint block (revalidation reads this too)."
  @spec complete_hint?(map()) :: boolean()
  def complete_hint?(item) do
    work = item[:work]
    scope = item[:scope]
    acceptance = item[:acceptance]

    work in [:triage, :reviewer, :tester, :coder, :tool] and
      is_map(scope) and (scope[:paths] || []) != [] and
      is_map(acceptance) and
      ((acceptance[:tests] || []) != [] or (acceptance[:commands] || []) != [])
  end

  defp strength(item) do
    case item[:strength] do
      nil -> "inferred"
      strength -> Atom.to_string(strength)
    end
  end
end
