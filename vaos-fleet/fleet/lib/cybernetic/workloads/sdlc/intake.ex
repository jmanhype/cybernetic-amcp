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
  would-acts themselves are transcribed into the owner's ledger
  by the main-chat flow from the run artifact — this
  module's dispositions are the canonical source (§5.2).

  One further positive-assessment input exists beside
  the Rules: the hintless triage policy (UNI-hlok,
  `Cybernetic.Workloads.SDLC.TriagePolicy`). A caller
  that classified a hintless event at its seam and
  recorded the decision may carry an `auto_admit`
  outcome in the context's `:triage` key; when no Rule
  matches, that decision positively assesses the
  candidate kind, recorded under the deciding class's
  name. It is an assessment input only — the admission
  seam below still decides admission, a triage decision
  never widens the node's envelope kinds (the `:inert`
  case defers regardless), and a context without
  `:triage` (the poll road, every direct caller) sees
  exactly the standing deferral.

  Polling is discovery, not a bypass: a cycle admits a
  polled Item only from a disposition recorded here in
  that same pass — positive (`would_accept`), final
  Category configured `auto`, admission explicitly
  enabled, no global stop (see `Cybernetic.Workloads.SDLC`).
  `observe`/`off`, non-owner, deferred, duplicate, stopped,
  and unrecorded Items are never admitted on any path in
  this kit. (The reference spec's §3.4 preserved a live
  instance's pre-existing backstop autonomy; a fresh
  product instance has no such grant to preserve.)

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

  alias Cybernetic.Audit.Coordinates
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
          optional(:triage_decision_seq) => pos_integer(),
          optional(:triage_policy_hash) => binary(),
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
          seen_state: binary() | nil,
          tool_grants: map()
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
  Folded incrementally over the log's proven tail
  (`Cybernetic.Audit.Log.replay_cached/3`) — the first
  call of an incarnation, and any cursor the barrier
  cannot prove, reads the whole record; no stop is ever
  answered from a tail that did not prove itself the
  chain's continuation up to the log's own head.
  """
  @spec stopped?() :: boolean()
  def stopped? do
    case Log.replay_cached(:fleet_global_stop, false, fn entry, stopped ->
           case entry["type"] do
             "fleet_global_stop" -> true
             "fleet_global_stop_lifted" -> false
             _other -> stopped
           end
         end) do
      {:ok, stopped} -> stopped
      :not_running -> false
    end
  end

  # The trigger registry, folded the same way: which trigger
  # identities were received, and each identity's disposition
  # names in order beside its latest disposition payload.
  # The audit record stays the only registry — this is its
  # process-local derivation, rebuilt in full whenever the
  # log cannot prove a tail, never a second store. It grows
  # with triggers, not with audit entries.
  defp trigger_registry do
    empty = %{received: MapSet.new(), dispositions: %{}}

    case Log.replay_cached(:fleet_trigger_registry, empty, &fold_trigger/2) do
      {:ok, registry} -> registry
      :not_running -> empty
    end
  end

  defp fold_trigger(
         %{"type" => "fleet_trigger_received", "payload" => %{"trigger_id" => id}},
         registry
       )
       when is_binary(id) do
    %{registry | received: MapSet.put(registry.received, id)}
  end

  defp fold_trigger(
         %{"type" => "fleet_trigger_disposition", "payload" => %{"trigger_id" => id} = payload},
         registry
       )
       when is_binary(id) do
    dispositions =
      Map.update(registry.dispositions, id, {[payload["disposition"]], payload}, fn {names, _} ->
        {names ++ [payload["disposition"]], payload}
      end)

    %{registry | dispositions: dispositions}
  end

  defp fold_trigger(_entry, registry), do: registry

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
    _ = discover(items, config)
    :ok
  end

  @doc """
  Discovery with its decisions returned: a map from
  `{SeenSet.key, SeenSet.version}` to the disposition
  recorded for that Item version in THIS pass — plus, for a
  version already recorded, its prior disposition ONLY when
  that disposition was positive under `auto` and the sender
  is still the owner: the SeenSet re-offer road (attempt cap,
  dead-letter, terminal suppression stay the cycle's checks).
  A prior observe/off/deferred/duplicate/stopped disposition
  is never revived — mode changes are prospective (§5.1) —
  but it is returned as a `prior_not_revived` marker carrying
  the recorded disposition evidence and trigger id, so the
  cycle's gate reasons can name the real prior decision
  instead of claiming none was recorded (the common restart
  case: `seen` starts empty, the record does not). A marker
  is never eligible; only a fresh disposition or a revived
  auto-positive one can be. Any failure returns an empty
  map — the cycle treats absence as ineligible, so a
  recording failure admits nothing (fail-closed), never the
  old best-effort-and-work-anyway. Polling is discovery
  only; this map is the sole bridge from a poll to any
  admission decision, and it carries no admission callback.
  """
  @spec discover([map()], Config.t()) :: %{optional({binary(), binary()}) => disposition()}
  def discover(items, %Config{} = config) do
    context = context_for([config])
    repo = Map.get(config.target, :repo)
    seen = SeenSet.restore(config)

    Enum.reduce(items, %{}, fn item, acc ->
      key = {SeenSet.key(item), SeenSet.version(item)}

      # A duplicated Item version in one snapshot keeps the
      # first decision: the second occurrence finds its own
      # trigger already recorded by the first, and its
      # not-revived marker must not overwrite the fresh
      # disposition both occurrences classify from.
      if Map.has_key?(acc, key) do
        acc
      else
        trigger = trigger_from_discovery(item, repo)

        disposition =
          if seen_version?(seen, item) or trigger_recorded?(trigger.identity) do
            prior_auto_positive(trigger) || prior_marker(trigger, seen, item)
          else
            {:ok, disposition} = process_trigger(trigger, context)
            disposition
          end

        Map.put(acc, key, disposition)
      end
    end)
  rescue
    _ -> %{}
  catch
    :exit, _ -> %{}
  end

  # The re-offer decision, read back from the audit record
  # (tuples were sanitized to lists, atoms to strings).
  # Kinds are whitelisted, never atomized from the record.
  @kind_atoms %{
    "triage" => :triage,
    "reviewer" => :reviewer,
    "tester" => :tester,
    "coder" => :coder,
    "tool" => :tool
  }

  defp prior_auto_positive(trigger) do
    if owner_sender?(trigger) and not stopped?() do
      trigger_registry().dispositions
      |> Map.get(trigger.identity)
      |> case do
        {_names,
         %{
           "accept_mode" => "auto",
           "category" => [repo, kind_name]
         } = payload} ->
          # An in-flight refusal is a deferral, not a
          # verdict: revive it like would_accept once
          # workers drain (cycle re-checks its guard).
          revivable =
            payload["disposition"] == "would_accept" or
              payload["filter_reason"] == "revalidation_failed:in_flight"

          case revivable && Map.fetch(@kind_atoms, kind_name) do
            {:ok, kind} ->
              revived = %{
                disposition: "would_accept",
                category: {repo, kind},
                strength: payload["strength"],
                trigger_id: trigger.identity,
                prior: true
              }

              # The T16 naming note (UNI-hlok closure
              # disposition 1, carried to UNI-asy3): a
              # triage-admitted revival runs under the
              # ORIGINAL admitting policy, and the revival
              # names that policy's evidence — the
              # original `:hlok_triage_decision` audit
              # seq and the admitting policy's hash —
              # read back from the recorded disposition
              # itself, never from current policy. A
              # disposition recorded before the linkage
              # was carried (or never triage-admitted)
              # revives exactly as it always has.
              case {payload["triage_decision_seq"], payload["triage_policy_hash"]} do
                {seq, hash} when is_integer(seq) and is_binary(hash) ->
                  Map.merge(revived, %{
                    triage_decision_seq: seq,
                    triage_policy_hash: hash
                  })

                _absent ->
                  revived
              end

            :error ->
              nil
          end

        _other ->
          nil
      end
    end
  end

  # The not-revived marker: the prior decision's recorded
  # evidence, read back from the audit registry, flagged
  # so the cycle gate can never mistake it for a fresh or
  # revived disposition. `prior_kind` says what the record
  # actually holds — a disposition, only a SeenSet version,
  # or a received trigger whose disposition has not landed
  # — so the gate reason never claims more than that.
  defp prior_marker(trigger, seen, item) do
    base = %{
      disposition: nil,
      filter_reason: nil,
      seen_state: nil,
      category: nil,
      trigger_id: trigger.identity,
      prior: true,
      prior_not_revived: true,
      prior_kind: nil
    }

    case Map.get(trigger_registry().dispositions, trigger.identity) do
      {_names, %{} = payload} ->
        %{
          base
          | disposition: payload["disposition"],
            filter_reason: payload["filter_reason"],
            seen_state: payload["seen_state"],
            category: recorded_category(payload["category"]),
            prior_kind: :disposition
        }

      _none ->
        if seen_version?(seen, item) do
          %{base | seen_state: seen_state(seen, item), prior_kind: :seen_version}
        else
          %{base | prior_kind: :trigger_received}
        end
    end
  end

  defp recorded_category([repo, kind_name]) when is_binary(repo) do
    case Map.fetch(@kind_atoms, kind_name) do
      {:ok, kind} -> {repo, kind}
      :error -> nil
    end
  end

  defp recorded_category(_other), do: nil

  @doc """
  The configured accept mode for one Category, from the
  same Intake app env `context_for/1` reads. Unconfigured
  Categories are `:observe` — there is no other default.
  """
  @spec accept_mode(binary(), atom()) :: :observe | :auto | :off
  def accept_mode(repo, kind) do
    Application.get_env(:cybernetic, __MODULE__, [])
    |> Keyword.get(:accept_modes, [])
    |> Enum.find_value(:observe, fn
      {^repo, ^kind, mode} when mode in [:observe, :auto, :off] -> mode
      _other -> nil
    end)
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
      seen_state: nil,
      tool_grants: Coordinates.unknown_tool_grants()
    }

    cond do
      stopped?() ->
        %{base | disposition: "ignored_filtered", filter_reason: "global_stop"}

      self_originated?(trigger) ->
        %{base | disposition: "ignored_filtered", filter_reason: "self_originated"}

      not owner_sender?(trigger) ->
        %{base | disposition: "ignored_filtered", filter_reason: "sender_not_owner"}

      true ->
        gate_and_assess(trigger, context, base)
    end
  end

  # Sole human originator: the configured owner login only.
  # Unconfigured (or blank) owner admits nobody -- fail closed.
  defp owner_sender?(trigger) do
    owner = Application.get_env(:cybernetic, __MODULE__, [])[:owner]
    is_binary(owner) and owner != "" and trigger.sender == owner
  end

  defp self_originated?(%{sender: "github-actions[bot]", sender_type: "Bot"}), do: true
  defp self_originated?(_trigger), do: false

  defp gate_and_assess(trigger, context, base) do
    case Enum.find(context.configs, &(Map.get(&1.target, :repo) == trigger.repo)) do
      nil ->
        %{base | disposition: "ignored_filtered", filter_reason: "repo_not_in_fleet"}

      config ->
        base = %{base | tool_grants: Coordinates.live_tool_grants(config.node_id)}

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
    case Map.get(trigger_registry().dispositions, identity) do
      {names, _latest} -> names
      nil -> []
    end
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
    MapSet.member?(trigger_registry().received, identity)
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
      # §5.1: `off` candidates are not assessed and are
      # filtered with the named reason. In this kit no path
      # admits them — polling included.
      %{
        base
        | disposition: "ignored_filtered",
          filter_reason: "category_off",
          effective_mode: "off"
      }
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
        # A fixed-kind rule may have moved the kind: the
        # coordinates are the FINAL category's, never the
        # candidate's. Intake itself admits nothing without
        # the admission callback, so auto clamps to observe
        # here (the callback's disposition says auto only
        # when it actually ran).
        final_mode = Map.get(context.modes, {trigger.repo, kind}, :observe)

        positive = %{
          base
          | disposition: "would_accept",
            matched_rule: rule.id,
            matched_rule_version: rule.version,
            category: {trigger.repo, kind},
            accept_mode: Atom.to_string(final_mode),
            strength: strength(trigger.item),
            effective_mode: Coordinates.effective_mode(final_mode, false, false)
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
            filter_reason: "rule_outside_envelope",
            effective_mode: "observe"
        }

      :no_match ->
        triage_admit(trigger, context, config, base, candidate_kind, hint_complete?)
    end
  end

  # The triage road (UNI-hlok): no Rule matched, and the
  # event carries no complete hint — the deferral case.
  # A caller that ran the hintless triage policy at its
  # seam (the doorbell path) may carry its recorded
  # decision in the context: an `auto_admit` decision
  # for this event's class positively assesses the
  # candidate kind here, on the record as the triage
  # class that decided it, and the admission seam above
  # still governs whether anything is actually admitted
  # (callback present AND the Category configured auto).
  # Anything else in the context — a `hint_gated`
  # decision, a refusal already handled at the seam, or
  # no triage material at all (every other transport,
  # the poll road included) — is exactly the standing
  # behaviour: defer to the backstop. The `:inert` case
  # never reaches here: a Rule outside the node's
  # envelope kinds defers regardless of triage, because
  # triage attenuates and routes — it does not widen the
  # envelope.
  defp triage_admit(trigger, context, config, base, candidate_kind, hint_complete?) do
    case Map.get(context, :triage) do
      %{decision: :auto_admit, class: class, policy_version: version} = triage
      when is_binary(class) and is_integer(version) ->
        rule_id = "hlok-triage:" <> class
        final_mode = Map.get(context.modes, {trigger.repo, candidate_kind}, :observe)

        positive = %{
          base
          | disposition: "would_accept",
            matched_rule: rule_id,
            matched_rule_version: version,
            strength: strength(trigger.item),
            effective_mode: Coordinates.effective_mode(final_mode, false, false)
        }

        # The T16 naming note: the recorded disposition
        # carries the admitting triage decision's own
        # coordinates — its audit seq and the admitting
        # policy's hash — so a later revival under the
        # original policy (prior_auto_positive/1) can
        # name them from the record it reads back. A
        # caller that ran triage without recording a
        # decision seq carries neither field, and its
        # dispositions are exactly the pre-note shape.
        positive =
          case {Map.get(triage, :triage_decision_seq), Map.get(triage, :policy_hash)} do
            {seq, hash} when is_integer(seq) and is_binary(hash) ->
              Map.merge(positive, %{
                triage_decision_seq: seq,
                triage_policy_hash: hash
              })

            _absent ->
              positive
          end

        maybe_admit(trigger, context, config, positive, %{
          kind: candidate_kind,
          rule_id: rule_id,
          rule_version: version,
          hint_complete?: hint_complete?
        })

      _absent_or_not_auto ->
        %{base | disposition: "deferred_to_backstop", effective_mode: "observe"}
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
  # the owner files with the Item.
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
