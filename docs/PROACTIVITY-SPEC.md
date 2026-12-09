# FLEET PROACTIVITY — FUNCTIONAL SPEC

**Status: RATIFIED 2026-12-09 (Jay, tap-option ruling) as amended:
OQ-2 resolved NO — CI-failure intake cut before ratification.** The
spec is ratified but NOT BUILT and NOT QUEUED. The Standing Fleet as
shipped still runs exactly as `fleet.yml` runs today: a 6-hour cron
(`0 */6 * * *`) plus `workflow_dispatch`, timer-driven passes,
hint-block intake, human-only promotion. Nothing in this document
describes proposed behavior as if it were current; current-state
statements are marked as such and were read from
`jmanhype/cybernetic-amcp` at main `beba9487` (`.github/workflows/fleet.yml`,
fleet config env) and from the grounding read on 2026-12-09.

**Ratification record.** Ratified by Jay on 2026-12-09 (tap-option
ruling: "Ratify, but cut the CI-failure intake (OQ-2)"). The single
amendment: the CI-failure intake class (§3.5 as drafted), standing
Rule `ci-failure-triage`, and the `senderless_ci` sender value were
removed before ratification, and exclusion E5 was made absolute (no
bot-originated or senderless candidacy, no exceptions). OQ-2 is
recorded RESOLVED in §12; OQ-1 and OQ-4 are explicitly deferred to
build time. Phase 0's proving bar (§11) is thereby met.

**What this spec is.** The design for making the Standing Fleet take
things as they come — event-driven intake under standing rules Jay
authors in advance — instead of only discovering work on the 6-hour
cadence. It is modeled on the mechanisms of DeepSeek's
dsh-superagent-prototype where those mechanisms survive Jay's ratified
rules, and it departs from dsh, by name, where they do not.

**Source of truth and provenance.** The grounding document is
`PROACTIVITY-READ-2026-12-09.md` (the "Read"), which read dsh docs 000,
001, 002, 003, 005, 007, 008 in full and compared them line-by-line
against Jay's authorization discipline (`~/AGENTS.md`, ratified by Jay
2026-10-31, itself derived from the dsh-superagent benchmark). This spec
follows the Read's 12-section outline (§4 of the Read), carries its ten
deltas (D1–D10; D6 cut at ratification — see the Ratification record),
and encodes its five conflicts (C1–C5) as hard
exclusions or tightened adaptations exactly as the Read rules them.
Where this spec must invent beyond the Read, the invention is labelled
**[elaboration]** and never dressed as fidelity to dsh or to Jay. Jay's
rulings are labelled **[Jay]**. Form and discipline follow the ratified
model of `PEDRAM-ROUTE-SPEC.md`: every element names its decision-maker,
its input feed, its enforcing seam, and its proving bar — or is
explicitly labelled a design choice.

**Design discipline.** Three separations hold throughout, inherited from
the Pedram-route constitution and untouched by anything here:

- **Decision** (who may originate and admit work) is what this spec
  changes.
- **Verification** (whether a produced artifact is what it claims to be)
  is not decision, and is not changed (§10, §11).
- **Promotion** (turning a verified patch into a pull request, and any
  merge) is Jay's alone, and is not changed (§1.3, exclusion E2).

---

## 1. Purpose and non-goals

### 1.1 Purpose

Today the fleet is batch-reactive. Work filed one minute after a run
starts waits up to six hours to be seen; a CI failure on a producing
repo's default branch is visible only as a red workflow in a list Jay
must check himself; the fleet's own verdict step can fail a run that Jay
learns about only from a GitHub notification email. The purpose of this
spec is to give the fleet **event-driven intake with pre-authorized
scope**: GitHub events on the fleet's repos become Triggers (§2) the
moment they occur; each Trigger is gated, assessed, and given a recorded
disposition (§4); work is admitted only where a standing rule Jay wrote
(§6) and an accept mode Jay set (§5) jointly allow it; and everything
the fleet would do beyond its already-granted autonomy is recorded for
Jay's batch review before it is ever done (§5.2). The 6-hour cron is not
removed; it is demoted to backstop (§3.4).

The attention contract is dsh's, and it is adopted verbatim in intent:
*take as little of Jay's attention as possible, and give as much value
as possible.* The fleet speaks when Jay must act or can use a result
(§9); it is quiet otherwise; its records are complete regardless of how
quiet its surface is (§9.4).

### 1.2 Non-goals

- **Not a new autonomy grant.** This spec grants nothing. Every category
  of event-driven behavior enters in observe mode (§5) and goes live
  only per-category on Jay's ruling at batch review (§11). Ratifying
  this spec authorizes building the intake machinery in observe mode;
  it does not authorize any category to act on an event.
- **Not a second fleet.** Event intake rides the existing Standing
  Fleet: same image, same nodes, same envelopes, same audit record,
  same verdict step. No parallel runner, no parallel record, no
  parallel dedupe store (§3.3).
- **Not a local agent.** Nothing here moves execution off GitHub
  Actions or onto any machine of Jay's (see E1).
- **Not a change to fleet composition.** Which repositories have nodes
  remains Jay's configuration decision, exactly as today
  (`SDLC_FLEET_REPOS`). This spec governs how existing nodes receive
  work, not which nodes exist.
- **Not a metering build.** §7.3 names the unmetered-token limit and
  binds the rollout to the enforceable proxy; building token metering
  is a separate spec if Jay ever wants one (OQ-4).

### 1.3 Hard exclusions (the C-rulings, encoded)

The Read found five conflicts between dsh's mechanisms and Jay's
ratified rules. They are encoded here as exclusions and tightened
adaptations. They are not defaults that configuration can relax: any
change to an exclusion is a new behavior that re-enters the observe →
auto ladder at observe, with its own batch review, per §5.3.

