# VSM NODE FOUNDATION — SKETCH (Registry + DynamicSupervisor + %Node.Config{})

**Status: SKETCH FOR THE RECORD — step 1 of Jay's build order, filed before code.**
Ruled by Jay 2026-12-04 (~00:33–01:28 CT): the Child S4 workload class is **SDLC nodes — one node per sandbox repo**; build foundation-first (1 → 2 → Many); the supervision unit is parameterized as a **generic node** (`node_id`, `parent_id`, `workload`, `policy`), never hardcoded "Child S4"; all dynamic processes addressed via `{:via, Registry, {Cybernetic.VSM.Registry, {node_id, role}}}` — no dynamically generated atoms. Executed under Jay's 2026-12-03 delegation to this chat.

**Companion documents.** `docs/CHILD-SYSTEM-4-SPEC.md` (the dormant function spec — its §5 gate and §7 boundaries are reconciled in §7–§8 below, not silently overridden); Q-46's embeds-3-4-5 ruling (untouched — see §9).

---

## 1. What already exists (verified against main `6c148d5`, 2026-12-04)

Jay's premise checks out: the foundation is mostly built. `Cybernetic.VSM.Recursive.Supervisor` (booted `:permanent` in `Cybernetic.Application`) already starts, in order:

1. an Elixir `Registry` (unique keys) — named `Cybernetic.VSM.Recursive.Registry`;
2. a `DynamicSupervisor` — `Cybernetic.VSM.Recursive.DynamicSup`;
3. `Recursive.Lifecycle` — the out-of-tree registrar (spawn ceiling, directory in the `:vsm_children` ETS table, termination protocol).

And already provides:

