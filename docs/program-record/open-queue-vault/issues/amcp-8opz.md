---
id: amcp-8opz
title: "Recursion retrofit — reshape Recursive Supervisor children to the adopted spec: every System 1 embeds its own subsystems 3, 4, 5"
status: closed
priority: 2
type: task
labels: [q-46, gov:closed]
created_at: 2026-12-03T09:12:00Z
created_by: cosmo
updated_at: 2026-12-03T13:32:06Z
content_hash: "sha256:c9f5fc38868f1829512a683743c5fb399f42a241406418265bbb8464b11605f7"
closed_at: 2026-12-03T13:32:06Z
close_reason: "Merged and verified: main e51034d, #86 comment 7379960114"
---

## Description
Jay's rulings (2026-12-03, ~03:07-03:08 CT, two taps): (1) the recursion spec is ADOPTED in Jay's own words — "System one embeds its own sub systems 3 4 5"; (2) RETROFIT AMCP — queue the drift governed and start the census/design for the reshape.

THE ADOPTED SPEC: every System 1 embeds its own subsystems 3 (control), 4 (intelligence), 5 (policy). No embedded S1. No embedded S2. Recursion as decentralization, not replication.

SOURCE: DeadZen, Discord DM, Aug 6, 2024, 7:02-7:03 PM — "theres 5 systems. its not system 2. its system 3 4 and 5. / and theyre recursive. fully. / every system 1 embeds its own system 3-4-5 / theres not a cell in your body that knows a thing about you. / its decentralized and recursive". Said once, never restated, developed, or retracted in 3,949 messages (full read: DEADZEN-DM-FULL-READ.md section 2, in the audit workspace).

CURRENT SHIPPED SHAPE (the drift): Cybernetic.VSM.Recursive.Supervisor spawns child replicas MiniS1-MiniS5 under a DynamicSupervisor; a ResourceGovernor imposes quotas from above (memory measured on the child's own subtree; termination on the 4th consecutive violation); MiniS3 passive by design, MiniS4 a labelled shell; the functional minis are S1 (Task.Supervisor worker quota), S2 (1 s sliding-window submit/2 rate seam), S5 (reads the parent's ACTIVE policy via the Pipeline two-step at evaluation time, fail-closed).

DRIFT ORIGIN: the replica framing entered via the litepaper / intent-pass IP-20 line (sub-organizations running their own complete S1-S5 loop) and was built by Phase 5 (2026-11-29) and booted by mop-up M6 (Jay's BOOT ruling). The embeds-3-4-5 version appears in no AMCP-side document before this item.

SCOPE: census/design (RECURSION-RETROFIT-DESIGN.md) then cross-family WC, v2, build, merge — each stage on Jay's tap, per program practice. No build is authorized by this item's creation.

SURVIVOR STATUS: program-close survivor — the AMCP program does not close until this item finishes. Q-43 (file the closing record) executes AFTER this item.

## Acceptance Criteria
Census/design delivered and annotated here; WC, v2, build, and merge each ruled separately by Jay; the merged reshape verified on its merged tree with receipts on #86, per program practice.

## Design
RECURSION-RETROFIT-DESIGN.md — census at main 6279a25 (recursive/ and application.ex tree-identical at the six-merge sequence head when read).

## Notes


## History
Created 2026-12-03 on Jay's two rulings (spec adopted; retrofit ordered, census started). Filed by hand after `nd create` failed with EPERM on the workspace mount; format and content hash mirror nd's own issue files.
- 2026-12-03T13:32:06Z status: open -> closed

## Links


## Comments
[2026-12-03, cosmo] Census/design delivered: RECURSION-RETROFIT-DESIGN.md (audit workspace). Census at main 6279a25 (recursive/ and application.ex tree-identical at the six-merge sequence head when read). 13 decisions D1-D13, all with recommendations: governor re-seated as the child's own S3 (D1); limits become the child's policy envelope held by its embedded 5 (D2); self-termination with parent algedonic override (D3); embedded 4 = narrow trend/digest job (D4); embedded 5 = two-layer policy, parent law + child envelope (D5); MiniS1 dissolved (D6); MiniS2 seam reclassified as the S3 admission valve (D7); one build, one branch (D12); cross-family WC recommended before v2 (D13). Status stays OPEN; next stage (WC) awaits Jay's tap. (Comment hand-written: nd's write path hit the same EPERM as create; content hash recomputed to match.)