- **E1 — No executor-as-operator execution (C1).** dsh Executor Sessions
  run commands without approval as the operator's OS user, and dsh's own
  documentation concedes its blocked-command wrappers are "not a
  security boundary." **Excluded.** Fleet execution stays inside the
  GitHub Actions sandbox, in the shipped image, under the workflow's
  existing read-only token scopes (`contents: read`, `issues: read`,
  `pull-requests: read` — unchanged by this spec). No event path may
  cause commands to run as Jay's OS user on any machine, and no intake
  mechanism may bypass the runtime approval system. Jay's posture here
  is strictly stronger than the benchmark's; it is not traded away.
- **E2 — No auto-merge, ever; no auto-PR (C2).** dsh's default delivery
  instructions permit enabling auto-merge for a ticket's own PR under
  200 changed lines with approvals present. **Excluded, without a size
  threshold and without an exception path in this spec.** Promotion is
  human-only **[Jay — Pedram-route constitution, verification machinery
  untouched]**: the fleet's deliverable remains patch + evidence; a
  human — in practice Jay — opens every pull request and performs every
  merge. This exclusion is constitutional, not configurational: it is
  not a category that can go live under §11.
- **E3 — Resume requires revalidation, for every basis (C3, tightened).**
  dsh delivers subscription fan-out with no sender check, lets any
  person's message on a thread resume an ended ticket with no new
  evaluation, and passes explicit-basis revalidation unconditionally.
  **Not adopted.** In the fleet, any event- or message-driven resumption
  of producing-kind work revalidates the envelope, the enabling rule,
  and the remaining attempt budget before work resumes — for explicit,
  inferred, and admission-basis mandates alike (§8). No fan-out delivery
  creates authority; context-only signals lend none.
- **E4 — Non-Jay senders are locked to ignore (C4).** dsh's admission
  table can be configured so an unlisted person addressing the agent
  manufactures an *explicit* request. **Locked at the safe default:**
  the sole originating sender for fleet intake is Jay (`jmanhype`).
  Every other sender — human, bot, or app — is `ignore` at the gate
  (§4.1), and their events are recorded as filtered dispositions, never
  as candidates. Changing any admission cell is a ladder re-entry
  (§5.3), not a configuration edit.
- **E5 — No bot-originated or senderless candidacy (C5).** Bots on a
  list originating inferred candidates that auto mode could accept
  unattended conflicts with Jay's single-principal model. **Excluded,
  absolutely:** no bot-originated or senderless Trigger is admissible,
  with no exceptions. Jay is the sole originator of work, full stop.
  Dependabot and every other bot-originated signal are `ignore` at
  the gate.

---

## 2. Definitions

Terms are mapped onto existing fleet vocabulary wherever the fleet
already has the concept; new terms are labelled **[elaboration]**.

- **Trigger.** One immutable GitHub event as received by the fleet: an
  issue opened/edited/reopened, or a pull request
  opened/edited/reopened. The Trigger is the unit of audit and
  idempotence (§3.2). Maps to dsh's Trigger; the fleet today has no
  equivalent — its unit is the feed *item* on a pass.
- **Item.** The fleet's existing unit of work: a feed entry derived from
  an issue or pull request, carrying its hint block (if any) and its
  SeenSet version. A Trigger *concerns* exactly one Item; an Item may be
  concerned by many Triggers over its life.
- **Disposition** **[elaboration]**. The recorded outcome of intake for
  one Trigger. Exactly one disposition is written per Trigger, from this
  closed set:
  - `accepted` — admitted to work under §5 in a live (`auto`) category;
  - `would_accept` — positively assessed in an `observe` or `off`
    category; recorded, not acted on (§5.2);
  - `ignored_filtered` — stopped at the gate, with a named filter reason
    (sender, repo not in fleet config, out-of-scope event type,
    self-originated event);
  - `deferred_to_backstop` — gate-passing but not assessed in this run
    (e.g. envelope headroom exhausted); the cron backstop will re-offer
    the Item through the normal pass;
  - `duplicate` — the Trigger's identity (§3.2) matches an Item version
    already seen; no new work, no new attempt;
  - `unavailable` — assessment could not complete (§10.1); bounded
    retry, then dead-letter visibility.
  Every disposition is written to the audit record (§4.3). There is no
  silent drop anywhere in intake.
- **Rule.** A named, versioned standing instruction authored by Jay
  (§6) describing a kind of proactive work: its trigger scope, allowed
  kinds, envelope caps, and communication requirement. A producing-kind
  accept requires at least one matching Rule; the matched Rule is
  recorded on the Item's mandate record.
- **Category.** One (repo × work-kind) pair — e.g.
  (`recastroom-studio` × `coder`). Accept modes (§5.1) are set per
  Category. Categories are the unit of go-live rulings (§11): there is
  no fleet-wide go-live.
- **Accept mode.** `off` · `observe` · `auto`, per Category, defined in
  §5.1. `observe` is the default for every Category, including Categories
  created later.
- **Mandate record.** What an accept carries with it, per Jay's mandate
  discipline **[Jay]**: the scope (repo, Item, scope paths), the
  strength (`explicit` for Jay-filed hinted items; `inferred` for
  rule-matched event intake), the source (the Trigger identity), the
  matched Rule and its version, the accept mode in force, and the
  envelope grant under which work proceeds. Recorded in the audit record
  at acceptance; wider scope means a new Item version and a new mandate
  record, never an edited one.
- **Backstop.** The existing 6-hour cron pass, retained unchanged in its
  current authority (§3.4).
- **Digest.** The single "needs Jay" surface defined in §9. The Digest
  is an attention surface, not a record; the audit record is the record
  (§9.4).

---

## 3. Event sources and trigger identity (D1, D2)

**Decision-maker:** the workflow definition Jay ratifies (which events
exist at all) and, per Trigger, the deterministic gate (§4.1).
**Input feed:** GitHub events on the fleet's configured repos.
**Enforcing seam:** `.github/workflows/fleet.yml` trigger block plus the
intake stage of the fleet pass.
**Proving bar:** §11, Phase 1.

### 3.1 Event triggers on the Standing Fleet workflow (D1)

`fleet.yml` gains two event triggers alongside the existing schedule
and `workflow_dispatch`:

- `issues` — opened, edited, reopened (the edit version matters: an
  edited hint block is a new Item version, §3.2);
- `pull_request` — opened, edited, reopened.

An event-triggered run is **item-scoped**: it performs intake (§4) for
the Trigger that woke it, and — in a live Category only — the work that
Trigger admits. It is not a full fleet pass. Full passes remain the
cron's and `workflow_dispatch`'s shape, unchanged. This scoping is what
keeps event volume from multiplying full-pass cost: one event, one
Item, one disposition.

The workflow's job permissions are **unchanged** (`contents: read`,
`issues: read`, `pull-requests: read`). Event intake needs no write
scope, because the deliverable remains patch + evidence inside the run
artifact (E2). The continuity carry (actions/cache restore/save of the
fleet-priv directory) applies to event runs exactly as to cron runs, so
the SeenSet, envelopes, and audit sequence an event run restores are the
same ones the last run of any kind saved — one continuous record across
both paths, graded by the same verdict step (§10.2).

### 3.2 Trigger identity and dedupe — the SeenSet is the only mechanism (D2)

A Trigger's identity key is:

```
fleet:v1:{repo}:{issues|pull_request}:{number}:{version}
```

where `version` is the source's `updated_at` for issue/PR events —
the exact version the SeenSet already keys on — and, where no
`updated_at` exists, the SHA-256 content hash of the canonical event
payload, again exactly the SeenSet's existing fallback.

Dedupe is **reconciled with the SeenSet, not duplicated beside it**:
the SeenSet (versioned seen/attempted set, persisted through the Step 5
beliefs seam, attempt cap 3 → `:s1_item_dead_lettered`, redrive on new
version) remains the single authority on whether an Item version has
been seen, attempted, or dead-lettered. The event path consults and
marks the SeenSet through the same seam the pass path uses. Accepting a
Trigger twice — once by event, once by backstop, in either order, or
twice by redelivered event — creates one Item version, one attempt
count, one mandate record. A Trigger whose version the SeenSet already
holds receives disposition `duplicate` and consumes no attempt.

### 3.3 Self-originated and out-of-scope events

Events caused by the fleet's own token (the fleet opens no PRs and
comments on nothing today; if that ever changes, the rule stands) are
`ignored_filtered` with reason `self_originated`. Events for repos not
in `SDLC_FLEET_REPOS` cannot occur — the workflow lives in
cybernetic-amcp and its event triggers fire for that repo only; events
concerning the *other* fleet repos reach the fleet through the
polling paths the gate defines, and any event whose
repo is outside fleet config is `ignored_filtered` with reason
`repo_not_in_fleet`. **[elaboration — the cross-repo event delivery
mechanics (repository webhook vs. scheduled discovery) are an
implementation choice for the build step; this spec fixes the intake
semantics, not the transport, and the transport choice may not widen
the gate.]**

### 3.4 The backstop

The 6-hour cron and `workflow_dispatch` are retained with their current
authority untouched: existing granted autonomies (Jay-filed hinted items
on producing repos, triage on this repo, tool acquisition on the sandbox
node only) keep their current scope and are **not** ledger cases and
**not** re-entered into observe by this spec **[Jay — AGENTS.md: existing
granted autonomies keep their current scope]**. The backstop is also
the redrive path for `deferred_to_backstop` and `unavailable`
dispositions (§10.1). What the backstop may never do is admit work
under a Category whose event-path accept mode is `off` on the strength
of an event it did not receive — the paths share the SeenSet and the
envelope, not each other's authority.

---

## 4. Intake: gate, assessment, dispositions (D3)

**Decision-maker:** the deterministic gate (no model), then the
assessment (model-assisted, rule-bounded).
**Input feed:** Triggers (§3).
**Enforcing seam:** the intake stage, before any workload admission;
ChildS3's valve remains the admission seam for accepted work, unchanged.
**Proving bar:** §11, Phase 1.

### 4.1 The gate (deterministic, fail-closed)

The gate runs first and is not a model. A Trigger passes the gate only
if **all** of the following hold:

1. **Sender.** The event's originating sender is Jay (`jmanhype`).
   All other senders are `ignored_filtered` (`sender_not_jay`) per E4.
2. **Repo.** The repo is in fleet config; producing kinds additionally
   require the repo to be in the producing subset (current state:
   sandbox and recastroom-studio producing; cybernetic-amcp triage
   only; tool acquisition sandbox only — all unchanged).
3. **Pre-authorization present.** For producing kinds, a complete
   `<!-- s1-proof -->` hint block (kind, scope paths, acceptance) —
   the fleet's existing static pre-authorization. No hint → triage
   only, exactly as today.
4. **SeenSet state.** The Item version is not dead-lettered and has
   attempts remaining (§3.2).
5. **Envelope headroom.** The node's envelope admits the kind, and the
   budget gate of §7.3 is not closed for the Category.

Gate failure is a disposition, not an error: `ignored_filtered` (cases
1–2), `deferred_to_backstop` (case 5, when headroom may return), or the
existing dead-letter path (case 4). Case 3 does not filter the Trigger;
it caps its kind at triage before assessment.

### 4.2 The assessment