- **Via addressing, exactly the ordered shape:** `Recursive.Supervisor.via(child_id, role)` → `{:via, Registry, {registry, {child_id, role}}}`, roles `:root | :s3 | :s5`. Child ids are strings; no atom generation anywhere on this path.
- **The spawner:** `spawn_child(spec, limits)` — builds a grant `%{purpose (required), policies, limits}`, gates it through `ChildS5.validate_grant/1` and `Lifecycle.admit_spawn/0` (live-ceiling 10), starts a `ChildVSM` under the DynamicSupervisor (`restart: :temporary`), registers it with Lifecycle.
- **The per-child tree:** `ChildVSM` (Supervisor, `:one_for_all`) → `ChildS5` (validates the grant at init; holds the envelope; decides amendments) → `ChildS3` (subtree measurement, violation ladder + gate, and the sole admission valve `admit/2` — work is a 0-arity function, started on the child's `Task.Supervisor` only after S5 authorization + gate/rate/occupancy checks) → unnamed `Task.Supervisor` (operational capacity).
- **The vertical seams:** `scale_child/2` (amendment → ChildS5 decides → `ChildS3.set_bounds/2` pushes in-force bounds), `kill_child/2` (causes `:operator_kill | :policy_directive` only, settled by Lifecycle), audit-log recording of outcomes, per-child metrics read back through the registry.

**What does not exist yet** (the actual step-1 deltas): a caller-supplied node identity (today `child_id` is server-generated: `"vsm_child_#{unique_integer}"`); a config struct (today the grant is an ad-hoc map); a workload process inside the child (today the child's S1 capacity is a bare Task.Supervisor — nothing runs a work loop); a ChildS4 (spec-unmet, by design, until now); per-node AMQP routing prefixes and BeliefSet namespaces (children today use neither); an SDLC workload of any kind.

## 2. The two deliberate renames (flagged, not silent)

1. **Registry name:** `Cybernetic.VSM.Recursive.Registry` → **`Cybernetic.VSM.Registry`** (Jay's specified name). The registry stops being recursion-specific and becomes the node registry. Contained change: the name lives in one module attribute (`Recursive.Supervisor.@registry_name`) plus one string in the phantom-reference bar test. It is an atom naming a process; nothing persists across boots.
2. **Module generalization:** `Cybernetic.VSM.Recursive.Supervisor` gains the node-facing API as `Cybernetic.VSM.Node.Supervisor` (a new module delegating to / wrapping the existing machinery in step 1; a full rename of the Recursive.* family is *not* in step 1's scope — the Q-46 modules keep their names and their record).

## 3. `%Cybernetic.VSM.Node.Config{}` — the supervision unit, parameterized

```elixir
defmodule Cybernetic.VSM.Node.Config do
  @moduledoc """
  The parameterized supervision unit for a spawned node.

  A node is any viable unit the DynamicSupervisor hosts: today an
  SDLC node (one per sandbox repo); tomorrow any workload class.
  Nothing in this struct names a workload — `workload` is a module
  implementing `Cybernetic.VSM.Node.Workload`, so the tree is
  meta-recursion-ready: a node whose parent is another node is
  expressed by `parent_id` alone.
  """

  @enforce_keys [:node_id, :parent_id, :workload, :purpose]
  defstruct [
    :node_id,          # caller-supplied, stable, e.g. "sdlc/recastroom-studio"
    :parent_id,        # "root" for parent-level nodes; a node_id for sub-nodes
    :workload,         # module implementing Cybernetic.VSM.Node.Workload
    :purpose,          # grant purpose binding (required by ChildS5.validate_grant/1)
    policies: [],      # parent policy ids bound to the node (the grant's policies)
    amqp_prefix: nil,  # routing-key infix, e.g. "sdlc.recastroom" -> vsm.s1.sdlc.recastroom.*
    belief_namespace: nil, # BeliefSet key namespace, e.g. "sdlc:recastroom-studio"
    s3_budgets: %{},   # merged over the spawner defaults: workers / rate_limit / memory_mb
    target: %{},       # workload target, credentials BY REFERENCE ONLY (see below)
    governor_check_interval_ms: 5_000
  ]

  @type t :: %__MODULE__{
          node_id: String.t(),
          parent_id: String.t(),
          workload: module(),
          purpose: String.t(),
          policies: [String.t()],
          amqp_prefix: String.t() | nil,
          belief_namespace: String.t() | nil,
          s3_budgets: %{
            optional(:workers) => pos_integer(),
            optional(:rate_limit) => pos_integer(),
            optional(:memory_mb) => pos_integer()
          },
          target: map(),
          governor_check_interval_ms: pos_integer()
        }
end
```

**SDLC instance of the struct** (step 2's node):

```elixir
%Cybernetic.VSM.Node.Config{
  node_id: "sdlc/recastroom-studio",
  parent_id: "root",
  workload: Cybernetic.Workloads.SDLC,
  purpose: "sdlc:recastroom-studio",
  policies: ["sdlc-sandbox-only", "zero-spend"],
  amqp_prefix: "sdlc.recastroom",
  belief_namespace: "sdlc:recastroom-studio",
  s3_budgets: %{workers: 4, rate_limit: 20, memory_mb: 256},
  target: %{
    repo: "jmanhype/recastroom-studio",        # sandbox repo the node works
    credential_ref: :github_jmanhype           # a REFERENCE (vault/connector id) —
  }                                            # the secret itself never enters a
end                                            # struct, a grant, or the audit log
```

Rules the struct enforces by construction:

- **`node_id` is caller-supplied and becomes the child_id** — `generate_child_id/0` is retired on the node path; identity is stable across restarts, which the registry keys and the audit record both rely on.
- **Credentials are references, never values.** `target.credential_ref` names where the secret lives (Secure Vault / connector); the workload resolves it at use time. (Standing rule: key values never in structs, chat, or memory.)
- **The grant is a translation, not a new authority:** `purpose ← config.purpose`, `policies ← config.policies`, `limits ← defaults ⊕ config.s3_budgets` — the existing `ChildS5.validate_grant/1` + `Lifecycle.admit_spawn/0` gates run unchanged.

## 4. Supervision tree

```
Cybernetic.Supervisor (existing root, :one_for_one)
└── Cybernetic.VSM.Node.Supervisor            # step 1: node-facing facade over
    │                                         # Recursive.Supervisor's machinery
    ├── Cybernetic.VSM.Registry               # {Registry, keys: :unique} — STARTED FIRST
    ├── Cybernetic.VSM.Recursive.DynamicSup   # {DynamicSupervisor, :one_for_one}
    ├── Cybernetic.VSM.Recursive.Lifecycle    # registrar: ceiling, directory, termination
    │
    └── (per node, under the DynamicSupervisor, restart: :temporary)
        Cybernetic.VSM.Recursive.ChildVSM     # :one_for_all — the node as a unit
        ├── ChildS5        via(node_id, :s5)        # grant validation, envelope, amendments
        ├── ChildS3        via(node_id, :s3)        # measurement, gate, THE admission valve
        ├── ChildS4        via(node_id, :s4)        # STEP 2 — the spec's scan+model+forecast
        ├── Workload       via(node_id, :workload)  # STEP 2 — the SDLC work loop (S1 proper)
        └── Task.Supervisor (unnamed)               # operational capacity, reached via root
```

Addressing, per Jay's order — one function, every dynamic process:

```elixir
@spec via(String.t(), atom()) :: {:via, Registry, {Cybernetic.VSM.Registry, {String.t(), atom()}}}
def via(node_id, role), do: {:via, Registry, {Cybernetic.VSM.Registry, {node_id, role}}}
# roles: :root | :s5 | :s3 | :s4 | :workload   (fixed atoms, never generated)
```

Spawn flow (step 1's `spawn_node/1`):

```elixir
@spec spawn_node(Node.Config.t()) ::
        {:ok, pid(), String.t()} | {:error, :grant_refused, term()} | {:error, :max_children_reached}
def spawn_node(%Node.Config{} = config) do
  grant = %{
    purpose: config.purpose,
    policies: config.policies,
    limits: Map.merge(@default_quotas, config.s3_budgets)
  }

  with :ok <- ChildS5.validate_grant(grant),
       :ok <- Lifecycle.admit_spawn() do
    spec = %{
      id: config.node_id,
      start: {ChildVSM, :start_link, [[name: via(config.node_id, :root),
                                       child_id: config.node_id,
                                       grant: grant,
                                       config: config]]},
      restart: :temporary,
      type: :supervisor
    }

    case DynamicSupervisor.start_child(DynamicSup, spec) do
      {:ok, pid} -> Lifecycle.register(config.node_id, pid, grant.purpose); {:ok, pid, config.node_id}
      {:error, _} = error -> Lifecycle.release(); error
    end
  end
end
```

(This is the existing `spawn_child/2` body with `spec/limits` replaced by the Config and the id taken from it — deliberately the smallest honest delta. `spawn_child/2` remains as the legacy facade during migration.)

## 5. The workload behaviour and the SDLC loop (step 2's contract, sketched now)

```elixir
defmodule Cybernetic.VSM.Node.Workload do
  @moduledoc "What a node's S1 actually does. Implemented per workload class."
  @callback init(Node.Config.t()) :: {:ok, state :: term()}
  @callback handle_trigger(trigger :: term(), state :: term()) ::
              {:admit, work :: (-> term())} | {:ignore, state :: term()}
end
```

The workload process owns no authority: every unit of work enters the node through `ChildS3.admit/2` (S5 authorization → gate/rate/occupancy → task). The SDLC loop Jay named maps onto existing parts:

| Loop stage | Mechanism (all existing unless marked) |
|---|---|
| **Trigger** | Workload polls/subscribes its target: repo events (issues, PRs, CI state) under `config.target`, published on the node's AMQP prefix `vsm.s1.<amqp_prefix>.*` |
| **Goldrush** | `Cybernetic.Goldrush.Engine` + `Core.Goldrush.Pipeline` — pattern-match the trigger stream (dedup, correlation, rule match) before anything is admitted |
| **Child S4** | **NEW (step 2, per the filed spec):** scans the node's E1 feed (§8), holds niche + self model (pull-only reads of ChildS3's measurements), and its forecast feeds the per-cycle settlement |
| **Plan Board** | `Cybernetic.Capabilities.PlanBoard` — `request_plan/3`, contributions, `finalize_plan/1`: the node's work plan is a board artifact, inspectable by the parent |
| **S1** | The admitted work functions themselves, running on the node's Task.Supervisor under ChildS3's valve |

**The §4 settlement, wired:** once per work-cycle, ChildS3 settles the node's forward admission trajectory (bounds posture for the next cycle) with ChildS4's forecast as an input — S3 decides, S4 informs; envelope-exceeding settlements route to ChildS5's existing amendment channel; every forecast receives a recorded settlement (the spec's homeostat-liveness bar).

## 6. Isolation contract (what step 3 must prove, stated now)

| Concern | Per-node isolation mechanism |
|---|---|
| Process identity | Registry keys `{node_id, role}` — siblings share no names |
| Budgets | ChildS3 bounds come from the node's own grant; the violation ladder and gate are per-ChildS3 state — Repo A's exhaustion closes Repo A's gate only |
| Messaging | Routing keys prefixed by `config.amqp_prefix`; a node binds only its own prefix |
| Beliefs | `BeliefSet` is a singleton today (keyed by belief id, no namespace parameter) — the namespace is therefore a **key convention**: every belief a node writes carries id `"<belief_namespace>:<key>"`. Conservative by design: no second CRDT process is invented |
| Credentials | Per-node `credential_ref`; a node can only resolve its own target's reference |
| Failure | ChildVSM is `:temporary` under the DynamicSupervisor and `:one_for_all` internally — a node's death neither restarts nor blocks a sibling; Lifecycle's directory row is removed on every death path |
| Escalation | Each node's signals reach the parent attributed by `node_id`: audit-log entries, telemetry, ChildS3's 4th-violation self-stop request, and (step 2+) amendment proposals through the node's own ChildS5 — the existing vertical fabric, per §7 below |

## 7. Reconciliation (a) — §7's "no spawning role" vs step 4's meta-recursion

The filed spec §7: *no spawning role — nothing gives System 4 the creation of new units; spawning stays on the parent path.* Jay's step 4: *Parent S4 proposes spawn_child / retire_child against the same DynamicSupervisor.* These reconcile exactly, and the sketch holds the line:

- Parent S4 **proposes**; it never calls `DynamicSupervisor.start_child/3`, `spawn_node/1`, or `Lifecycle` directly. A proposal is a recorded artifact (audit-log entry + Plan Board item) carrying `{action: :spawn | :retire, config | node_id, rationale}`.
- **Settlement is the existing parent path:** a spawn proposal is executed only by the spawner, through `ChildS5.validate_grant/1` + `Lifecycle.admit_spawn/0`, under parent S5's policy authority — the same gates a human-issued spawn passes. A retire proposal settles as a `kill_child/2` with cause `:policy_directive` (parent S5's approval is what makes it a policy directive; S4's proposal alone settles nothing).
- ChildS4 has **no** proposal channel at all — step 4 concerns Parent S4 only. §7's other boundary is likewise untouched: **no S4-to-S4 channel in either direction, and no upward delivery of child forecasts** — step 3's "escalations arrive at Parent S4" means the node's *work-level* signals (budget exhaustion, gate closure, amendment requests) arriving attributed by node_id through the fabric above, never the child's forecast or model.

## 8. Reconciliation (b) — §5 gate assessment for the SDLC-node class

Filed against the class Jay named (SDLC nodes, one per sandbox repo):

- **Leg 1 — real work flows, with recorded outcomes:** closes **by construction at step 2's proof** — the node's work is real repo work (issues/PRs/CI on a sandbox repo), and outcomes are recorded by the existing machinery (audit log, Plan Board artifacts, per-node metrics). Until step 2 lands, this leg is *ordered*, not yet *held* — the assessment does not pre-claim it.
- **Leg 2 — an E1 feed actually arrives.** Sources named here for Jay's confirmation, per spec §2's two content classes:
  - *(a) demand outlook for the work class:* the target repo's own work queue — open issues, open PRs, and CI status on `config.target.repo`, read on the per-work-cycle cadence (GitHub, via the node's credential reference). It arrives or it doesn't — checkable in the audit record.
  - *(b) envelope-class economics:* the provider quota/balance headroom trend behind the node's credential reference (the same envelope ChildS3 meters), sampled per cycle.
  Parent policy is **not** an E1 source (spec §2) — it reaches the node only as its envelope.
- **Leg 3 — a consumer exists:** the §4 settlement (§5 above) is wired into the SDLC node's cycle at step 2 — ChildS3's per-cycle admission settlement takes ChildS4's forecast as input from the node's first cycle. Closes at step 2 with leg 1.

**Gate record:** the spec §5 makes passing the gate file a build request for Jay's ruling and authorizes nothing by itself. Jay's 2026-12-04 ruling — naming this class and ordering this build order — *is* that ruling for the SDLC class. The gate is therefore recorded as: **legs 1 + 3 close at step 2's end-to-end proof; leg 2's sources are named above and stand confirmed unless Jay amends them; construction proceeds under his ruling, with the spec's §6 proving bar (calibration log, homeostat liveness, refusal symmetry, kill test, no-aggregation invariant) as step 2's acceptance criteria.**

## 9. What this sketch does not change

- Q-46's embeds-3-4-5 scope ruling (no embedded S1/S2; the unit *is* the operation) — the generic-node parameterization expresses parentage (`parent_id`) but grants no node an internal S2 and reopens nothing.
- The Q-46 modules, their ledger, and their tests — step 1 wraps, it does not rewrite.
- SPEC-UNMET's retirement: that happens only when the step-2 build passes the §6 proving bar — not at this sketch, and not at the gate filing.

## 10. Build order (Jay's, restated as the working queue)

1. **Spawner & config struct** — `Cybernetic.VSM.Registry` rename, `%Node.Config{}`, `Node.Supervisor.spawn_node/1`, tests (spawn 1 → inspect → retire).
2. **One SDLC node end-to-end** — ChildS4 (spec §§2–4) + the SDLC workload; Trigger → Goldrush → Child S4 → Plan Board → S1 on one sandbox repo; §6 proving bar.
3. **Two siblings** — second repo; prove budget/noise isolation and clean dual escalation.
4. **Meta-recursion, last** — Parent S4 proposals (§7 above) against the same DynamicSupervisor; a node spawning sub-nodes (`parent_id` ≠ "root") only after this lands.
