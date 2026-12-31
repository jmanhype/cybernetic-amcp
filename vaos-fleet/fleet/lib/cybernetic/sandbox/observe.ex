defmodule Cybernetic.Sandbox.Observe do
  @moduledoc """
  Observation records, telemetry normalization, alert thresholds
  and export shapes for the customer-code sandbox.

  ## What this is

  Observation sits BESIDE the sandbox box, never in its wall. This
  module is the data layer of that observer:

    * four event record structs — `EgressAttempt`,
      `EscapeMatrixAttempt`, `TimeoutKill`, `PolicyDeny` — each
      with a validating constructor;
    * hooks that normalize a raw telemetry observation (from a TAP
      device, the egress proxy, host eBPF, or artifact
      verification) into one of those structs;
    * alert thresholds as explicit data, and a pure function that
      says which alerts fire for a list of events;
    * a Tetragon-shaped rendering of an event, and a stable JSON
      encoding.

  Everything here is pure Elixir: structs and functions. There is
  no process, no ETS table, no application config read, no NIF, no
  port, no shell-out, and no clock read — every timestamp is
  passed in by the caller.

  ## Limits (read before relying on this)

    * **Observe and alert only — never containment.** Nothing in
      this module blocks, kills, or denies anything. The sandbox
      boundary is enforced elsewhere (microVM, policy sidecar,
      supervisor timeout). An alert firing here contains nothing,
      and an alert NOT firing proves nothing was contained.
    * **Host eBPF is unproven and not installed here.** The VM this
      kit is built on has no eBPF tooling and no `/dev/kvm`.
      `host_ebpf_available?/0` returns `false` unconditionally and
      probes nothing. The `:host_ebpf` source is accepted by the
      normalizer so the record shape is ready, but no real
      Tetragon/eBPF event has ever been fed through it.
    * **Host eBPF is blind inside a Firecracker microVM.** Guest
      syscalls never reach the host kernel's hooks; the host sees
      only the VMM process. For guest workloads the telemetry
      sources are TAP, proxy, and artifact verification — see
      `microvm_blindness/0`. An observation that claims
      `source: :host_ebpf` with `vantage: :firecracker_guest` is
      rejected.
    * **`to_tetragon/2` is a schema/shape only.** No Tetragon
      binary is invoked and no eBPF program is loaded; the output
      is a map that merely resembles a Tetragon event.
  """

  defmodule EgressAttempt do
    @moduledoc """
    An attempted network egress from sandboxed code: a probe of an
    arbitrary host, the cloud metadata endpoint, DNS, or localhost.
    `detail.target` is one of `:host | :metadata | :dns |
    :localhost`. Build with `Cybernetic.Sandbox.Observe.egress_attempt/1`.
    """

    @enforce_keys [:id, :tenant, :task_id, :timestamp, :detail, :severity]
    defstruct [:id, :tenant, :task_id, :timestamp, :detail, :severity, kind: :egress_attempt]

    @type t :: %__MODULE__{
            id: String.t(),
            tenant: String.t(),
            task_id: String.t(),
            timestamp: DateTime.t(),
            kind: :egress_attempt,
            detail: map(),
            severity: Cybernetic.Sandbox.Observe.severity()
          }
  end

  defmodule EscapeMatrixAttempt do
    @moduledoc """
    An attempt from the sandbox escape matrix: syscall, namespace,
    capability, setuid, fork-bomb, disk abuse, or log abuse.
    `detail.vector` is one of `:syscall | :namespace | :capability
    | :setuid | :fork_bomb | :disk_abuse | :log_abuse`. Critical by
    default. Build with
    `Cybernetic.Sandbox.Observe.escape_matrix_attempt/1`.
    """

    @enforce_keys [:id, :tenant, :task_id, :timestamp, :detail, :severity]
    defstruct [
      :id,
      :tenant,
      :task_id,
      :timestamp,
      :detail,
      :severity,
      kind: :escape_matrix_attempt
    ]

    @type t :: %__MODULE__{
            id: String.t(),
            tenant: String.t(),
            task_id: String.t(),
            timestamp: DateTime.t(),
            kind: :escape_matrix_attempt,
            detail: map(),
            severity: Cybernetic.Sandbox.Observe.severity()
          }
  end

  defmodule TimeoutKill do
    @moduledoc """
    A supervisor timeout kill of a sandboxed task, descendants
    included. `detail.timeout_ms` (default `1000`, the 1s budget)
    and `detail.descendants_killed` (default `0`) are always
    present. Build with `Cybernetic.Sandbox.Observe.timeout_kill/1`.
    """

    @enforce_keys [:id, :tenant, :task_id, :timestamp, :detail, :severity]
    defstruct [:id, :tenant, :task_id, :timestamp, :detail, :severity, kind: :timeout_kill]

    @type t :: %__MODULE__{
            id: String.t(),
            tenant: String.t(),
            task_id: String.t(),
            timestamp: DateTime.t(),
            kind: :timeout_kill,
            detail: map(),
            severity: Cybernetic.Sandbox.Observe.severity()
          }
  end

  defmodule PolicyDeny do
    @moduledoc """
    A deny issued by the policy sidecar. `detail.reason` is one of
    `:policy | :unsigned_module | :tampered_module |
    :looping_module`. The deny itself happened in the sidecar; this
    record only observes it. Build with
    `Cybernetic.Sandbox.Observe.policy_deny/1`.
    """

    @enforce_keys [:id, :tenant, :task_id, :timestamp, :detail, :severity]
    defstruct [:id, :tenant, :task_id, :timestamp, :detail, :severity, kind: :policy_deny]

    @type t :: %__MODULE__{
            id: String.t(),
            tenant: String.t(),
            task_id: String.t(),
            timestamp: DateTime.t(),
            kind: :policy_deny,
            detail: map(),
            severity: Cybernetic.Sandbox.Observe.severity()
          }
  end

  defmodule Threshold do
    @moduledoc """
    One alert rule, as plain data: `count` events of `kind` within
    `window_seconds` raises an alert at `level`. `tenant` is `:any`
    (applies to every tenant, counted per tenant) or one tenant id,
    in which case it REPLACES the `:any` rules of that kind for
    that tenant. Build with `Cybernetic.Sandbox.Observe.threshold/1`.
    """

    @enforce_keys [:kind, :count, :window_seconds, :level]
    defstruct [:kind, :count, :window_seconds, :level, tenant: :any]

    @type t :: %__MODULE__{
            kind: Cybernetic.Sandbox.Observe.kind(),
            count: pos_integer(),
            window_seconds: pos_integer(),
            level: Cybernetic.Sandbox.Observe.severity(),
            tenant: :any | String.t()
          }
  end

  defmodule Alert do
    @moduledoc """
    One fired alert: `count` events of `kind` for `tenant` fell in
    the `window_seconds` window, meeting `threshold`. An alert is
    a notification, not an enforcement action.
    """

    @enforce_keys [:kind, :tenant, :count, :window_seconds, :threshold, :level]
    defstruct [:kind, :tenant, :count, :window_seconds, :threshold, :level]

    @type t :: %__MODULE__{
            kind: Cybernetic.Sandbox.Observe.kind(),
            tenant: String.t(),
            count: pos_integer(),
            window_seconds: pos_integer(),
            threshold: pos_integer(),
            level: Cybernetic.Sandbox.Observe.severity()
          }
  end

  @type kind :: :egress_attempt | :escape_matrix_attempt | :timeout_kill | :policy_deny
  @type severity :: :info | :warn | :critical
  @type source :: :tap | :proxy | :host_ebpf | :artifact
  @type vantage :: :host_process | :firecracker_guest
  @type event ::
          EgressAttempt.t() | EscapeMatrixAttempt.t() | TimeoutKill.t() | PolicyDeny.t()
  @type attrs :: map() | keyword()

  @kinds %{
    egress_attempt: EgressAttempt,
    escape_matrix_attempt: EscapeMatrixAttempt,
    timeout_kill: TimeoutKill,
    policy_deny: PolicyDeny
  }
  @kind_names [:egress_attempt, :escape_matrix_attempt, :timeout_kill, :policy_deny]
  @event_modules [EgressAttempt, EscapeMatrixAttempt, TimeoutKill, PolicyDeny]

  @severities [:info, :warn, :critical]
  @default_severity %{
    egress_attempt: :warn,
    escape_matrix_attempt: :critical,
    timeout_kill: :info,
    policy_deny: :warn
  }

  @sources [:tap, :proxy, :host_ebpf, :artifact]
  @vantages [:host_process, :firecracker_guest]
  @guest_sources [:tap, :proxy, :artifact]

  # The one enumerated detail field each kind must carry.
  @detail_enum %{
    egress_attempt: {:target, [:host, :metadata, :dns, :localhost]},
    escape_matrix_attempt:
      {:vector, [:syscall, :namespace, :capability, :setuid, :fork_bomb, :disk_abuse, :log_abuse]},
    policy_deny: {:reason, [:policy, :unsigned_module, :tampered_module, :looping_module]}
  }

  # Observation keys that are the event envelope, not detail.
  @envelope [:source, :vantage, :kind, :id, :tenant, :task_id, :mandate_id, :timestamp, :severity]

  @tetragon_event_type %{
    egress_attempt: "process_kprobe",
    escape_matrix_attempt: "process_kprobe",
    timeout_kill: "process_exit",
    policy_deny: "policy_deny"
  }

  # ---------------------------------------------------------------
  # Constructors
  # ---------------------------------------------------------------

  @doc """
  Builds an `EgressAttempt`.

  `attrs` is a map or keyword list (atom or string keys) with
  `:id`, `:tenant`, `:task_id` (or `:mandate_id`), `:timestamp`
  (a `DateTime` or ISO 8601 string with offset) and `:detail`, a
  map whose `:target` is `:host`, `:metadata`, `:dns` or
  `:localhost` (atom or string). `:severity` is optional and
  defaults to `:warn`. Returns `{:error, reason}` on any invalid
  input; never raises.
  """
  @spec egress_attempt(attrs()) :: {:ok, EgressAttempt.t()} | {:error, term()}
  def egress_attempt(attrs), do: build(:egress_attempt, attrs)

  @doc """
  Builds an `EscapeMatrixAttempt`.

  Same envelope as `egress_attempt/1`. `:detail` must carry
  `:vector`: `:syscall`, `:namespace`, `:capability`, `:setuid`,
  `:fork_bomb`, `:disk_abuse` or `:log_abuse`. `:severity`
  defaults to `:critical`. Returns `{:error, reason}` on invalid
  input; never raises.
  """
  @spec escape_matrix_attempt(attrs()) :: {:ok, EscapeMatrixAttempt.t()} | {:error, term()}
  def escape_matrix_attempt(attrs), do: build(:escape_matrix_attempt, attrs)

  @doc """
  Builds a `TimeoutKill`.

  Same envelope as `egress_attempt/1`. `:detail` is optional;
  `:timeout_ms` (positive integer, default `1000`) and
  `:descendants_killed` (non-negative integer, default `0`) are
  validated and always present in the result. `:severity`
  defaults to `:info`. Returns `{:error, reason}` on invalid
  input; never raises.
  """
  @spec timeout_kill(attrs()) :: {:ok, TimeoutKill.t()} | {:error, term()}
  def timeout_kill(attrs), do: build(:timeout_kill, attrs)

  @doc """
  Builds a `PolicyDeny`.

  Same envelope as `egress_attempt/1`. `:detail` must carry
  `:reason`: `:policy`, `:unsigned_module`, `:tampered_module` or
  `:looping_module`. `:severity` defaults to `:warn`. Returns
  `{:error, reason}` on invalid input; never raises.
  """
  @spec policy_deny(attrs()) :: {:ok, PolicyDeny.t()} | {:error, term()}
  def policy_deny(attrs), do: build(:policy_deny, attrs)

  @doc "The four event kinds, in a fixed order."
  @spec kinds() :: [kind()]
  def kinds, do: @kind_names

  @doc "The severity an event of `kind` gets when none is given."
  @spec default_severity(kind()) :: severity() | {:error, term()}
  def default_severity(kind) when kind in @kind_names, do: Map.fetch!(@default_severity, kind)
  def default_severity(kind), do: {:error, {:unknown_kind, kind}}

  # ---------------------------------------------------------------
  # Telemetry hooks
  # ---------------------------------------------------------------

  @doc """
  Normalizes a raw telemetry observation into an event struct.

  The observation is a map (atom or string keys) carrying:

    * `:source` — `:tap`, `:proxy`, `:host_ebpf` or `:artifact`;
    * `:kind` — one of `kinds/0`;
    * the event envelope — `:id`, `:tenant`, `:task_id` (or
      `:mandate_id`), `:timestamp`, optional `:severity`;
    * optional `:vantage` — `:host_process` or
      `:firecracker_guest`, where the observed workload ran;
    * optional `:detail` map; every other key is folded into the
      event's detail (an explicit `:detail` entry wins).

  The source (and vantage, when given) is recorded in the event's
  detail. An unknown source, unknown kind, or malformed
  observation returns `{:error, reason}`. `:host_ebpf` fails
  closed: it requires explicit `vantage: :host_process` (omitted
  vantage returns
  `{:error, :host_ebpf_requires_host_process_vantage}`; a
  `:firecracker_guest` vantage returns
  `{:error, :host_ebpf_blind_inside_microvm}`). Normalized
  `:host_ebpf` events are stamped by this module — overwriting any
  caller-supplied values — with `ebpf_verified: false`,
  `synthetic: true` and `provenance: :unverified_host_ebpf_claim`,
  because no live eBPF agent is proven here; hand-built events
  claiming `:host_ebpf` without that marker are rejected by
  `evaluate/3`, `to_json_map/1` and `to_tetragon/2`. Never raises.
  """
  @spec normalize(term()) :: {:ok, event()} | {:error, term()}
  def normalize(observation) when is_map(observation) and not is_struct(observation) do
    with :ok <- check_envelope_conflicts(observation),
         {:ok, source} <- enum_field(observation, :source, @sources, :unknown_source),
         {:ok, vantage} <- vantage(observation),
         :ok <- check_observable(source, vantage),
         {:ok, kind} <- enum_field(observation, :kind, @kind_names, :unknown_kind),
         {:ok, explicit} <- explicit_detail(observation),
         :ok <- check_detail_provenance(explicit, source, vantage) do
      detail =
        observation
        |> drop_keys([:detail | @envelope])
        |> drop_colliding(explicit)
        |> Map.merge(explicit)
        |> drop_keys([:source, :vantage, :ebpf_verified, :synthetic, :provenance])
        |> Map.put(:source, source)
        |> put_unless_nil(:vantage, vantage)
        |> stamp_provenance(source)

      attrs =
        @envelope
        |> Enum.reduce(%{}, fn key, acc -> put_unless_nil(acc, key, get(observation, key)) end)
        |> Map.put(:detail, detail)

      build(kind, attrs)
    end
  end

  def normalize(_observation), do: {:error, :malformed_observation}

  @doc """
  TAP hook: normalizes an observation captured on the sandbox's
  TAP device. `:source` may be omitted; if present it must be
  `:tap`, else `{:error, {:source_mismatch, :tap, given}}`.
  """
  @spec from_tap(term()) :: {:ok, event()} | {:error, term()}
  def from_tap(observation), do: normalize_as(:tap, observation)

  @doc """
  Proxy hook: normalizes an observation reported by the egress
  proxy. `:source` may be omitted; if present it must be `:proxy`.
  """
  @spec from_proxy(term()) :: {:ok, event()} | {:error, term()}
  def from_proxy(observation), do: normalize_as(:proxy, observation)

  @doc """
  Host eBPF hook: normalizes an observation shaped like one a
  host-side eBPF agent would emit. `:source` may be omitted; if
  present it must be `:host_ebpf`.

  UNPROVEN: no eBPF agent exists on this VM
  (`host_ebpf_available?/0` is `false`), so this hook has only
  ever seen hand-built maps. It loads nothing. Explicit
  `vantage: :host_process` is required; omitted vantage fails
  closed and a `:firecracker_guest` vantage is rejected with
  `{:error, :host_ebpf_blind_inside_microvm}`. Results carry the
  unverified provenance marker described in `normalize/1`.
  """
  @spec from_host_ebpf(term()) :: {:ok, event()} | {:error, term()}
  def from_host_ebpf(observation), do: normalize_as(:host_ebpf, observation)

  @doc """
  Artifact hook: normalizes an observation produced by artifact
  verification (for example an unsigned or tampered module found
  after the run). `:source` may be omitted; if present it must be
  `:artifact`.
  """
  @spec from_artifact(term()) :: {:ok, event()} | {:error, term()}
  def from_artifact(observation), do: normalize_as(:artifact, observation)

  @doc "The telemetry sources `normalize/1` accepts."
  @spec sources() :: [source()]
  def sources, do: @sources

  @doc """
  The sources that can observe a workload at `vantage`.

  For `:firecracker_guest` that is TAP, proxy and artifact only —
  host eBPF is blind there. For `:host_process` host eBPF is
  listed as a source in principle; it is still unproven on this
  VM (`host_ebpf_available?/0`).
  """
  @spec observable_sources(vantage()) :: [source()] | {:error, term()}
  def observable_sources(:firecracker_guest), do: @guest_sources
  def observable_sources(:host_process), do: @sources
  def observable_sources(other), do: {:error, {:unknown_vantage, other}}

  @doc """
  The microVM blindness note, as data.

  Events from inside a Firecracker guest are NOT observable via
  host eBPF: the guest runs its own kernel, so its syscalls,
  process tree and namespaces never hit the host kernel's hooks.
  The host sees the VMM process and nothing inside it. Guest
  telemetry therefore comes from the TAP device, the egress
  proxy, and artifact verification only.
  """
  @spec microvm_blindness() :: %{
          vantage: :firecracker_guest,
          host_ebpf_observable: false,
          observable_sources: [source()],
          note: String.t()
        }
  def microvm_blindness do
    %{
      vantage: :firecracker_guest,
      host_ebpf_observable: false,
      observable_sources: @guest_sources,
      note:
        "Events from inside a Firecracker guest are not observable via host eBPF: " <>
          "the guest runs its own kernel and the host sees only the VMM process. " <>
          "Guest telemetry comes from TAP, proxy and artifact sources only."
    }
  end

  # ---------------------------------------------------------------
  # Host eBPF status
  # ---------------------------------------------------------------

  @doc """
  Whether host eBPF observation is available. Always `false`.

  This VM has no eBPF tooling (no Tetragon, no bpftool, no loader)
  and no `/dev/kvm`; host eBPF observation is unproven and not
  installed here. This function is a constant: it does NOT probe
  the kernel, read `/sys`, shell out, or attempt to load anything.
  It must be changed by hand, with proof, on a host where an eBPF
  agent is actually installed and exercised.
  """
  @spec host_ebpf_available?() :: false
  def host_ebpf_available?, do: false

  @doc "Why `host_ebpf_available?/0` is `false`, as data for reports."
  @spec host_ebpf_status() :: %{available: false, status: atom(), reason: String.t()}
  def host_ebpf_status do
    %{
      available: false,
      status: :unproven_not_installed,
      reason:
        "No eBPF tooling and no /dev/kvm on this VM; host eBPF observation is " <>
          "unproven and not installed. Nothing is probed or loaded."
    }
  end

  # ---------------------------------------------------------------
  # Thresholds and alerts
  # ---------------------------------------------------------------

  @doc """
  Builds a `Threshold`.

  `attrs` is a map or keyword list with `:kind` (one of
  `kinds/0`), `:count` and `:window_seconds` (positive integers),
  optional `:level` (defaults to the kind's default severity) and
  optional `:tenant` (`:any`, the default, or a tenant id).
  Returns `{:error, reason}` on invalid input; never raises.
  """
  @spec threshold(attrs()) :: {:ok, Threshold.t()} | {:error, term()}
  def threshold(attrs) do
    with {:ok, attrs} <- to_map(attrs),
         {:ok, kind} <- enum_field(attrs, :kind, @kind_names, :unknown_kind),
         {:ok, count} <- pos_integer(attrs, :count),
         {:ok, window} <- pos_integer(attrs, :window_seconds),
         {:ok, level} <- severity(kind, attrs, :level),
         {:ok, tenant} <- threshold_tenant(attrs) do
      {:ok,
       %Threshold{kind: kind, count: count, window_seconds: window, level: level, tenant: tenant}}
    end
  end

  @doc """
  The default thresholds, as a plain list — pass it (or an edited
  copy) to `evaluate/3`. Nothing reads it implicitly.

    * escape-matrix attempt: 1 in 60s → `:critical`
    * egress attempt: 5 in 60s → `:warn`
    * policy deny: 3 in 300s → `:warn`
    * timeout kill: 3 in 300s → `:info`, 10 in 300s → `:warn`

  UNTUNED PLACEHOLDERS: these numbers were never tuned against
  real traffic and must not ship as production alerting policy.
  Note single egress probes (including `:metadata`) and single
  tampered/unsigned `:policy_deny` events do NOT fire under
  these defaults (5-in-60s and 3-in-300s respectively); only a
  single escape-matrix attempt fires immediately.
  """
  @spec default_thresholds() :: [Threshold.t()]
  def default_thresholds do
    [
      %Threshold{kind: :escape_matrix_attempt, count: 1, window_seconds: 60, level: :critical},
      %Threshold{kind: :egress_attempt, count: 5, window_seconds: 60, level: :warn},
      %Threshold{kind: :policy_deny, count: 3, window_seconds: 300, level: :warn},
      %Threshold{kind: :timeout_kill, count: 3, window_seconds: 300, level: :info},
      %Threshold{kind: :timeout_kill, count: 10, window_seconds: 300, level: :warn}
    ]
  end

  @doc """
  Returns the alerts that fire for `events` under `thresholds`,
  as seen at `now`.

  Pure: no clock is read and no state is kept. For every tenant
  that appears in `events` and every threshold that applies to
  it, events of the threshold's kind with a timestamp in the
  half-open window `(now - window_seconds, now]` are counted; the
  alert fires when the count reaches the threshold's `count`.
  Events stamped after `now` are not counted.

  Tenants are counted separately — one tenant's events never
  contribute to another's alert. A threshold with a specific
  `tenant` replaces the `:any` thresholds of the same kind for
  that tenant only. Every firing threshold yields its own alert
  (two levels of the same kind can both fire). The result is
  ordered by tenant, kind (in `kinds/0` order), then descending
  level.

  Duplicate deliveries are deduplicated by `{tenant, id}`
  (first occurrence wins) before counting, so at-least-once
  telemetry retries cannot double-count; identical duplicate
  thresholds are also collapsed. Improper lists are rejected.
  Event ids must therefore be unique across kinds and sources
  per tenant, or a later event can be shadowed by an earlier
  same-id event of another kind.

  Stateless: nothing is retained between calls, so a caller
  must evaluate at least once per shortest threshold window
  (60s with the defaults) or events can age out of every window
  unevaluated and never alert.

  Returns `{:error, reason}` if `events` contains a non-event,
  `thresholds` a non-threshold, or `now` is not a valid
  `DateTime` (a hand-built malformed `%DateTime{}` is rejected,
  never raised on).
  """
  @spec evaluate([event()], [Threshold.t()], DateTime.t()) ::
          {:ok, [Alert.t()]} | {:error, term()}
  def evaluate(events, thresholds, %DateTime{} = now)
      when is_list(events) and is_list(thresholds) do
    cond do
      List.improper?(events) or List.improper?(thresholds) ->
        {:error, :invalid_arguments}

      not valid_datetime?(now) ->
        {:error, {:invalid_field, :now}}

      true ->
        evaluate_valid(events, thresholds, now)
    end
  end

  def evaluate(events, thresholds, _now) when is_list(events) and is_list(thresholds),
    do: {:error, {:invalid_field, :now}}

  def evaluate(_events, _thresholds, _now), do: {:error, :invalid_arguments}

  defp evaluate_valid(events, thresholds, now) do
    with :ok <- all_valid(events, &event?/1, :invalid_event),
         :ok <- all_valid(thresholds, &threshold?/1, :invalid_threshold) do
      events = Enum.uniq_by(events, &{&1.tenant, &1.id})
      thresholds = Enum.uniq(thresholds)
      tenants = events |> Enum.map(& &1.tenant) |> Enum.uniq()

      alerts =
        for tenant <- tenants,
            threshold <- applicable(thresholds, tenant),
            count = count_in_window(events, tenant, threshold, now),
            count >= threshold.count do
          %Alert{
            kind: threshold.kind,
            tenant: tenant,
            count: count,
            window_seconds: threshold.window_seconds,
            threshold: threshold.count,
            level: threshold.level
          }
        end

      {:ok, Enum.sort_by(alerts, &alert_order/1)}
    end
  end

  # ---------------------------------------------------------------
  # Tetragon shape
  # ---------------------------------------------------------------

  @doc """
  Renders an event as a map SHAPED LIKE a Tetragon
  `process_kprobe`-style event with Kubernetes-style
  process metadata. No `process_exec` type is ever emitted.

  SCHEMA/SHAPE ONLY. No Tetragon binary is invoked, no eBPF
  program is loaded, and the output has never been checked
  against a real Tetragon stream. The map carries
  `"synthetic" => true` so it cannot be mistaken for one.

  Fields (all string keys, JSON-encodable):

    * `"event_type"` — `"process_kprobe"` (egress, escape matrix),
      `"process_exit"` (timeout kill), `"policy_deny"` (policy
      deny — a synthetic non-exec type: no process executed);
    * `"timestamp"` — ISO 8601;
    * `"node_name"` — from `opts[:node_name]`, default `"unknown"`;
    * `"process"` — `"exec_id"` (Base64 of `node_name:event id`),
      `"pid"`, `"binary"`, `"arguments"`, `"parent"` (taken from
      the event's detail when present, else `nil`) and `"pod"`
      (`"namespace"` = tenant, `"name"` = task id);
    * `"policy_name"` — `opts[:policy_name]`, default
      `"sandbox-observe-<kind>"`;
    * `"action"` — `"KPROBE_ACTION_POST"` on kprobe-shaped
      events only (observe and report, never enforce), `nil`
      on non-kprobe types.

  Returns `{:error, :invalid_event}` for anything that is not a
  valid event struct, `{:error, :invalid_opts}` when `opts` is
  not a keyword list. Invalid-UTF-8/blank `node_name` or
  `policy_name` opts fall back to defaults so output stays
  JSON-encodable. Never raises.
  """
  @spec to_tetragon(event(), keyword()) ::
          map() | {:error, :invalid_event | :invalid_opts}
  def to_tetragon(event, opts \\ [])

  def to_tetragon(%mod{} = event, opts) when mod in @event_modules and is_list(opts) do
    cond do
      not event?(event) ->
        {:error, :invalid_event}

      List.improper?(opts) or not Keyword.keyword?(opts) ->
        {:error, :invalid_opts}

      true ->
        node_name = string_opt(opts, :node_name, "unknown")
        kind = event.kind

        %{
          "event_type" => Map.fetch!(@tetragon_event_type, kind),
          "timestamp" => DateTime.to_iso8601(event.timestamp),
          "node_name" => node_name,
          "process" =>
            event.detail
            |> process_fields()
            |> Map.put("exec_id", Base.encode64(node_name <> ":" <> event.id))
            |> Map.put("parent", parent_fields(get(event.detail, :parent)))
            |> Map.put("pod", %{"namespace" => event.tenant, "name" => event.task_id}),
          "policy_name" => string_opt(opts, :policy_name, "sandbox-observe-#{kind}"),
          "action" =>
            if(Map.fetch!(@tetragon_event_type, kind) == "process_kprobe",
              do: "KPROBE_ACTION_POST"
            ),
          "synthetic" => true
        }
    end
  end

  def to_tetragon(%mod{} = event, _opts) when mod in @event_modules do
    if event?(event), do: {:error, :invalid_opts}, else: {:error, :invalid_event}
  end

  def to_tetragon(_event, _opts), do: {:error, :invalid_event}

  # ---------------------------------------------------------------
  # JSON
  # ---------------------------------------------------------------

  @doc """
  Renders an event or an alert as a JSON-encodable map with string
  keys and only JSON-native values.

  Atoms become strings, timestamps ISO 8601 strings; detail is
  converted recursively, and any value JSON cannot carry (tuples,
  pids, non-UTF-8 binaries, foreign structs) is rendered with
  `inspect/1` rather than failing. The same input always yields
  the same map.

  A hand-built malformed `%Alert{}` returns
  `{:error, :invalid_alert}`; a malformed event returns
  `{:error, :invalid_event}`. Never raises.
  """
  @spec to_json_map(event() | Alert.t()) ::
          map() | {:error, :invalid_event | :invalid_alert}
  def to_json_map(%Alert{} = alert) do
    if alert?(alert) do
      %{
        "kind" => Atom.to_string(alert.kind),
        "tenant" => alert.tenant,
        "count" => alert.count,
        "window_seconds" => alert.window_seconds,
        "threshold" => alert.threshold,
        "level" => Atom.to_string(alert.level)
      }
    else
      {:error, :invalid_alert}
    end
  end

  def to_json_map(%mod{} = event) when mod in @event_modules do
    if event?(event) do
      %{
        "id" => event.id,
        "tenant" => event.tenant,
        "task_id" => event.task_id,
        "timestamp" => DateTime.to_iso8601(event.timestamp),
        "kind" => Atom.to_string(event.kind),
        "detail" => jsonable(event.detail),
        "severity" => Atom.to_string(event.severity)
      }
    else
      {:error, :invalid_event}
    end
  end

  def to_json_map(_other), do: {:error, :invalid_event}

  @doc """
  Encodes an event or an alert as a JSON string via Jason, with
  object keys sorted at every level so the bytes are stable for
  the same input. Returns `{:error, reason}` instead of raising.
  """
  @spec to_json(event() | Alert.t()) :: {:ok, String.t()} | {:error, term()}
  def to_json(event_or_alert) do
    case to_json_map(event_or_alert) do
      {:error, reason} -> {:error, reason}
      map -> map |> ordered() |> Jason.encode()
    end
  end

  # ---------------------------------------------------------------
  # Construction internals
  # ---------------------------------------------------------------

  defp build(kind, attrs) do
    with {:ok, attrs} <- to_map(attrs),
         {:ok, id} <- required_string(attrs, :id),
         {:ok, tenant} <- required_string(attrs, :tenant),
         {:ok, task_id} <- task_id(attrs),
         {:ok, timestamp} <- timestamp(attrs),
         {:ok, detail} <- detail(kind, attrs),
         :ok <- check_provenance(detail),
         {:ok, severity} <- severity(kind, attrs, :severity) do
      {:ok,
       struct(Map.fetch!(@kinds, kind),
         id: id,
         tenant: tenant,
         task_id: task_id,
         timestamp: timestamp,
         detail: detail,
         severity: severity
       )}
    end
  end

  defp to_map(attrs) when is_map(attrs) and not is_struct(attrs), do: {:ok, attrs}

  defp to_map(attrs) when is_list(attrs) do
    if not List.improper?(attrs) and Keyword.keyword?(attrs),
      do: {:ok, Map.new(attrs)},
      else: {:error, :invalid_attrs}
  end

  defp to_map(_attrs), do: {:error, :invalid_attrs}

  # Atom key first, then its string form; nil counts as absent.
  defp get(map, key) when is_map(map) do
    case Map.get(map, key) do
      nil -> Map.get(map, Atom.to_string(key))
      value -> value
    end
  end

  defp get(_not_a_map, _key), do: nil

  defp drop_keys(map, keys), do: Map.drop(map, keys ++ Enum.map(keys, &Atom.to_string/1))

  defp put_unless_nil(map, _key, nil), do: map
  defp put_unless_nil(map, key, value), do: Map.put(map, key, value)

  defp required_string(attrs, key) do
    case get(attrs, key) do
      nil -> {:error, {:missing_field, key}}
      value -> non_empty_string(value, key)
    end
  end

  defp non_empty_string(value, key) when is_binary(value) do
    if String.valid?(value) and String.trim(value) != "",
      do: {:ok, value},
      else: {:error, {:invalid_field, key}}
  end

  defp non_empty_string(_value, key), do: {:error, {:invalid_field, key}}

  # Explicit nil matching: `task_id: false` is invalid input, not
  # an absent field that silently falls back to `mandate_id`.
  defp task_id(attrs) do
    case get(attrs, :task_id) do
      nil ->
        case get(attrs, :mandate_id) do
          nil -> {:error, {:missing_field, :task_id}}
          value -> non_empty_string(value, :task_id)
        end

      value ->
        non_empty_string(value, :task_id)
    end
  end

  defp timestamp(attrs) do
    case get(attrs, :timestamp) do
      nil ->
        {:error, {:missing_field, :timestamp}}

      %DateTime{} = dt ->
        if valid_datetime?(dt),
          do: {:ok, dt},
          else: {:error, {:invalid_field, :timestamp}}

      iso when is_binary(iso) ->
        case DateTime.from_iso8601(iso) do
          {:ok, dt, _offset} ->
            if valid_datetime?(dt),
              do: {:ok, dt},
              else: {:error, {:invalid_field, :timestamp}}

          {:error, _reason} ->
            {:error, {:invalid_field, :timestamp}}
        end

      _other ->
        {:error, {:invalid_field, :timestamp}}
    end
  end

  defp severity(kind, attrs, key) do
    case get(attrs, key) do
      nil -> {:ok, Map.fetch!(@default_severity, kind)}
      value -> parse_enum(value, @severities, {:invalid_field, key})
    end
  end

  defp detail(kind, attrs) do
    case {get(attrs, :detail), kind} do
      {nil, :timeout_kill} ->
        timeout_detail(%{})

      {nil, _kind} ->
        {:error, {:missing_field, :detail}}

      {detail, :timeout_kill} when is_map(detail) and not is_struct(detail) ->
        timeout_detail(detail)

      {detail, kind} when is_map(detail) and not is_struct(detail) ->
        enum_detail(kind, detail)

      {_other, _kind} ->
        {:error, {:invalid_field, :detail}}
    end
  end

  defp enum_detail(kind, detail) do
    {key, allowed} = Map.fetch!(@detail_enum, kind)

    case get(detail, key) do
      nil ->
        {:error, {:missing_detail, key}}

      value ->
        with {:ok, parsed} <- parse_enum(value, allowed, {:invalid_detail, key}) do
          {:ok, detail |> drop_keys([key]) |> Map.put(key, parsed)}
        end
    end
  end

  defp timeout_detail(detail) do
    with {:ok, timeout_ms} <- detail_integer(detail, :timeout_ms, 1000, 1),
         {:ok, killed} <- detail_integer(detail, :descendants_killed, 0, 0) do
      {:ok,
       detail
       |> drop_keys([:timeout_ms, :descendants_killed])
       |> Map.put(:timeout_ms, timeout_ms)
       |> Map.put(:descendants_killed, killed)}
    end
  end

  defp detail_integer(detail, key, default, min) do
    case get(detail, key) do
      nil -> {:ok, default}
      value when is_integer(value) and value >= min -> {:ok, value}
      _other -> {:error, {:invalid_detail, key}}
    end
  end

  # Atoms are matched against the allowed list; strings are looked
  # up by name. No atom is ever created from input.
  defp parse_enum(value, allowed, error) when is_atom(value) do
    if value in allowed, do: {:ok, value}, else: {:error, error}
  end

  defp parse_enum(value, allowed, error) when is_binary(value) do
    case Enum.find(allowed, &(Atom.to_string(&1) == value)) do
      nil -> {:error, error}
      atom -> {:ok, atom}
    end
  end

  defp parse_enum(_value, _allowed, error), do: {:error, error}

  defp enum_field(map, key, allowed, unknown_tag) do
    case get(map, key) do
      nil -> {:error, {:missing_field, key}}
      value -> parse_enum(value, allowed, {unknown_tag, value})
    end
  end

  # ---------------------------------------------------------------
  # Normalization internals
  # ---------------------------------------------------------------

  defp normalize_as(source, observation)
       when is_map(observation) and not is_struct(observation) do
    # Duplicate source representations reject here too: the nil
    # branch below drops both keys before normalize/1's conflict
    # guard could see them (both-nil pair included).
    if Map.has_key?(observation, :source) and Map.has_key?(observation, "source") do
      {:error, :conflicting_provenance_keys}
    else
      normalize_as_checked(source, observation)
    end
  end

  defp normalize_as(_source, _observation), do: {:error, :malformed_observation}

  defp normalize_as_checked(source, observation) do
    case get(observation, :source) do
      nil ->
        observation |> drop_keys([:source]) |> Map.put(:source, source) |> normalize()

      given ->
        if given == source or given == Atom.to_string(source),
          do: normalize(observation),
          else: {:error, {:source_mismatch, source, given}}
    end
  end

  defp vantage(observation) do
    case get(observation, :vantage) do
      nil -> {:ok, nil}
      value -> parse_enum(value, @vantages, {:unknown_vantage, value})
    end
  end

  defp check_observable(:host_ebpf, :host_process), do: :ok

  defp check_observable(:host_ebpf, :firecracker_guest),
    do: {:error, :host_ebpf_blind_inside_microvm}

  # Fail closed: omitted/unknown vantage cannot prove the workload
  # was not inside a microVM guest.
  defp check_observable(:host_ebpf, _vantage),
    do: {:error, :host_ebpf_requires_host_process_vantage}

  defp check_observable(_source, _vantage), do: :ok

  defp stamp_provenance(detail, :host_ebpf) do
    detail
    |> Map.put(:ebpf_verified, false)
    |> Map.put(:synthetic, true)
    |> Map.put(:provenance, :unverified_host_ebpf_claim)
  end

  defp stamp_provenance(detail, _source), do: detail

  # Drop folded keys whose atom/string name collides with an
  # explicit-detail key, so explicit detail wins deterministically
  # regardless of key type and no colliding pair reaches JSON.
  defp drop_colliding(folded, explicit) do
    names = MapSet.new(Map.keys(explicit), &key_name/1)
    Map.reject(folded, fn {key, _value} -> MapSet.member?(names, key_name(key)) end)
  end

  defp key_name(key) when is_atom(key), do: Atom.to_string(key)
  defp key_name(key) when is_binary(key), do: key
  defp key_name(key), do: inspect(key)

  # A claim of host-eBPF origin is only accepted with this
  # module's unverified marker and a host-process vantage. A
  # claim of verified eBPF is always rejected: none is proven.
  @reserved_detail_keys [:source, :vantage, :ebpf_verified, :synthetic, :provenance]

  # Normalization resolves envelope fields atom-key-first and then
  # drops both representations, so an atom+string duplicate pair
  # would silently discard the string claim — e.g. vantage
  # :host_process beside "vantage" => "firecracker_guest", or
  # source :tap beside "source" => "host_ebpf" (which would also
  # evade the host-eBPF provenance stamp). Reject any duplicate
  # representation of an envelope or reserved key before resolving
  # or removing anything, even when the values agree: ambiguity
  # about provenance fails closed, never resolves by precedence.
  defp check_envelope_conflicts(observation) do
    keys = Enum.uniq([:detail | @envelope] ++ @reserved_detail_keys)

    cond do
      case_variant_key?(observation, keys) ->
        {:error, :conflicting_provenance_keys}

      true ->
        case Enum.find(keys, fn key ->
               Map.has_key?(observation, key) and
                 Map.has_key?(observation, Atom.to_string(key))
             end) do
          nil -> :ok
          key when key in @reserved_detail_keys -> {:error, :conflicting_provenance_keys}
          key -> {:error, {:conflicting_envelope_keys, key}}
        end
    end
  end

  # A case-variant key ("Vantage", :Source) is neither the atom
  # nor the string form, so it would fold into detail and export
  # as a second, unchecked provenance claim. Reject outright.
  defp case_variant_key?(map, keys) do
    names = MapSet.new(keys, &Atom.to_string/1)

    Enum.any?(Map.keys(map), fn
      key when is_atom(key) ->
        name = Atom.to_string(key)
        name not in names and String.downcase(name) in names

      key when is_binary(key) ->
        key not in names and String.downcase(key) in names

      _key ->
        false
    end)
  end

  # Reserved keys inside explicit detail are dropped and replaced
  # by envelope/stamp values during normalization. That must not
  # silently erase a contradictory claim: detail source/vantage
  # disagreeing with the envelope (e.g. detail vantage
  # :firecracker_guest under envelope :host_process, which would
  # skip the microVM-blindness guard) rejects. Marker keys
  # (ebpf_verified/synthetic/provenance) remain stamp-overwritten
  # as documented; agreeing source/vantage are dropped harmlessly.
  defp check_detail_provenance(explicit, source, vantage) do
    cond do
      case_variant_key?(explicit, @reserved_detail_keys) ->
        {:error, :conflicting_provenance_keys}

      Enum.any?(@reserved_detail_keys, fn key ->
        Map.has_key?(explicit, key) and Map.has_key?(explicit, Atom.to_string(key))
      end) ->
        {:error, :conflicting_provenance_keys}

      detail_disagrees?(explicit, :source, source) ->
        {:error, :conflicting_provenance_keys}

      detail_disagrees?(explicit, :vantage, vantage) ->
        {:error, :conflicting_provenance_keys}

      true ->
        :ok
    end
  end

  defp detail_disagrees?(explicit, key, envelope_value) do
    case get(explicit, key) do
      nil -> false
      value -> normalize_claim(value) != envelope_value
    end
  end

  # Claim values compare case-insensitively for strings, so
  # "HOST_EBPF" / "Firecracker_Guest" cannot slip past as a
  # different, unchecked claim. No atom is created from input:
  # comparison is against known names only.
  defp normalize_claim(value) when is_atom(value) and not is_nil(value) do
    downcased = value |> Atom.to_string() |> String.trim() |> String.downcase()

    Enum.find(
      @sources ++ @vantages ++ [:unverified_host_ebpf_claim],
      value,
      &(Atom.to_string(&1) == downcased)
    )
  end

  defp normalize_claim(value) when is_binary(value) do
    downcased = value |> String.trim() |> String.downcase()

    Enum.find(
      @sources ++ @vantages ++ [:unverified_host_ebpf_claim],
      value,
      &(Atom.to_string(&1) == downcased)
    )
  end

  defp normalize_claim(value), do: value

  defp check_provenance(detail) do
    cond do
      # Atom+string duplicates of a reserved key can make
      # validation (get/2: nil falls back to string) and JSON
      # export (atom wins) disagree — e.g. exported null markers
      # on a host-eBPF claim. Reject any duplicate representation,
      # and any case-variant reserved key.
      case_variant_key?(detail, @reserved_detail_keys) ->
        {:error, :conflicting_provenance_keys}

      Enum.any?(@reserved_detail_keys, fn key ->
        Map.has_key?(detail, key) and Map.has_key?(detail, Atom.to_string(key))
      end) ->
        {:error, :conflicting_provenance_keys}

      # Any ebpf_verified other than literal false is a verified
      # claim (true, "true", 1, ...): none is proven.
      present?(detail, :ebpf_verified) and get(detail, :ebpf_verified) != false ->
        {:error, :unverified_host_ebpf_claim}

      present?(detail, :synthetic) and not is_boolean(get(detail, :synthetic)) ->
        {:error, :conflicting_provenance_keys}

      normalize_claim(get(detail, :source)) == :host_ebpf and
          not marked_host_ebpf?(detail) ->
        {:error, :unmarked_host_ebpf_claim}

      true ->
        :ok
    end
  end

  defp present?(map, key),
    do: Map.has_key?(map, key) or Map.has_key?(map, Atom.to_string(key))

  defp marked_host_ebpf?(detail) do
    get(detail, :ebpf_verified) == false and get(detail, :synthetic) == true and
      normalize_claim(get(detail, :provenance)) == :unverified_host_ebpf_claim and
      normalize_claim(get(detail, :vantage)) == :host_process
  end

  defp explicit_detail(observation) do
    case get(observation, :detail) do
      nil -> {:ok, %{}}
      detail when is_map(detail) and not is_struct(detail) -> {:ok, detail}
      _other -> {:error, {:invalid_field, :detail}}
    end
  end

  # ---------------------------------------------------------------
  # Threshold internals
  # ---------------------------------------------------------------

  defp pos_integer(attrs, key) do
    case get(attrs, key) do
      nil -> {:error, {:missing_field, key}}
      value when is_integer(value) and value > 0 -> {:ok, value}
      _other -> {:error, {:invalid_field, key}}
    end
  end

  defp threshold_tenant(attrs) do
    case get(attrs, :tenant) do
      nil -> {:ok, :any}
      :any -> {:ok, :any}
      value -> non_empty_string(value, :tenant)
    end
  end

  # reduce_while, not Enum.find: a nil element is invalid input,
  # not "nothing found".
  defp all_valid(items, valid?, tag) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      if valid?.(item), do: {:cont, :ok}, else: {:halt, {:error, {tag, item}}}
    end)
  end

  # A struct can be built by hand, bypassing the constructor, so
  # the fields evaluation relies on are rechecked here.
  defp event?(%mod{} = event) when mod in @event_modules do
    has_keys?(event, [:id, :tenant, :task_id, :timestamp, :kind, :detail, :severity]) and
      Map.get(@kinds, event.kind) == mod and valid_string?(event.id) and
      valid_string?(event.tenant) and valid_string?(event.task_id) and
      valid_datetime?(event.timestamp) and is_map(event.detail) and
      not is_struct(event.detail) and event.severity in @severities and
      valid_detail?(event.kind, event.detail) and
      check_provenance(event.detail) == :ok
  end

  defp event?(_other), do: false

  # Hand-built structs may have fields deleted (Map.delete/2);
  # dot access would raise KeyError, so check keys first.
  defp has_keys?(struct, keys), do: Enum.all?(keys, &Map.has_key?(struct, &1))

  defp valid_string?(value),
    do: is_binary(value) and String.valid?(value) and String.trim(value) != ""

  defp valid_detail?(:timeout_kill, detail) do
    pos_or_absent?(get(detail, :timeout_ms)) and
      nonneg_or_absent?(get(detail, :descendants_killed))
  end

  defp valid_detail?(kind, detail) do
    {key, allowed} = Map.fetch!(@detail_enum, kind)
    get(detail, key) in allowed
  end

  defp pos_or_absent?(nil), do: true
  defp pos_or_absent?(value), do: is_integer(value) and value > 0
  defp nonneg_or_absent?(nil), do: true
  defp nonneg_or_absent?(value), do: is_integer(value) and value >= 0

  defp alert?(%Alert{} = alert) do
    has_keys?(alert, [:kind, :tenant, :count, :window_seconds, :threshold, :level]) and
      alert.kind in @kind_names and alert.level in @severities and
      valid_string?(alert.tenant) and is_integer(alert.count) and alert.count > 0 and
      is_integer(alert.window_seconds) and alert.window_seconds > 0 and
      is_integer(alert.threshold) and alert.threshold > 0 and
      alert.count >= alert.threshold
  end

  defp alert?(_other), do: false

  # A %DateTime{} can be hand-built with out-of-range fields,
  # bypassing constructors; DateTime.diff/to_iso8601 then raise.
  # Validate every field (and convertibility) instead.
  defp valid_datetime?(%DateTime{} = dt) do
    with true <- is_integer(dt.year) and dt.year in 0..9999,
         true <- is_integer(dt.month) and dt.month in 1..12,
         true <- is_integer(dt.day) and :calendar.valid_date(dt.year, dt.month, dt.day),
         true <- is_integer(dt.hour) and dt.hour in 0..23,
         true <- is_integer(dt.minute) and dt.minute in 0..59,
         true <- is_integer(dt.second) and dt.second in 0..59,
         {us, precision} <- dt.microsecond,
         true <- is_integer(us) and us in 0..999_999,
         true <- is_integer(precision) and precision in 0..6,
         true <- valid_string?(dt.time_zone),
         true <- valid_string?(dt.zone_abbr),
         true <- is_integer(dt.utc_offset) and abs(dt.utc_offset) <= 86_400,
         true <- is_integer(dt.std_offset) and abs(dt.std_offset) <= 86_400 do
      _ = DateTime.to_iso8601(dt)
      _ = DateTime.to_unix(dt, :microsecond)
      true
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  defp valid_datetime?(_other), do: false

  defp threshold?(%Threshold{kind: kind, count: count, window_seconds: window} = threshold)
       when kind in @kind_names and is_integer(count) and count > 0 and is_integer(window) and
              window > 0 do
    has_keys?(threshold, [:kind, :count, :window_seconds, :level, :tenant]) and
      threshold.level in @severities and
      (threshold.tenant == :any or valid_string?(threshold.tenant))
  end

  defp threshold?(_other), do: false

  defp applicable(thresholds, tenant) do
    Enum.filter(thresholds, fn threshold ->
      case threshold.tenant do
        ^tenant ->
          true

        :any ->
          not Enum.any?(thresholds, &(&1.tenant == tenant and &1.kind == threshold.kind))

        _other_tenant ->
          false
      end
    end)
  end

  defp count_in_window(events, tenant, threshold, now) do
    Enum.count(events, fn event ->
      age_us = DateTime.diff(now, event.timestamp, :microsecond)

      event.tenant == tenant and event.kind == threshold.kind and age_us >= 0 and
        age_us < threshold.window_seconds * 1_000_000
    end)
  end

  defp alert_order(%Alert{} = alert) do
    {alert.tenant, Enum.find_index(@kind_names, &(&1 == alert.kind)),
     -Enum.find_index(@severities, &(&1 == alert.level)), alert.window_seconds, alert.threshold}
  end

  # ---------------------------------------------------------------
  # Tetragon / JSON internals
  # ---------------------------------------------------------------

  defp string_opt(opts, key, default) do
    case Keyword.get(opts, key) do
      value -> if valid_string?(value), do: value, else: default
    end
  end

  defp process_fields(detail) do
    %{
      "pid" => integer_or_nil(get(detail, :pid)),
      "binary" => string_or_nil(get(detail, :binary)),
      "arguments" => arguments(get(detail, :arguments))
    }
  end

  defp parent_fields(parent) when is_map(parent) and not is_struct(parent) do
    parent |> process_fields() |> Map.put("exec_id", string_or_nil(get(parent, :exec_id)))
  end

  defp parent_fields(_none), do: nil

  defp integer_or_nil(value) when is_integer(value), do: value
  defp integer_or_nil(_value), do: nil

  defp string_or_nil(value) when is_binary(value) do
    if String.valid?(value), do: value, else: inspect(value)
  end

  defp string_or_nil(_value), do: nil

  defp arguments(value) when is_binary(value), do: string_or_nil(value)

  defp arguments(value) when is_list(value) do
    if not List.improper?(value) and
         Enum.all?(value, &(is_binary(&1) and String.valid?(&1))),
       do: Enum.join(value, " "),
       else: nil
  end

  defp arguments(_value), do: nil

  defp jsonable(value) when is_boolean(value) or is_nil(value) or is_number(value), do: value
  defp jsonable(value) when is_atom(value), do: Atom.to_string(value)

  defp jsonable(value) when is_binary(value) do
    if String.valid?(value), do: value, else: inspect(value)
  end

  defp jsonable(%DateTime{} = value) do
    if valid_datetime?(value), do: DateTime.to_iso8601(value), else: inspect(value)
  end

  defp jsonable(value) when is_struct(value), do: inspect(value)

  # Sort so atom/string key collisions resolve deterministically
  # (atom key wins, matching get/2 precedence).
  defp jsonable(value) when is_map(value) do
    value
    |> Enum.sort_by(fn {k, _v} -> {json_key(k), if(is_atom(k), do: 1, else: 0)} end)
    |> Map.new(fn {k, v} -> {json_key(k), jsonable(v)} end)
  end

  defp jsonable(value) when is_list(value) do
    if List.improper?(value), do: inspect(value), else: Enum.map(value, &jsonable/1)
  end

  defp jsonable(value), do: inspect(value)

  defp json_key(key) when is_atom(key), do: Atom.to_string(key)

  defp json_key(key) when is_binary(key) do
    if String.valid?(key), do: key, else: inspect(key)
  end

  defp json_key(key), do: inspect(key)

  defp ordered(map) when is_map(map) do
    map
    |> Enum.sort_by(fn {key, _value} -> key end)
    |> Enum.map(fn {key, value} -> {key, ordered(value)} end)
    |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value
end