Gate-passing Triggers are assessed against **every enabled Rule exactly
once** (dsh's invariant, adopted). The assessment judges, per Rule:
does this Trigger match the Rule's scope, and is the Item, as hinted
and scoped, work the Rule covers? A producing-kind accept requires ≥1
matching Rule. An Item whose hint block is complete and whose Category
is `auto` may be accepted on its hint pre-authorization with no Rule
match — that is the existing granted autonomy arriving by a new road,
and the mandate record says so (`matched_rule: none — hint
pre-authorization`). Assessment failure (timeout, provider error,
malformed output) is disposition `unavailable` (§10.1), never a silent
ignore and never a default accept.

### 4.3 Every Trigger gets a disposition — recorded

Each Trigger writes two audit records **[elaboration — new record
types, in the existing audit record's shape]**:

- `:fleet_trigger_received` — Trigger identity (§3.2), event type,
  sender, repo, Item reference, run id;
- `:fleet_trigger_disposition` — the disposition (§2), the filter reason
  or matched Rule(s) with versions, the Category and its accept mode,
  the strength, and — for `accepted` — the mandate record reference.

The audit record thereby answers, for event intake as it already does
for passes: what arrived, what was decided, under whose authority, and
what happened next. Filtered Triggers are in the record with their
reasons. The current behavior — recording only offered Items — is
superseded for the event path by this section.

---

## 5. Accept modes and the observe → auto ladder (D4)

**Decision-maker:** Jay, exclusively, at batch review (§11).
**Input feed:** fleet config (the mode table) and the would-act ledger.
**Enforcing seam:** intake (§4.2) reads the mode before any admission;
ChildS3's valve admits only `accepted` Items.
**Proving bar:** §11, Phases 1–3.

### 5.1 Modes, per Category, default observe

Accept mode is a setting per Category (repo × kind), stored in fleet
config alongside the existing `SDLC_FLEET_*` lists
**[elaboration — storage form is the build's choice; the semantics here
are normative]**:

- `off` — inferred (rule-matched) candidates are not assessed; Triggers
  receive `ignored_filtered` (`category_off`). Explicit Jay-filed hinted
  items still arrive via the backstop under their existing autonomy —
  `off` governs the event path's *inferred* intake, not Jay's own
  filings.
- `observe` — **the default for every Category.** Inferred candidates
  are assessed; a positive assessment is recorded as disposition
  `would_accept` and a would-act (§5.2). Nothing is accepted on the
  event path in observe mode.
- `auto` — a positive assessment accepts, within envelope, caps, and
  the budget gate. A Category enters `auto` only by Jay's per-Category
  ruling at batch review (§11), and only after the budget gate (§7.3)
  is implemented and proven for that Category.

Mode changes are Policy changes: versioned, recorded in the audit
record (`:fleet_accept_mode_changed` with Category, old/new mode, and
the ruling reference), and **prospective** — a mode change neither
admits a previously recorded `would_accept` retroactively nor revokes a
mandate already accepted (see §5.4 for the halt case, which is not a
mode change).

### 5.2 Would-acts go to Jay's existing ledger — no new store

An observe-mode `would_accept` writes an entry to Jay's **existing**
would-act ledger, `~/workspace/would-act-ledger.md`, in its existing
format — When · Chat (recorded as `Standing Fleet (event intake)`) ·
Would act (repo, Item, kind, matched Rule, Trigger identity) · Mandate
it would rest on (strength `inferred`, Rule id + version, envelope
reference) · Status `recorded`. The ledger entry and the audit
`:fleet_trigger_disposition` record cross-reference each other (Trigger
identity in the ledger entry; ledger entry number in the disposition
record once assigned). The fleet spec creates **no second would-act
record**: dsh records would-accepts in its Decision history; Jay's
system already has the ledger, and the Read rules the fleet must route
into it (Read §2, row 2).

Because event runs are item-scoped and the ledger lives outside the
repo, the would-act write is an **effect after the run**: the run's
artifact carries the `would_accept` dispositions, and the existing
main-chat / Chief-of-Staff flow that already maintains the ledger
transcribes them — the same hand that writes every other chat's
entries. **[elaboration — the transcription hand is a build choice;
the normative points are: one ledger, existing format, cross-referenced,
no parallel store.]**

### 5.3 The ladder, cited

The ladder is Jay's, ratified 2026-10-31 and recorded in `~/AGENTS.md`:

> Any NEW or EXPANDED proactive/autonomous behavior starts in observe
> mode — record "would act" decisions without acting, Jay reviews a
> batch, then it may go live. Existing granted autonomies keep their
> current scope; any widening re-enters the ladder at observe.

Event-driven intake is a new behavior; every Category therefore starts
at observe (§5.1), however routine the same work is on the backstop.
Widening — a new repo, a new kind in a repo, a new Rule, a relaxed
admission cell (E4) — re-enters at
observe for the widened scope only. Only Jay withdraws a mandate and
only Jay moves a Category to `auto`; neither the fleet, nor a Rule, nor
a mode table edit by any other hand does.

### 5.4 Mode changes vs. halts

Two different acts must not be conflated (Read §2, row 13):

- **Tightening a mode** (`auto` → `observe`/`off`, disabling a Rule)
  is prospective: in-flight accepted work finishes under its mandate
  record; no new event admissions occur under the tightened terms.
- **A stop** (§9.3) is a halt: it withdraws in-flight work's authority
  to proceed to its next spend/send/submit step, across every stream.
  A mode edit is never a substitute for a stop, and a stop is never
  recorded as a mode edit.

---

## 6. Standing rules: format, versioning, matched-rule recording (D5)

**Decision-maker:** Jay authors and amends Rules; the assessment (§4.2)
matches them; ChildS5's envelope bounds them.
**Input feed:** the in-repo Rules file (below).
**Enforcing seam:** intake assessment; a Rule can narrow the envelope
for its Items, never widen it past the envelope or §7's caps.
**Proving bar:** §11, Phase 1 (format + recording), Phase 2 (first live
Rule).

### 6.1 Format

Rules live in the repo, under version control, in one file the build
names (proposed: `docs/FLEET-PROACTIVITY-RULES.md` with a machine-read
block per Rule, or a config file of the same content — the build
chooses the syntax; the fields are normative). Each Rule carries:

| Field | Content |
|---|---|
| `id` | Stable kebab-case id (e.g. `hinted-issue-intake`); never reused |
| `version` | Integer, incremented on any semantic change |
| `trigger_scope` | Event types and repos it matches (subset of §3.1) |
| `sender` | `jay` — no other value is expressible |
| `allowed_kinds` | Subset of `[:triage, :reviewer, :tester, :coder]` |
| `repo_scope` | Repos it applies to (subset of fleet config) |
| `caps` | Optional narrowings of turns / wall-clock / files per Item |
| `communication` | `silent` · `digest` · `immediate` (§9.2) — the Rule's voice |
| `statement` | One paragraph in Jay's words: what this Rule is for |

A Rule whose `repo_scope` or `allowed_kinds` exceeds the node's
envelope is not an error at match time — it is **inert**: the envelope
wins, the assessment records `rule_outside_envelope`, and the Rule
never admits what the envelope forbids. Rules attenuate; they do not
mint authority. **[elaboration, in the subdivision spirit of the
Pedram route: no level mints budget, and no Rule mints scope.]**

### 6.2 Versioning

The Rules file's effective version is `rules_version` (a field in the
file) plus the git SHA it shipped in. A semantic change to any Rule
increments that Rule's `version` and the file's `rules_version`. Every
mandate record and every `would_accept` names the Rule id, Rule
version, and `rules_version` it was judged under — so a batch review
can always reconstruct *which text* Jay is being asked to bless, and a
later Rule edit never silently re-scopes an earlier would-act.

### 6.3 The initial Rule set (all observe at ratification)

Exactly two Rules are proposed with this spec; adding a third is a
ladder re-entry (§5.3):

1. `hinted-issue-intake` — Jay-filed issues with complete hint blocks
   on fleet repos; kinds as hinted. (This is the existing autonomy
   arriving by event; it is nonetheless observed first *as an event
   behavior*, per §5.3.)
2. `pr-review-request` — Jay-opened pull requests on producing repos;
   kind `reviewer` only; never `coder` on a PR Trigger in v1.

### 6.4 Matched-rule recording

Every `accepted` and `would_accept` disposition records: Rule id, Rule
version, `rules_version`, Category, accept mode, strength. An accept
with no matching Rule is expressible only via the hint pre-authorization
path of §4.2 and records `matched_rule: none` with that reason. There
is no accept — live or would — with neither a Rule nor the hint path
named.

---

## 7. Envelope interaction: caps, attempt budget, budget gate (D10)

**Decision-maker:** ChildS5 (envelope), Jay (posture caps).
**Input feed:** envelope grants, SeenSet attempt counts, per-node daily
accounting over `:s1_task_accepted`.
**Enforcing seam:** ChildS3's valve (admission), ChildS5 (grant and
amendment), the budget gate (§7.3) at intake.
**Proving bar:** §11, Phase 2 — no Category leaves observe without §7.3
proven.