[2026-12-03, cosmo] WC PASS COMPLETE (Codex/OpenAI seat, cross-family, clean run, no substitution; authority: Jay's 2026-12-03 delegation via Operations relay — D13 executed under it). Review: RECURSION-RETROFIT-DESIGN-WC-REVIEW.md; raw output verbatim: wc-q46-probes/codex-raw-output.txt. VERDICT: the design's spine is REFUTED as a spec-fidelity claim — do not build on v1. Census after local verification: 10 SURVIVES / 5 WEAKENED / 1 REFUTED — the refutation is census-missed and code-confirmed: the governor's subtree walker double-counts every nested supervisor (C4), which also kills the design's "Phase 5 D10 measurement survives verbatim" claim. Decisions: 1 SURVIVES (D13) / 5 WEAKENED / 7 REFUTED — D2 (envelope authority never mechanized: no amendment-refusal right, and no mechanism exists to change a running Task.Supervisor's max_children), D3 (self-stop protocol unspecified; synchronous self-stop is an OTP deadlock shape; audit precedes death), D4 (the digest is measurement/reporting, not intelligence), D5 (no action schema, no permit/deny semantics, no enforcement boundary), D7 (the valve governs a seam work bypasses by construction). Bars: (b'), (d'), (e) REFUTED as written — (b')'s decisive proof (absence of a :parent_override audit record) is unsound because Audit.Log.record/2 is a fire-and-forget cast (log.ex:97-104). D12 price REFUTED as an unsupported estimate. 11 gates for v2 (the seat's 10 + G11: correct the inherited census record on measurement (C4) and governor-path ETS cleanup (C14 — racy, not assured)). Status stays gov:open; v2 follows on the gates. (Comment hand-written: nd comments add hit EPERM on the workspace mount; content hash recomputed to match nd's scheme.)

[2026-12-03, cosmo] DESIGN V2 DELIVERED (authority: Jay's delegated decision authority, 2026-12-03 03:10 CT — the 11 WC gates adopted in full and v2 commissioned by Cosmo under it, no tap): RECURSION-RETROFIT-DESIGN-V2.md (supersedes v1, md5 b970104a95ca4c867bd36551b2b889c6). Base restated: census 6279a25, main now dd0cb53, recursive subtree tree-identical (blobs f1a9ce9f / b32a02ec at both). V2 is a redesign of the authority mechanisms, organized by the gates: opens with an authority-and-enforcement matrix (per grant / amendment / local tightening / admission / policy decision / self-termination / override / cleanup — decision-maker, refusal right and criteria, enforcing seam, proving bar). Mechanized: child-side grant refusal (G1); amendment protocol with named refusal criteria and adoption-defined-as-in-force, plus unilateral local tightening (G1); authorize/2 action semantics on the Pipeline's own contract — Pipeline.evaluate/3 over Runtime.eval_context, :allow/:deny/{:error,_}, default-deny, bound-but-no-active-version denies as :policy_error, join conjunctive, enforcement at the ChildS3.admit/2 boundary proven by occupancy (G2); valve on the sole in-tree work entry with the :task_sup via-name retired and bypass consequences under subtree measurement, claim scoped in writing (G3); OTP-safe self-stop via a new Recursive.Lifecycle GenServer — async request, out-of-tree termination, post-death confirmation written by the survivor, first-request-wins conflict records, monitor cleanup for EVERY death path, gate reopening specified (G4); set-based measurement fixing the C4 double-count, coverage and sampling defined (G5); worker bound mechanized as valve-vs-live-occupancy with the Task.Supervisor max_children demoted to ceiling backstop, reduction-below-occupancy drains without kills (G6); bars rewritten on instrumented call observation with positive controls, no audit-absence proofs (G8); caller evidence on the record with its dynamic/external limits stated (G9); repriced after contracts: ~1,300-1,550 changed lines across 3 files (G10); census corrected on C4 measurement and C14 cleanup, plus C12 sharpened (G11). GATE 7 OUTCOME: embedded 4 declared SPEC-UNMET — the consumer search (in the v2, section 2.6) found no consumer, no decision input, and no outcome flow for any child signal anywhere in lib/; no ChildS4 is built, no :s4 role is registered, and the design states in its body (section 7) that this build does not fully implement the adopted spec. Decisions vs v1: CHANGED D1, D2, D3, D5, D6, D7, D8, D9, D10, D11, D12; REVERSED D4; UNCHANGED D13 (discharged by the WC itself). Status stays gov:open; the build is the next stage on this v2, with the section 3.3 eval-context stop-condition armed. (Comment hand-written: nd's write path hits EPERM on the workspace mount; content hash recomputed to match nd's scheme.)

### 2026-12-03T10:28:08Z cosmo
BUILD LANDED 2026-12-03 (not merged, not pushed — merge follows the six-merge sequence, separately verified). Authority: Jay's delegated decision authority for Q-46 (2026-12-03 03:10 CT); v2 approved for build by Cosmo under that delegation.

Branch refactor/q46-embeds-345 off main dd0cb53 (base verified: supervisor.ex blob f1a9ce9f, application.ex blob b32a02ec). Tip 0af49da. Commits: dd51211 refactor(recursive) supervisor.ex; 08d573c docs(application) comment-only; 0af49da test(recursive) bars. Exactly 3 files — the design's file bar holds.

REPRODUCTION-RED (base tree, probe q46_red): measurement_red=true (old walk 10 pids/45488 B vs set walk 8/36816 — double-count proven); task_sup_via_name_resolves=true + bypass_task_started=true; hog_died=true with governor_kill_child_traced=true (death by the parent's hand at base); scale_at_ceiling={:error, :max_children_reached} (C12). Evidence: q46-red-probe-dd0cb53.log.

§3.3 STOP-CONDITION: checked and CLEAR — Pipeline.evaluate/3 reads ETS directly; Runtime eval context fills via Map.get defaults; the honest fill (principal vsm_child:<id>, authenticated: false, source :recursive_child) works without fabrication.

VERIFICATION on the branch tree: targeted recursive suite 20 tests 0 failures (run 3x); phantom-reference bar green (21/21 with it); BOOT_OK (full tree, 20 s soak, all checks ALIVE); bar (g) scripted cycle CYCLE_OK (second attempt; first attempt missed the 5 s hog-allocation window under post-suite host load — both logs saved). Full suite: 1473 tests, 10 failures = the canonical 7-name baseline (failures-baseline-7.txt) + VSMPathTest AMQP reconnection (tree-identical: fails in isolation at base too) + RouterFallbackTest Gate 8ii/8iii (documented load-flake family; isolation re-run 14/0). Zero attributable failures. failures-q46-branch.txt saved.

ADVERSARIAL REVIEW folded pre-compile (independent read-only review of the staged files): S5<->S3 synchronous-call cycle on the amendment path broken (S5 never calls S3; usage is pushed, adoption push orchestrated by the caller with envelope restore on :child_terminating); amendment/self-stop serialization via ChildS3.set_bounds refusal; Lifecycle restart rebuilds directory + re-monitors from the ETS table; crash outcomes no longer masquerade as termination conflicts; termination cause not attributed when the child was already dead; trace instrumentation soundness ([:local] traces global+local on this OTP; a tracer never sees its own calls, so positive controls execute from spawned processes; 300 ms bounded drain); latch-held tasks replace wall-clock races in bars (c')/(d')(2)/(d')(5).

DEVIATIONS, named: (1) Changed-line count exceeds the design's ~1,300-1,550 reprice: branch diff is 2,171 insertions / 490 deletions across the 3 files (supervisor.ex is a near-total rewrite with full moduledoc ledgers). (2) §3.2's adoption ack is orchestrated by the calling API (scale_child/2, ChildS5.tighten/2) rather than by ChildS5 itself — the observable contract (adopted = in force when the API replies {:ok, envelope}) is preserved; the move was forced by the S5<->S3 deadlock cycle. (3) Authorize's envelope leg refuses only when the unit ALREADY stands outside its envelope; the valve refuses the crossing admission — the only reading under which bars (b'), (c'), (d')(2) are simultaneously provable. (4) Credo --strict on supervisor.ex: 6 [F] refactoring findings remain (nesting 3 vs 2; complexity 10-11 vs 9) — same class as base (complexity 12); all [D]/[R]/readability findings fixed. (5) Phantom bar: the Q-19 allowlist disposition route was NOT used (it lives in a 4th file, outside scope); the bare-prefix regex hits were eliminated inside supervisor.ex instead (full-path aliases, comment wording).

GATE 7: CONFIRMED in the built tree — no ChildS4 module, zero :s4 role registrations (grep over lib/); bar (a') asserts whereis(child_id, :s4) == nil at runtime and passes. Embedded 4 stands ABSENT / spec-unmet per §3.7/§7.

Item stays gov:open pending the separately-verified merge.

### 2026-12-03T13:32:05Z cosmo
MERGED 2026-12-03 (final sequence 4/4) under Jay's delegated decision authority (2026-12-03 03:10 CT): refactor/q46-embeds-345 @ 0af49da merged --no-ff onto c4e447f -> main e51034d (tree e9a2592), remote-verified. Merged diff exactly the branch's 3 files vs its base dd0cb53 (+2171/-490). Composition: application.ex carries Q-47 catch-all (:400) AND Q-46 embeds note (:217); Gate 7 absence verified (no ChildS4 module, no :s4 role, bar (a') green). Targeted recursive 20/20, phantom bar 1/1; lifecycle cycle re-run on merged tree CYCLE_OK. Full suite 1,508 tests, 3 failures, 27 excluded — zero attributable names vs baseline-0, none of the 7 retired names; extras flake-controlled (RouterFallback isolation 14/14; VSMPath reconnection pristine-identical twice this sequence). BOOT_OK. Receipt: issue #86 comment 7379960114. Failure list failures-q46-merge.txt. Embedded 4 remains spec-unmet by design (v2 §3.7/§7).
