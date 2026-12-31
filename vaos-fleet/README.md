# VAOS Fleet (working name)

A governed, recursive VSM organism for GitHub: it watches your
repositories, states what it would do, proves itself in observe mode,
and — only under its owner's explicit, category-by-category
graduation — performs bounded software work with an evidence-governed
belief system and a complete audit trail. Permission, not autonomy,
is the design center.

## Honest status

**This is a locally packaged kit candidate, not a shipped product.**
Nothing here is for sale, and no price, income, savings, install
time, or outcome is promised or implied. No fresh instance has run
a real observe window from these docs, and nothing in it is deployed
or enabled; what has run locally is the packaged release proof and
docs-alone rehearsals of the local build/boot/verify/stop sequence,
with the exact tested scope in `FINALIZATION.md` (which also records
exactly one separately authorised unauthenticated read-only observe
poll of one public repository — one page, one `would_accept`, zero
admissions; not a window, not a timer cycle, not real pagination).

What exists: a reference instance (one operator's own stack; its
history is not in this kit and no outcome claim is made from it here)
plus two standalone trust components (an intent-scoped credential
kernel and an epistemic ledger; packaged test receipts are in
`components/`). The reference instance is itself in an observe window for
event-driven proactivity; its would-acts are being recorded, not acted
on, and the batch review decides what, if anything, goes live.

What now exists locally (2026-12-10): the extracted fleet in
`fleet/` by measured dependency closure — **129 of 297 `lib` files,
43.4%** at packaging (140 `.ex` files at 2026-12-11, after kit additions; see
`FINALIZATION.md`); the earlier 12–32% / "~20%" band is false — with accounting,
admission/trust wiring, production client construction, a GitHub MCP
adapter (default off, not wired into the feed), the standalone
`webhook-endpoint/`, and pinned vendored components (`components/`:
ledger MIT, kernel **GPL-3.0, local/unpushed upstream** — a
terms/legal review item before any sale). Admission/trust were
proven against a real kernel binary on loopback in the reference
tree, default off; that is not a live or deployed claim. See
`fleet/README.md` for build/Postgres/AMQP needs and limits, and
`fleet/docs/PRODUCTION-ADMISSION.md` for the env contract and the
effective-5 unmetered accounting ceiling.

What does not exist yet: a fresh observe instance run from these
docs through a real window, a GitHub App a buyer can install, any deployment/hosting,
depth-2 spawning in production (hermetic-only, zero live spawns),
real token metering on the default LLM path, and any customer.
Resolved vs remaining seams: `FINALIZATION.md`.

## The shape (target — status above governs what exists)

1. **Doorbell (target)** — GitHub App with GitHub's own repository picker.
   What ships today is the fleet's own read-only polling (`OBSERVE.md`);
   no App, no cron file, no tokens in config.
2. **Hands** — a direct executor path; a GitHub MCP adapter as
   an opt-in standardization, not a fix.
3. **Organism** — per-repo viable systems: triage / reviewer / tester /
   coder kinds gated by a constitution, coordination, a budget valve,
   forecasting inside the owner's ceiling, and an algedonic ladder
   (witness → attenuate → suspend → retire) as the immune system.
4. **Trust layer** — intent-scoped, short-lived credentials with a
   hash-chained issuance log; beliefs as claims with evidence and open
   attacks, and a consistency gate that blocks action on contested
   claims. Wired and loopback-proven in the reference tree; default
   off, so no consistency gate runs until an owner enables it.
5. **Governance shell** — five gates plus an append-only counterexample
   ratchet seeded with three confirmed failure classes
   (`ratchet/`), reserve/meter/settle token accounting, and
   exact-or-refused state restore.

## Non-configurable

Human-only promotion · no auto-merge, no auto-PR · append-only ratchet
· consistency gate · exact-or-refused restore · global owner stop ·
mandate revalidation before any resume · sole human originator, no
bot or senderless work · nothing runs as your OS user. The config
validator rejects a file that even names these as settings
(`config/SCHEMA.md`).

## Journey

Install with an agent, stopping at your taps (`SETUP.md`) → **observe
for at least 14 days** (`OBSERVE.md`: dispositions and would-acts in
the audit log, zero admissions enforced in code, manual local digest file) →
you rule category by category, each behind a proven
budget gate → steady state: a digest of did / proposes / needs-you,
one authenticated global stop (local socket, no RPC surface), and a dead-letter queue instead of
silent drops.

## What it is not

Not an ungoverned autonomous coder. Not a clone of free autonomous
agents — no executor-as-operator execution, no auto-merge thresholds,
no multi-sender admission. If you want merges without a human, this
is the wrong design; the human is the point.

## This package

`fleet/` extracted Elixir application + docs · `components/` pinned
ledger/kernel snapshots · `webhook-endpoint/` Go doorbell, observe
only, not deployed · `DISTILLATION.md` census + measured closure
update · `config/` schema, example, validator + tests · `ratchet/`
generic seeds · `installer/` local-only installer + tests ·
`SETUP.md` · `RUN.md` · `TOOLCHAIN.md` + `tools/` checkers (toolchain, docs lint, stubbed exit-code harness) · `OBSERVE.md` · `HINT-BLOCK.md` tested issue format · `LICENSES.md` · `templates/CONSTITUTION.md` · `VERSIONING.md` support
and terms note · `CHANGELOG.md` · `FINALIZATION.md`.
