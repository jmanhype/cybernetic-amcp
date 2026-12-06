defmodule Cybernetic.VSM.Node.Bus do
  @moduledoc """
  Per-node AMQP bindings: the bus face of a VSM node
  (`Cybernetic.VSM.Node.Config` children — the fleet's SDLC
  nodes).

  Until this module, nodes never touched the bus: their E1
  feeds were injected 0-arity funs and their escalations were
  in-process calls and telemetry. The transport itself was
  real (the parent's S1/S2/S3/S5 consumers ride it), but
  per-node bindings were the unbuilt frontier. This module
  is the node's addressing, envelope, and publication seam;
  `Cybernetic.VSM.Node.BusConsumer` is the receiving end,
  and `Cybernetic.Core.Transport.AMQP.Topology` remains the
  single declaration site for every queue and binding named
  here.

  ## Addressing (all on the `cyb.commands` topic exchange)

    * **Work items** — routing key
      `vsm.s1.node.<slug>.work` (the repo topic shape
      `vsm.s1.{domain}.{action}` with domain `node.<slug>`),
      bound to the node's own queue `cyb.node.<slug>.work`.
      The key deliberately does NOT match the parent's
      `s1.#` binding: a node's work item is the node's own
      S1 input, not the parent S1's, and must never be
      double-delivered to `cyb.s1.ops`.
    * **Algedonic escalations** — routing key
      `s3.algedonic.<pain|pleasure>.node.<slug>`, which the
      parent's existing `s3.#` binding routes to
      `cyb.s3.control`, where the parent's S3 consumer
      classifies `.algedonic.pain` / `.algedonic.pleasure`
      keys as algedonic signals. This is the Pedram-route
      vertical fabric: pain rides up, paperwork does not.

  `<slug>` is the node id made topic-safe (`slug/1`). A
  config's `amqp_prefix`, when set, replaces the default
  `vsm.s1.node.<slug>` work-key prefix — the prefix field
  the node foundation reserved for exactly this.

  ## §7 invariants (Child System 4 spec)

  The bus is built so it cannot become what §7 forbids:

    * **No S4-to-S4 channel.** No binding named here routes
      anything to a System 4 queue (`cyb.s4.llm`), no key
      addresses a node's S4, and this module exposes no
      function that sends a message to any S4 — the only
      upward publication is algedonic, addressed to S3.
    * **No upward forecast delivery.** A node's ChildS4
      forecast stays inside the node (it feeds ChildS3's
      settlement, per spec). `publish_algedonic/3` — the
      sole upward path — refuses any signal whose payload
      carries a forecast (`{:error,
      :s7_no_upward_forecast_delivery}`), so the refusal is
      enforced at the seam, not by convention.

  ## Selection

  The bus is additive and opt-in per node:
  `enabled?/1` is true only when the node's
  `config.target.bus` is `:amqp`. With it unset (every
  pre-bus config), no consumer starts, nothing is
  published, and the injected-fun feed is the node's only
  input — behavior exactly as before. Publication goes
  through the configured transport
  (`Cybernetic.Transport.Behaviour` by default; the
  `:transport` option or the `:node_bus` app env's
  `:transport` key substitutes another
  `Cybernetic.Transport.Behaviour` module, which is the
  hermetic test seam).
  """

  alias Cybernetic.VSM.Node.Config

  @exchange "cyb.commands"
  @envelope_version "1.0"
  @work_item_type "vsm.s1.node.work_item"
  @algedonic_type "vsm.s3.algedonic.node_escalation"

  # Item fields that survive the wire. A delivered item is
  # rebuilt with exactly these atom keys — the same shape an
  # injected feed returns — and nothing else crosses: a bus
  # payload cannot smuggle arbitrary atoms or keys into the
  # node's cycle.
  @item_fields %{
    "id" => :id,
    "kind" => :kind,
    "number" => :number,
    "age_days" => :age_days,
    "labels" => :labels,
    "title" => :title,
    "work" => :work,
    "scope" => :scope,
    "acceptance" => :acceptance,
    "base_ref" => :base_ref,
    "strength" => :strength,
    "eos_card" => :eos_card,
    "eos_epic" => :eos_epic
  }

  @kinds %{"issue" => :issue, "pr" => :pr}
  @work_kinds %{
    "triage" => :triage,
    "reviewer" => :reviewer,
    "tester" => :tester,
    "coder" => :coder
  }
  @strengths %{"explicit" => :explicit, "inferred" => :inferred}

  @doc """
  Whether a node's bus face is on: the node's target opts
  in with `bus: :amqp`. Anything else — including every
  pre-bus config — is off, and the node behaves exactly as
  it did before the bus existed.
  """
  @spec enabled?(Config.t()) :: boolean()
  def enabled?(%Config{} = config), do: Map.get(config.target, :bus) == :amqp
  def enabled?(_other), do: false

  @doc """
  The topic-safe form of a node id: every character outside
  `[a-zA-Z0-9_-]` becomes `_`. Node ids are caller-supplied
  and stable (`sdlc/cybernetic-amcp` slugs to
  `sdlc_cybernetic-amcp`), so the slug is the node's
  durable bus identity.
  """
  @spec slug(String.t()) :: String.t()
  def slug(node_id) when is_binary(node_id) do
    String.replace(node_id, ~r/[^a-zA-Z0-9_-]/, "_")
  end

  @doc "The exchange every node binding and publication uses."
  @spec exchange() :: String.t()
  def exchange, do: @exchange

  @doc "The node's own work queue, declared by Topology."
  @spec work_queue(String.t()) :: String.t()
  def work_queue(node_id), do: "cyb.node.#{slug(node_id)}.work"

  @doc """
  The routing key that delivers a work item to exactly one
  node. A config's `amqp_prefix` replaces the default
  prefix (`vsm.s1.node.<slug>`); the `.work` action suffix
  is constant.
  """
  @spec work_routing_key(Config.t() | String.t()) :: String.t()
  def work_routing_key(%Config{} = config) do
    prefix = config.amqp_prefix || "vsm.s1.node.#{slug(config.node_id)}"
    prefix <> ".work"
  end

  def work_routing_key(node_id) when is_binary(node_id) do
    "vsm.s1.node.#{slug(node_id)}.work"
  end

  @doc """
  The routing key for a node's algedonic escalation of the
  given signal type (`:pain` or `:pleasure`). The key is
  shaped so the parent's standing `s3.#` binding delivers
  it to the parent's S3 queue — the existing vertical
  fabric, no new parent machinery.
  """
  @spec algedonic_routing_key(String.t(), :pain | :pleasure) :: String.t()
  def algedonic_routing_key(node_id, signal_type)
      when signal_type in [:pain, :pleasure] do
    "s3.algedonic.#{signal_type}.node.#{slug(node_id)}"
  end

  @doc """
  Build the message-contract envelope (AGENTS.md): every
  bus message carries `version`, `type`, `correlation_id`,
  `timestamp`, `source`, and `payload`. The source names
  the node (`node.<slug>`), so attribution survives every
  hop.
  """
  @spec envelope(String.t(), String.t(), map()) :: map()
  def envelope(node_id, type, payload) when is_map(payload) do
    %{
      "version" => @envelope_version,
      "type" => type,
      "correlation_id" => generate_correlation_id(),
      "timestamp" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "source" => "node.#{slug(node_id)}",
      "payload" => payload
    }
  end

  @doc """
  Publish one work item to a node's work queue. The item is
  the same map an injected feed returns (`%{id, kind, ...}`);
  it rides in the envelope's payload under `"item"`, with
  string keys, and the node's consumer rebuilds it through
  `decode_work_item/1`. Returns the transport's verdict.
  """
  @spec publish_work_item(Config.t() | String.t(), map(), keyword()) ::
          :ok | {:error, term()}
  def publish_work_item(config_or_node_id, item, opts \\ []) when is_map(item) do
    node_id = node_id_of(config_or_node_id)
    payload = %{"node_id" => node_id, "item" => wire_item(item)}
    message = envelope(node_id, @work_item_type, payload)

    transport(opts).publish(@exchange, work_routing_key(config_or_node_id), message, opts)
  end

  @doc """
  Publish a node's algedonic escalation to the parent —
  the only upward publication this module offers. The
  signal is a map with `:kind` (what happened, e.g.
  `:amendment_proposal`), `:intensity`, and an optional
  `:signal_type` (`:pain` by default, or `:pleasure`) and
  `:signal_id`. The payload carries the node id and the
  `algedonic.<type>` marker the parent's S3 classifier
  reads, so the signal is attributed to the node at
  dispatch.

  §7: a signal whose payload carries a forecast — under a
  `:forecast` / `"forecast"` key, at the top level or
  nested one level down — is refused with
  `{:error, :s7_no_upward_forecast_delivery}` and nothing
  is published. Forecasts are the node's own; they never
  ride up as a feed.
  """
  @spec publish_algedonic(Config.t() | String.t(), map(), keyword()) ::
          :ok | {:error, term()}
  def publish_algedonic(config_or_node_id, signal, opts \\ [])
      when is_map(signal) do
    if carries_forecast?(signal) do
      {:error, :s7_no_upward_forecast_delivery}
    else
      node_id = node_id_of(config_or_node_id)
      signal_type = signal_type_of(signal)
      payload = algedonic_payload(node_id, signal, signal_type)

      message = envelope(node_id, @algedonic_type, payload)
      key = algedonic_routing_key(node_id, signal_type)
      transport(opts).publish(@exchange, key, message, opts)
    end
  end

  @doc """
  Rebuild a feed-shaped item from a delivered work-item
  payload (the envelope's `"payload"` map, string keys).
  Only the whitelisted item fields cross, with `kind`,
  `work`, and `strength` re-atomized against their known
  values; an unknown kind or a missing id is not an item
  at all. Returns `{:ok, item}` or
  `{:error, :invalid_work_item}`.
  """
  @spec decode_work_item(term()) :: {:ok, map()} | {:error, :invalid_work_item}
  def decode_work_item(%{"item" => raw}) when is_map(raw), do: build_item(raw)
  def decode_work_item(_other), do: {:error, :invalid_work_item}

  @doc """
  Drain the items a node's bus consumer has buffered, in
  arrival order. The workload calls this inside its cycle,
  so a bus-delivered item enters the cycle through exactly
  the path an injected-feed item takes (same snapshot,
  same dedup, same admission valve). Returns
  `{:error, :bus_unavailable}` when the node has no live
  consumer — the caller treats that as an empty inbox.
  """
  @spec drain(String.t()) :: {:ok, [map()]} | {:error, :bus_unavailable}
  def drain(node_id) do
    case Cybernetic.VSM.Node.Supervisor.whereis(node_id, :bus) do
      nil ->
        {:error, :bus_unavailable}

      pid ->
        {:ok, Cybernetic.VSM.Node.BusConsumer.drain(pid)}
    end
  rescue
    # The registry itself may not be running (a tree that
    # never started the node supervisor): that is an
    # unavailable inbox too, not a crash for the caller.
    ArgumentError -> {:error, :bus_unavailable}
  catch
    :exit, _ -> {:error, :bus_unavailable}
  end

  # --- internals -------------------------------------------

  defp signal_type_of(signal) do
    case signal[:signal_type] || signal["signal_type"] do
      type when type in [:pain, :pleasure] -> type
      _other -> :pain
    end
  end

  defp algedonic_payload(node_id, signal, signal_type) do
    %{
      "type" => "algedonic.#{signal_type}",
      "node_id" => node_id,
      "kind" => to_string(signal[:kind] || signal["kind"] || "escalation"),
      "intensity" => signal[:intensity] || signal["intensity"] || 5,
      "signal_id" => signal[:signal_id] || signal["signal_id"] || generate_signal_id(node_id),
      "detail" => wire_value(signal[:detail] || signal["detail"] || %{})
    }
  end

  defp node_id_of(%Config{} = config), do: config.node_id
  defp node_id_of(node_id) when is_binary(node_id), do: node_id

  defp transport(opts) do
    opts[:transport] ||
      Application.get_env(:cybernetic, :node_bus, [])[:transport] ||
      Cybernetic.Transport.Behaviour
  end

  defp carries_forecast?(signal) do
    Enum.any?(signal, fn
      {key, _value} when key in [:forecast, "forecast"] -> true
      {_key, %{} = nested} -> Map.has_key?(nested, :forecast) or Map.has_key?(nested, "forecast")
      {_key, _value} -> false
    end)
  end

  defp build_item(raw) do
    item =
      Enum.reduce(@item_fields, %{}, fn {wire, field}, acc ->
        case Map.fetch(raw, wire) do
          {:ok, value} -> Map.put(acc, field, decode_field(field, value))
          :error -> acc
        end
      end)

    cond do
      not is_binary(item[:id]) or item.id == "" ->
        {:error, :invalid_work_item}

      item[:kind] not in [nil, :issue, :pr] ->
        {:error, :invalid_work_item}

      item[:work] not in [nil, :triage, :reviewer, :tester, :coder] ->
        {:error, :invalid_work_item}

      true ->
        {:ok, item}
    end
  end

  defp decode_field(:kind, value), do: Map.get(@kinds, value, value)
  defp decode_field(:work, value), do: Map.get(@work_kinds, value, value)
  defp decode_field(:strength, value), do: Map.get(@strengths, value, value)
  defp decode_field(:labels, value) when is_list(value), do: value
  defp decode_field(:scope, value) when is_map(value), do: atomize_hints(value)
  defp decode_field(:acceptance, value) when is_map(value), do: atomize_hints(value)
  defp decode_field(_field, value), do: value

  # Scope/acceptance hints are feed-authored task data the
  # mandate builder reads with atom keys; only their known
  # hint keys cross.
  @hint_fields %{
    "paths" => :paths,
    "max_files" => :max_files,
    "tests" => :tests,
    "commands" => :commands
  }

  defp atomize_hints(map) do
    Enum.reduce(@hint_fields, %{}, fn {wire, field}, acc ->
      case Map.fetch(map, wire) do
        {:ok, value} -> Map.put(acc, field, value)
        :error -> acc
      end
    end)
  end

  # Outbound wire shape: atom keys become strings, atom
  # values that name kinds become strings; everything else
  # passes through Jason-safe values unchanged.
  defp wire_item(item) do
    Map.new(item, fn {key, value} -> {to_string(key), wire_value(value)} end)
  end

  defp wire_value(value) when is_atom(value) and not is_nil(value) and not is_boolean(value),
    do: Atom.to_string(value)

  defp wire_value(value) when is_map(value) do
    Map.new(value, fn {key, val} -> {to_string(key), wire_value(val)} end)
  end

  defp wire_value(value) when is_list(value), do: Enum.map(value, &wire_value/1)
  defp wire_value(value), do: value

  defp generate_correlation_id do
    "corr_#{System.unique_integer([:positive, :monotonic])}_#{:rand.uniform(999_999)}"
  end

  defp generate_signal_id(node_id) do
    "sig_#{slug(node_id)}_#{System.unique_integer([:positive, :monotonic])}_#{:rand.uniform(999_999)}"
  end
end