### 7.1 Nothing about the envelope changes

Event intake admits work **through** the existing envelope, not around
it: per-node worker kinds, the producing-repo subset, the
tool-acquisition subset (sandbox only), rate limits (including the
PR #153 floor: no amendment may take `rate_limit` below 10, and a
persisted below-floor bound is raised to the floor at restore), and the
mandate ceilings (40 turns / 2M tokens / 30 min / $1.00 per task, by
construction in `Node.Mandate`) all apply to event-admitted Items
identically. An event is a road to the valve, not a hole in it.

### 7.2 Attempt budget is shared across paths

Attempts are counted per Item version by the SeenSet (§3.2), cap 3,
regardless of which path — event or backstop — consumed them. An Item
dead-lettered on the backstop is dead-lettered for the event path; an
event redrive requires a new Item version (an edit), exactly as today.
The algedonic ladder's distinct-item counting (PR #149) is likewise
path-blind: duplicate event acceptances of one Item are recorded as
`:s1_duplicate_acceptance` and feed the data-quality alert, not the
spend signal.

### 7.3 The budget gate — the named risk and its mitigation (D10)

**Named risk [Jay — PROOF-ORGANISM-2026-12-09, boundary of proof].**
Token burn is **not metered** on the default LLM path. On the 6-hour
cadence this is a bounded exposure: at most three passes' worth of
Items can be admitted between human glances at the record. Under
event-driven intake the exposure changes kind: an event storm — a
busy day of issues, edits, and PRs on producing repos — could admit
coder work continuously, and neither the per-task token ceiling nor
the per-node daily token posture (10M) can be *enforced* on a path
that does not count tokens. The $1.00 per-task ceiling is likewise a
construction bound on the mandate, not a measured spend.

**Mitigation (normative).** The enforceable proxy is the per-node daily
**coder-task count** cap — 10 coder tasks per node per day, Jay's
program posture of 2026-12-05, counted from `:s1_task_accepted`
records, which the system *does* produce reliably. Therefore:

- No Category containing kind `coder` may leave observe mode until the
  daily coder-task cap is implemented as a **gate condition** (§4.1,
  case 5): when the node's coder acceptances for the day reach the cap,
  the gate returns `deferred_to_backstop` for further coder Triggers,
  and the backstop itself refuses coder admissions past the cap.
- The cap is counted per node across **both** paths combined — event
  admissions and backstop admissions draw on the same daily count.
- The gate's state (count, cap, reset boundary — UTC day, matching the
  existing posture accounting) is recorded in every disposition it
  affects and summarized in the Digest (§9).
- Non-coder Categories (`triage`, `reviewer`, `tester`) are not exempt
  by nature — reviewer/tester also spend — but their per-task mandate
  ceilings and the ladder's distinct-item spend signal are their named
  mitigations in v1; if Jay wants a combined task cap for them, that is
  OQ-4, decided at ratification, not improvised at build.

If token metering is ever built, the token and dollar ceilings become
gate conditions alongside the task count, by spec amendment — the gate
is the seam where metering plugs in.

---

## 8. Resumption and revalidation (D8; E3)

**Decision-maker:** the intake revalidation check; Jay alone can
withdraw a mandate outright.
**Input feed:** the Item's mandate record, current envelope, current
Rules file, SeenSet attempt state.
**Enforcing seam:** intake, before any resumed admission reaches
ChildS3's valve.
**Proving bar:** §11, Phase 2.

An Item's work can be interrupted — run boundary, hold, ladder
suspension, provider outage — and later resumed by an event (an edit, a
comment-triggering update, a redelivered Trigger) or by the backstop.
Resumption of **producing-kind** work (reviewer / tester / coder)
requires, before any admission, revalidation of all three:

1. **Envelope** — the node's current operative envelope (as restored,
   as amended, as possibly attenuated by the ladder) still admits the
   kind for this repo;
2. **Enabling basis** — the matched Rule still exists, is still
   enabled, and its current version still covers the Item's scope; or,
   for the hint path, the hint block is still present and complete in
   the Item's current version;
3. **Attempt budget** — the SeenSet shows attempts remaining for the
   Item version and the Item is not dead-lettered; and the §7.3 budget
   gate is open for the Category.

Revalidation failure is a disposition (`deferred_to_backstop` if the
failure is transient headroom; `ignored_filtered` with reason
`revalidation_failed:{envelope|rule|budget}` if it is structural), and
the Item does not resume on momentum **[Jay — mandate discipline:
never resume on momentum]**. Triage-only resumption may skip check 2's
Rule leg (triage needs no Rule) but never checks 1 and 3. This section
is deliberately stricter than dsh for explicit-basis work (E3): in this
system a resumed coder Item is a spend-class action, and every basis
revalidates.

A mandate is withdrawn only by Jay — directly, or by his global stop
(§9.3). The ladder's L2 suspension is not a withdrawal: it is a hold,
and §10.3 governs its interaction with resumption.

---

## 9. Attention surface, digest, and the global stop (D7)

**Decision-maker:** Jay (cadence and channel, OQ-1); the fleet
(generation); the main-chat / Chief-of-Staff flow (delivery, as with
the ledger, §5.2).
**Input feed:** dispositions, verdict summaries, ladder state, budget
gate state.
**Enforcing seam:** the Digest generator reads the audit record only —
it can summarize nothing the record does not hold.
**Proving bar:** §11, Phase 1 (digest exists and is accurate), Phase 2
(stop drill under a live Category).

### 9.1 The Digest — "needs Jay," in dsh's order

One Digest, three sections, in this order (dsh panel questions 1–3,
adopted):

1. **Needs Jay now** — promotions awaiting his hand (verified patches,
   as today), dead-lettered Items, `unavailable` dispositions that
   exhausted retry, ladder interventions at L2+, budget-gate closures
   on a live Category, and any disposition the Rules mark `immediate`.
   Each row offers its action directly (the patch, the Item, the
   record link) — no row is informational-only.
2. **Health** — last run verdict per path (event / backstop), ladder
   state per node, budget-gate counts vs caps, SeenSet dead-letter
   count for the period. Healthy state takes no space beyond a single
   line: quiet by default.
3. **Activity** — counts by disposition and Category for the period,
   with links into the audit record. Counts in the Digest equal the
   lists they summarize (§9.4); a count that cannot be reconciled to
   the record is a defect in the Digest, reported as such.

### 9.2 Cadence and voice

Digest cadence and delivery channel are **not decided by this spec**
(OQ-1). The normative requirements are only: (a) a Digest is generated
for every batch review (§11) and accompanies the would-act batch Jay is
asked to rule on; (b) Rules may mark a class `immediate` (§6.1), and
`immediate` classes surface outside the cadence, through the same
channel; (c) outside `immediate` classes and the batch-review Digest,
the fleet sends nothing. Per-event notifications — the failure mode
that filled Jay's inbox with red-run emails — are excluded by design.

### 9.3 The global stop — Jay's semantics, not dsh's

dsh offers a per-Ticket panel stop and a processing pause. **Neither
is adopted as the stop semantic.** Jay's rule governs **[Jay]**:

> When Jay says stop, stop at once. A stop halts every stream, not
> only the named one. After it, hold; resumption only on Jay's
> explicit re-authorization naming the work.

Specified for the fleet: a global stop is recorded in the audit record
(`:fleet_global_stop` with Jay's instruction reference) and takes
effect at intake and at the valve — no new Trigger is assessed, no new
Item is admitted on either path, in-flight producing work halts at its
next gate/valve check before any further spend-class step, and the
continuity state is saved so the stop itself loses no record. The stop
persists across runs (it is part of the carried fleet state, restored
like the SeenSet) until Jay's explicit re-authorization, which names
the scope it lifts (a Category, a repo, or the fleet entire) and is
recorded (`:fleet_global_stop_lifted`). Elapsed time, a new day, a new
run, and a change of subject are not re-authorization. Per-Item and
per-Category holds (mode `off`, ladder L2) remain available as the
narrower instruments; the global stop is the wider one and outranks
them while it stands.

### 9.4 Record completeness is independent of surface quietness

The Digest may be quiet; the record may not. Every Trigger,
disposition, mandate, gate decision, ladder action, and stop is in the
audit record whether or not it ever surfaces in a Digest (Read §2,
row 11, as adapted). The 90-day artifact retention of `fleet.yml` is
unchanged; the carried audit record remains the canonical history.

---

## 10. Failure handling: dead-letter, verdict integration, ladder interaction

**Decision-maker:** the intake retry policy (bounded, below); the
verdict step (run grading); the algedonic ladder (intervention).
**Input feed:** dispositions, the audit record, ladder signals.
**Enforcing seam:** intake retry, `check_fleet_verdict.py`, Node
.Intervention.
**Proving bar:** §11, Phases 1–2.

### 10.1 Unavailable and retry

Assessment failure (§4.2) yields `unavailable`. Retry is bounded and
boring by design: the Trigger is re-offered by the backstop on its
next pass (the SeenSet records the attempt; assessment retries count
against a separate, named retry budget of 2 re-offers **[elaboration]**
— they are not Item attempts and cannot dead-letter an Item by
themselves). After the retry budget, the Trigger's Item surfaces in the
Digest §9.1(1) as needing Jay, with the failure recorded. Provider and
network failures inside accepted work follow the existing posture
(bounded retry with backoff inside the run; failure recorded; no silent
re-admission).

### 10.2 Dead-letter

Unchanged machinery, extended jurisdiction: the SeenSet attempt cap (3)
and `:s1_item_dead_lettered` apply to event-admitted Items exactly as
to backstop Items (§7.2). Dead-lettered Items appear in the Digest;
redrive is a new Item version, on either path. The verdict leg
`check_dead_letter` remains informational, as shipped in PR #149/#152's
line of work.

### 10.3 Verdict-step integration

The fleet verdict step grades event runs as it grades cron runs — from
the run's own audit record — with three legs added for the event path
**[elaboration — leg names are the build's to finalize; the properties
are normative]**:

- **Disposition completeness:** every `:fleet_trigger_received` in the
  run has exactly one `:fleet_trigger_disposition`; a missing or doubled
  disposition fails the run.
- **Dedupe integrity:** no Item version carries more accepted attempts
  than the SeenSet cap, and no Item version was accepted on both paths
  for the same version.
- **Observe integrity:** for every Category in `observe` or `off`, the
  run contains zero event-path admissions in that Category; a single
  one fails the run and is, by itself, a stop-and-report event (§11,
  Phase 1 kill criteria).

Drained-queue treatment (PR #152) applies unchanged: a Category or node
offered nothing has its legs rendered `not_expected`, never failed —
and under event intake, "offered nothing" now includes "no Triggers
arrived," which is a statement about the period, not about health.

### 10.4 Ladder interaction

The algedonic ladder is untouched and path-blind: its signals
(spend runaway on distinct Items, crash loops, gate-stuck, memory loss)
are computed over the same audit records event intake writes, and its
rungs (L0 witness → L1 attenuate → L2 suspend via `Lifecycle.set_hold/2`
→ L3 retire) act on nodes, not on paths. An L2 suspension refuses
admissions from event and backstop alike (ChildS3 checks the hold
before the valve — the existing check order: authorize → hold → gate →
valve). dsh has no analog to the ladder; this spec notes, as the Read
does, that in this one place the fleet already exceeds the benchmark,
and event intake is designed to feed the ladder more signal, never to
route around it.

---

## 11. Rollout plan and proving bars

**Decision-maker:** Jay, at each phase gate. No phase begins on the
previous phase's momentum.

### Phase 0 — Ratification (this document)

The spec is ratified by Jay (with amendments, if any, written into it),
and lands in the repo as `docs/PROACTIVITY-SPEC.md` beside the Pedram
spec. No behavior change, no code.
**Proving bar:** Jay's ratification recorded; OQ-1 and OQ-4 answered or
explicitly deferred in the ratification note.
**Kill criteria:** none — a document.

### Phase 1 — Observe

Build: event triggers (§3.1) in intake-only form, Trigger identity and
SeenSet reconciliation (§3.2), gate + assessment + disposition records
(§4), the mode table with every Category at `observe` (§5.1),
would-act transcription to the ledger (§5.2), the two initial Rules
(§6.3), the Digest (§9.1), the global stop (§9.3), verdict legs (§10.3).
Event runs admit **no** work; the backstop continues exactly as today.

**Proving bar (all required):**
(a) **Disposition completeness** — across a live window of at least 14
days, every Trigger in the audit record has exactly one disposition;
the verdict leg proves it per run.
(b) **Dedupe proof** — a Trigger delivered twice (event redelivery) and
an Item offered by both paths in the same window produce one Item
version, one attempt count, `duplicate` dispositions for the extras.
(c) **Observe integrity** — zero event-path admissions in any Category;
any violation is a kill event (below).
(d) **Ledger parity** — the would-acts in `~/workspace/would-act-ledger.md`
for the window match the audit record's `would_accept` dispositions
one-for-one (Trigger identity cross-references resolve both ways).
(e) **Digest accuracy** — every Digest count for the window reconciles
to the audit record; a hand-checked sample of each disposition class
matches its records.
(f) **Stop drill** — a global stop issued during the window halts
intake on both paths at the next check, persists across a run boundary,
and lifts only on Jay's recorded re-authorization.
**Batch-review criteria:** Jay is presented the window's would-acts
grouped by Category, with per-Category counts, the matched Rules and
versions, and a sample of full mandate records. A Category is eligible
for a go-live ruling only if its would-acts in the window number ≥ 5
**[elaboration — threshold is this spec's proposal; Jay may set another
at ratification]** with zero gate misclassifications found in review.
**Kill criteria:** any event-path admission in observe; any Trigger
without a disposition; any would-act missing from the ledger; any
double-worked Item version. Any kill event halts Phase 1, the failure
is reported with its record, and the phase restarts its window after
the fix — the window is never quietly extended.

### Phase 2 — First go-live Category

Jay rules **one** Category from `observe` to `auto` (candidates and the
choice are OQ-3; this spec expresses no preference). If the Category
contains kind `coder`, the §7.3 budget gate must be built and proven
first; for a non-coder Category, §7.3's named mitigations must be
verified present.

**Proving bar (all required, over the Category's first 14 days live or
its first 20 accepted Items, whichever is longer):**
(a) every accepted Item carries a complete mandate record (§2) with
matched Rule + version or the named hint path;
(b) the budget gate (coder) demonstrably closes: a drill or a natural
cap-reaching day shows `deferred_to_backstop` dispositions at the cap,
and zero coder admissions past it on either path;
(c) resumption revalidation (§8) exercised at least once — by drill if
no natural case occurs — with its disposition recorded;
(d) dedupe and disposition completeness legs green on every run in the
window;
(e) the ladder drew zero interventions attributable to the Category, or
any intervention is recorded, explained, and accepted by Jay at review;
(f) Digest §9.1(1) surfaced every promotion the Category produced —
nothing verified sat unsurfaced past one Digest cycle.
**Kill criteria:** any admission past the budget cap; any accept without
a mandate record; any resumed producing work without revalidation; any
double-worked Item version. A kill event returns the Category to
`observe` immediately (a mode tightening, §5.4 — plus a stop, if Jay
so rules) and the Category re-enters at Phase 1's batch criteria.

### Phase 3 — General availability, one Category at a time

Each further Category repeats Phase 2 in full: its own observe window,
its own batch, its own ruling, its own live proving window. There is
no blanket go-live and no inheritance of trust between Categories —
a Category on a new repo, or a new kind on a live repo, is a new
Category. Widening of any kind (new Rule, relaxed
admission cell) re-enters at Phase 1 for the widened scope (§5.3).

**Proving bar:** per Category, Phase 2's bar, plus one fleet-level
property: across any rolling 30 days with ≥2 live Categories, the
verdict step is green or honestly red on every run, the Digest has
surfaced every needs-Jay row within its cadence, and the global stop
drill (§11 Phase 1(f)) has been re-run once with live Categories in
scope.
**Kill criteria:** as Phase 2, applied per Category; a fleet-level
kill event (stop failure, disposition incompleteness across paths)
returns **all** Categories to observe pending Jay's review.

---

## 12. Open questions for Jay

Collected here, decided nowhere in this spec. Ratification (Phase 0)
should answer or explicitly defer each.

- **OQ-1 — Digest cadence and channel.** Daily? Per batch only? On
  `immediate` classes only, with a weekly roll-up? Delivered through
  the main chat, the CoS flow, or both? (§9.2 sets the floor — a Digest
  per batch review — and nothing above it.)
- **OQ-2 — Is CI-failure intake wanted at all?** **RESOLVED
  2026-12-09 (Jay, tap-option ruling): NO.** The CI-failure intake
  class, standing Rule `ci-failure-triage`, and the `senderless_ci`
  sender value were cut before ratification, and exclusion E5 was
  made absolute. This question is closed and is history, not an open
  item.
- **OQ-3 — First go-live candidate.** Which (repo × kind) Category
  should be first eligible at Phase 2 — e.g. (sandbox × coder), where
  the blast radius is smallest, or (recastroom-studio × reviewer),
  where the value is real but the work is read-only? The spec
  deliberately expresses no preference; the Phase 1 batch data will
  inform the choice.
- **OQ-4 — Metering build vs. task-count proxy, and caps for non-coder
  kinds.** §7.3 binds coder Categories to the task-count gate. Does Jay
  want (a) the proxy only, (b) a token-metering build specced as a
  follow-on so token/dollar ceilings become real gate conditions, and
  (c) a combined daily task cap for reviewer/tester Categories, or the
  v1 mitigations as written?
- **OQ-5 — Batch-review cadence for observe.** The Phase 1 window is
  14 days; does Jay review would-act batches on that rhythm, or on a
  count trigger (e.g. first 25 entries), whichever comes first?
- **OQ-6 — North Star tie-in.** The Pedram spec left the per-node North
  Star metric as Jay's open call (§12 of that spec; still open). Does
  he want a Category's go-live bar (§11, Phase 2) to include a North
  Star movement criterion — and if so, what is the metric for the first
  Category? This spec's bars are integrity bars (no double work, no
  unmandated accepts, caps hold); a value bar is his to add.
- **OQ-7 — PR Triggers in v1.** Rule `pr-review-request` (§6.3) makes
  Jay-opened PRs an intake class for `reviewer`. Does Jay want PR
  events in the observe window at all, or should Phase 1 observe issues
  only, with PR intake entering as a later widening?

---

## Appendix A — Delta and conflict traceability

| Read item | Where it lands in this spec |
|---|---|
| D1 Event triggers; cron demoted to backstop | §3.1, §3.4 |
| D2 Trigger identity reconciled with SeenSet | §3.2 |
| D3 Gate + assessment; disposition for every Trigger | §4 |
| D4 Accept mode per Category, default observe; would-acts to the existing ledger | §5.1, §5.2 |
| D5 Standing rules: format, versioning, matched-rule recording | §6 |
| D6 Bot-class intake class, observe-only (per the Read) | Cut at ratification (OQ-2 resolved NO, 2026-12-09) — not in this spec |
| D7 Needs-Jay digest; global stop with Jay's semantics | §9 |
| D8 Resume revalidation tightened past dsh | §8 |
| D9 Hard exclusions (no auto-merge/PR, no OS-user execution, Jay-only admission) | §1.3 (E1, E2, E4) |
| D10 Budget gate under event volume; unmetered-token risk named | §7.3 |
| C1 Executor privilege | E1 (§1.3), §3.1 permissions unchanged |
| C2 Auto-merge | E2 (§1.3) — excluded constitutionally |
| C3 Fan-out / resume strength | E3 (§1.3), §8 |
| C4 Manufactured explicit requests | E4 (§1.3), §4.1 case 1 |
| C5 Bot-originated work | E5 (§1.3) — absolute as amended at ratification; no exceptions |

## Appendix B — What is preserved, by construction

The five-gate stack and its verdict rules; hash-bound evidence and
staleness; mandate budget ceilings (40 turns / 2M tokens / 30 min /
$1.00 per task); per-node daily posture caps; the SeenSet with its
attempt cap and dead-letter; the rate-limit floor (PR #153); the
algedonic ladder L0–L3 with distinct-item counting, cooldown, and probe
(PRs #139/#149/#150/#151) — for which dsh has no analog, and which this
spec extends event intake to feed, never to bypass; the fleet verdict
step with drained-queue treatment (PR #152); Step 5 continuity; and
human-only promotion (E2). Event intake is a new road to the same
valve, the same gates, and the same human hand at the end.

---

## Build addendum (2026-12-09)

Phase 1 (observe-only) was built the day this spec was ratified, on
branch `feat/fleet-proactivity-phase1`: event triggers on the fleet
workflow, trigger intake with the closed disposition set, the
standing-rules engine with the ratified initial rule set, the
Digest and would-act projections, the persisted global stop, and
the verdict checker's proactivity legs. The 14-day observe window
starts at merge; the batch-review date and the build's deviation
list are recorded in the audit workspace
(`PROACTIVITY-BUILD/PROGRESS.md`). Phase 2 (the section 7.3 budget
gate, and any Category leaving observe) is not built and not
authorized by this addendum.
