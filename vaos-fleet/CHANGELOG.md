# Changelog

## Unreleased — UNI-073v commit executor (2026-12-16)

Jay ruling 2026-12-16: decision-level auto-promotion
is not promotion. A verified patch with a fresh
approved envelope receipt for `commit_local` and a
hygiene pass now executes a real local commit on a
`vaos/promote-*` branch in the dedicated promotion
checkout (`SDLC_FLEET_PROMOTION_CHECKOUT_DIR`),
audited synchronously as `:s1_patch_promoted` with
the commit hash read back. Stale/missing/malformed
receipt, unknown action, hygiene `human_required`,
dirty/detached checkout, or an existing promotion
branch refuse fail-closed and leave the checkout
untouched; failures roll back branch and tree. No
push/merge/PR — envelope-denied. Codex+GLM substitute
for precondition-5 Astra+Neon per Jay amendment
(both must CLOSE, disagreement holds).

## Unreleased — B1 gate-order instrumentation + runtime audit-corruption halt (2026-12-16)

Spawn-gate acquisitions are traceable: with an observer
configured, every spawn/sub-node/halt attempt, acquisition,
and release is labeled and sent while holding the gate, so
receipt order proves acquisition order (production default
has no observer and no behavior change). Runtime audit
corruption now fail-closes: the audit log refuses appends
when the on-disk tail or head checkpoint no longer matches
its in-memory head (truncation, forged append, checkpoint
tamper), and every fleet pass fully verifies chain plus
checkpoint before admission — corruption halts all children,
latches the log corrupt with a durable incident record
beside the audit directory, and admits/cycles/spawns
nothing until operator restore and restart. Envelope,
modes, thresholds, and schedules unchanged; push/merge/
external/spend denied.

## Unreleased — B1 dual-failure fix: fleet-first refusal audit (2026-12-16)

A ceiling/coder-cap refusal now fleet-audits before the
accounting refusal record is persisted, replacing the
persist-then-rollback ordering. No failure combination —
fleet append failing, ledger persist failing, or both
together — can leave a durable refusal the fleet log
never saw for an identical retry to deduplicate against:
append failure persists nothing and the retry re-audits;
persist failure after a landed append is named by an
`s1_accounting_refusal_persist_failed` record and the
retry re-audits as a visible duplicate before persisting
exactly one ledger record. Refusals consume no budget and
the coder cap never widens on any leg. Envelope, modes,
thresholds, and schedules unchanged; push/merge/external/
spend denied.

## Unreleased — B1 failure-injection fixes: spawn gate, audit-failure retry, incident dir-sync (2026-12-16)

Seat round-2 residuals closed in code: node and sub-node
spawns serialize against the global-stop halt enumeration
under one spawn gate (`:global.trans`), so a spawn racing
a stop either lands before enumeration and is halted, or
waits and refuses on the standing stop — no post-stop
resurrection window. A ceiling/coder-cap refusal whose
synchronous fleet-audit append fails now rolls its
persisted accounting record back, so an identical retry
re-appends and re-audits instead of deduplicating against
a record the fleet log never saw (a timed-out append that
later lands yields a visible duplicate, never a silent
gap). The corrupt-chain boot incident record now syncs
its parent directory entry through a port (python3
os.fsync, else `sync <dir>`; Erlang cannot open a
directory), and a failed incident write is named in the
refusal message. Envelope, modes, thresholds, and
schedules unchanged; push/merge/external/spend denied.

## Unreleased — B1 gap fixes: default-deny, audited ceiling refusal, per-child kill (2026-12-16)

Four hard-stop gaps closed in code: `EnvelopePolicy` now
default-denies — only granted repo actions
(`read_only`/`branch`/`commit_local` inside a granted
glob) can approve; unknown actions and `autonomy_enable`
refuse as `unknown_action`. Token-ceiling and coder-cap
refusals append audited auto-stop records (accounting
ledger + fleet audit, deduplicated against poll spam, no
budget consumed, coder cap never widens). The global stop
now halts every live child node process with per-child
halted/live read-back in the stop reply and status, and
lifting respawns the configured nodes. A production boot
refused on a corrupt audit chain writes a durable
`audit-incident-*.json` incident record beside the audit
directory. Envelope, modes, thresholds, and schedules
unchanged; push/merge/external/spend remain denied.

## Unreleased — B2 CLOSED on Jay's two rulings / packet v2.2.15 (2026-12-19)

Reference-instance status as of 2026-12-19 (not a tester
claim; beta posture remains observe/off, producing false):
bounded-28 roadmap 28/28 complete; Transition Gate
20 PASS / 0 OPEN by owner waiver (observe window waived
on day 4 of 14, never elapsed); autonomy enabled only
inside the signed envelope as amended (coder-cap
amendment `485ec425…`, expiry 2027-01-25) denying
push/merge/external/spend ($0); the single-use
union-test merge exception (`df8d24ae…`) was consumed
2026-12-18. B2 is now CLOSED 5/5: closure review #4
closed UNI-jkpd, UNI-jhbb, UNI-tvqc (both seats CLOSE),
and on 2026-12-19 the owner ruled the last two items by
voice — Decision 14 narrows UNI-n02s to daemon survival
(satisfied by the 2026-12-18 corrected repeat-drill PASS
plus the daemon-survival record; the zero-operator-hands
podman restore is a standing watch item, log-only, and
gates nothing), and Decision 15 rules the witness record
satisfies UNI-rj4k's signed-versioning requirement
(GLM's position governs over Codex's HOLD), closing
UNI-rj4k and with it the UNI-i14w epic (B1 complete
9/9). B-phase formally closed 14/58; unified roadmap
42/87. Not lights-out. B3 (UNI-xo3a) is unblocked but
NOT opened: its opening still needs the owner's rulings
(deploy window, GitHub App / enabling approvals,
envelope considerations). Packet v2.2.15 refreshes the
one-tester kit tarball to this tree; send-nothing
unchanged.

## Unreleased — B2 first closures / packet v2.2.14 (2026-12-19)

Reference-instance status as of 2026-12-19 (not a tester
claim; beta posture remains observe/off, producing false):
bounded-28 roadmap 28/28 complete; Transition Gate
20 PASS / 0 OPEN by owner waiver (observe window waived
on day 4 of 14, never elapsed); autonomy enabled only
inside the signed envelope as amended (coder-cap
amendment `485ec425…`, auto-widen on genuine refusal,
expiry 2027-01-25) denying push/merge/external/spend
($0); the single-use union-test merge exception
(`df8d24ae…`) was consumed 2026-12-18 for exactly the
pinned convergence-test file. B2 closure review #4
(2026-12-19, Opus 5.5 + GLM 5.4, both-CLOSE rule)
CLOSED three of B2's five items: UNI-jkpd (threshold —
recount-verified: 7 genuinely verified + 9 honestly
gated unattended = 16 qualifying, ≥10, after voiding
five fail_to_fail false passes), UNI-jhbb (fences —
ratchet packed-line accounting rewritten over five
seat rounds, both seats CLOSE, deployed fail-closed;
issue-body-only coder context proven by use), and
UNI-tvqc (integration — ledger errata + audit-chain
recount accepted by both seats). UNI-12wc stays held
on the UNI-i14w / UNI-rj4k witness ruling (owner's
alone); UNI-n02s stays open (owner's call). Assertion
repair is proven unattended (issue #28: scheduler
cycle, fail_to_pass, zero rescues). B-phase formally
closed 10/58; unified roadmap 38/87. Not lights-out.
Packet v2.2.14 refreshes the one-tester kit tarball to
this tree; send-nothing unchanged.

## Unreleased — post-waiver status / packet v2.2.13 (2026-12-16)

Reference-instance status as of 2026-12-16 (not a tester
claim; beta posture remains observe/off, producing false):
bounded-28 roadmap 28/28 complete; Transition Gate
20 PASS / 0 OPEN by owner waiver (observe window waived
on day 4 of 14, never elapsed); autonomy enabled only
inside a signed envelope (expires 2027-01-25) that denies
push/merge/external/spend ($0); B1 constitution exit
criteria met (envelope policy gate, promotion wiring,
kill/budget/audit hard stops); B2 unattended worker
opened, full gate-stack cycles 0/10 at packet build.
Not lights-out: B-phase 0/58 items formally closed.
Hygiene verdicts stay `human_required`. Owner-beta
Podman scope ruled; microVM/customer mode still gated
and unproven. Packet v2.2.13 refreshes the one-tester
kit tarball to this tree; send-nothing unchanged.

## Unreleased — B1 slice 4 live promotion receipt feed (2026-12-15)

Producing nodes can now be configured live for envelope
auto-promotion: `SDLC_FLEET_PROMOTION_RECEIPT_FILE` +
`SDLC_FLEET_PROMOTION_ENVELOPE_HASH` (all-or-none) wire a
CLI-refreshed decision-receipt file into
`target.promotion`; `PromotionGate` reads it fresh at
gate time and requires a valid, fresh (default 3600s)
approved `commit_local` receipt for the node's repo
under the configured envelope hash. Stale, missing, or
mismatched feed fails closed to the human path; the
daemon holds no key. Push/merge/external/spend remain
envelope-denied.

## Unreleased — B1 slice 3 gate wired into promotion (2026-12-15)

`Cybernetic.Trust.PromotionGate.decide/2` is now asked by
the SDLC gate step after the 5-gate stack: `:verified` +
approved envelope decision for `commit_local` →
`:auto_promotable` (signed envelope replaces the human
tap, local promotion only; push/merge stay denied);
refused → `:promotion_blocked`; `:human_required`
hygiene stays human regardless of envelope;
unconfigured keeps the legacy human path. Promotion
status + decision id + envelope hash ride the
`:s1_patch_gated` audit record and the drained artifact.
Receipt: `~/workspace/vaos-b1-slice3-promotion-2026-12-15/RECEIPT.md`.

## Unreleased — B1 slice 2 envelope policy gate + receipts (UNI-073v/9vdp, 2026-12-15)

`Cybernetic.Trust.EnvelopePolicy.decide/4` verifies the
signed envelope (same path as `envelope-verify`), then
decides one requested action against it: denied actions,
agent envelope-mutation, ungranted repo actions, spend
above cap, and external while disabled refuse;
in-envelope repo actions auto-approve (the envelope
replaces the human promotion tap). Every decision
returns a policy decision receipt (deterministic
`decision_id`, envelope hash, verdict, reasons,
`receipt_hash`; no key/signature material).
`bin/fleet-control envelope-decide SIGNED_ENVELOPE_JSON
REQUEST_JSON` sends the receipt over the authenticated
control socket (new `policy_decision` action, HMAC-bound
record, duplicate `decision_id` refused); the daemon
appends `envelope_policy_decision` synchronously, so
out-of-envelope refusals are audited in-chain. Approved
exits 0; refused exits 1 with the receipt printed and
audited. Receipt:
`~/workspace/vaos-b1-slice2-envelope-2026-12-15/RECEIPT.md`.

## Unreleased — wired ruling audit-append (UNI-f2i3, 2026-12-15)

`bin/fleet-control audit-append RULING_RECORD_JSON --envelope
SIGNED_ENVELOPE_JSON` records a Jay ruling in the daemon's own
hash-chained audit log. The CLI verifies the signed envelope
locally (same path as `envelope-verify`), cross-checks the
record against it (signer/signed_at/alg/clauses/signature),
and sends the record over the authenticated control socket
with the raw signature replaced by its SHA-256 — the value
never crosses the socket or lands in the log, and the
drafted `prev_audit_hash` is dropped (the daemon assigns
seq/prev_hash from its own chain). New socket action
`audit_append`: the record is HMAC-bound via canonical JSON;
record-less requests keep the original canonical encoding
byte-for-byte. The daemon re-validates the schema
(`Cybernetic.Audit.RulingRecord`: Jay's voice only, complete
constitution clauses, no agent self-recording, autonomy
blocked until the Transition Gate), refuses a duplicate
ruling id, and appends `jay_ruling_recorded` synchronously;
the payload states `envelope_verification=
fleet_control_cli_local` (the daemon holds no key material).
Receipt:
`~/workspace/vaos-audit-append-f2i3-2026-12-15/RECEIPT.md`.

## Unreleased — owner-beta isolation scope + seccomp adoption ruled (2026-12-15)

Jay ruled 2026-12-15 12:55 CT: "Owner-beta Podman scope, adopt
seccomp." Required host-isolation scope for UNI-5got is owner-beta
Podman only (Z690, rootless Podman 4.9.3); the wider
microVM/customer/BEAM-in-box/aarch64 set is NOT required for this
item and remains unproven/refused (`:customer` mode still refuses
`:customer_mode_requires_microvm`). The candidate seccomp profile
`fleet/priv/sandbox/seccomp.json` (SHA-256 `e8c56bab...`, default
ENOSYS, `mknodat` FIFO-only, `clone` namespace flags refused) is
adopted as the owner-beta profile, unchanged. mkfifo ENOSYS is
diagnosed, not a defect: musl/busybox issues legacy `mknod` (133),
which the profile does not allowlist; glibc/GNU `mkfifo` via
`mknodat` (259) succeeds and device nodes stay denied —
fail-closed. Fresh Z690 proof 2026-12-15 under adapter-shaped
flags: probe ALL_PASS (uid 10000, Seccomp 2, NoNewPrivs, CapEff 0,
RO rootfs/workspace, tmpfs noexec, network none, unshare/mount/
ptrace/bpf/io_uring/module/keyctl ENOSYS, pids 256, memory 2 GiB),
busybox mkfifo ENOSYS vs unconfined control rc 0, nonzero exit
propagates. Receipt:
`~/workspace/vaos-jay-ruling2-5got-2026-12-15/RECEIPT.md`.
## Unreleased — host git filter-driver hardening (2026-12-13)

Host git calls against target checkout copies (GLM and
opencode executors' reset/clean/add/diff/ls-files, the
gates' `git apply`, EOS patched-tree apply) now go
through `Cybernetic.Workloads.SDLC.HostGit`. The copy's
`.git` is target-controlled: its config could name
clean/smudge/process filter drivers, textconv/external
diff drivers, an fsmonitor command, hooks, credential
helpers and pagers, bound to files via `.gitattributes`
— plain `git add -A` in such a copy executed the clean
filter on the host. `-c` overrides cannot close this
(driver names are arbitrary), so `sanitize_copy/2`
rewrites the copy's `.git/config` to an allowlisted
minimal config and removes hooks, `config.worktree`,
`commondir`, alternates and `info/attributes` before
the first host git call; a symlinked or `gitdir:`-pointer
`.git` refuses. `HostGit.run/2` adds safe `-c` overrides
and neutralizes inherited `GIT_*` redirection. Stated
cost: filter processing (including Git LFS) does not
happen in these throwaway copies — candidate patches are
raw-tree diffs. A contract test fails if a new host git
spawn appears in `lib/` outside HostGit.

## Unreleased — EOS host execution disabled fail-closed (2026-12-13)

`Cybernetic.Workloads.SDLC.EOS` no longer executes the
target repo's `eos/epic.py` on the host by default. The
previous default runner handed target-repo code to
`System.cmd/3` with the fleet's environment, outside the
sandbox fence; the sandbox contract cannot carry the
client (receipts carry an output hash, not the JSON the
client parses, and the fence workspace is read-only
while board mutations must persist). Board commands now
run only through an operator-injected runner (`:runner`
opt or app config), whose owner owns the execution
boundary; with none configured they refuse
`{:error, :eos_host_execution_disabled}`, and
`bind_evidence/4` refuses before writing. EOS-linked
items therefore fail closed at claim time until an
operator runner is configured.
`patched_file_hashes/3` also refuses absolute, `..`, and
symlinked hash paths.

## Unreleased — Z690 live-gate dispatch for Podman adapter (2026-12-13)

Optional `:dispatch` config (default off, fail-closed partial
config) runs the identical owner-beta fence on a remote
rootless-Podman host over SSH, for control-plane hosts that
cannot start adapter-shaped containers at all (Muse VM
ceiling measured poll 6/7). Cross-host image identity binds
by config `Id` — `podman save | load` recomputes manifest
digests (proven 2026-12-13, single-manifest included), so
the locally pinned digest does not resolve remotely; create
uses the remote digest reference for the same `Id`, inspect
verification binds image Id, and the receipt records pinned
image, remote image, and image Id with the distinct label
`:owner_beta_fence_proven_z690_podman_4_9_3_dispatch`.
Staged snapshot + seccomp transfer into a disposable remote
wrapper (0700) and are hash-re-verified remotely (helper
tree-hash format + seccomp SHA-256) before create and
before start; remote cleanup is identity-checked and
reported as `cleanup.dispatch_staging`. SSH/SCP executables
join the executable trust chain, forwarding/env-sending are
neutralized, pinned `known_hosts` forces strict host-key
checking, proxy variables reach only the local ssh/scp
client (operator `ProxyCommand`), and every remote argv
element is shell-quoted. Image is operator-pre-staged
remotely; dispatch never pulls and missing image refuses
`:dispatch_image_missing`. Proven end to end on Z690 /
Podman 4.9.3 with a digest-shifted save/load alpine image
(fence assertions in-box: uid/gid 10000, caps empty,
no-new-privileges, seccomp 2, network none, RO workspace/
rootfs, mem/swap 2 GiB, cpus 1, pids 256; check-failed
path also proven; cleanup verified, services untouched).
The recastroom check image 13h later landed, was
pre-staged on Z690 by config Id, and passed one adapter
dispatch probe (`recastroom_probe_pytest`, exit 0); its
live-gate poll run is not claimed here.
Opus adversarial review ISSUE (no Critical/High); its
Medium fixes landed before any live run: SSH multiplexing/
SendEnv/SetEnv neutralization, remote `--timeout` deadline
(inspect-verified), quiet ssh + proxy-value redaction from
transport output, post-run remote tree re-verification
before any receipt, remote free-space precheck, and
config-path alphabet restriction. Residuals documented in
the Dispatch moduledoc (wrapper leak without a janitor,
shared remote uid pathname mount, no concurrency
semaphore).

## Unreleased — capset in seccomp fence for Chrome renderer (2026-12-13, all-gates R2)

Shipped `fleet/priv/sandbox/seccomp.json` gains plain `capset`:
7 entries / 221 names, SHA-256 `e8c56bab…` (was 220,
`1e3fe528…`). Chrome multi-process renderer crashed in-fence
(`Target crashed`) under the bounded-socket profile; bisect on
the VM (candidate groups, then identity group minus-one, then
singles) showed `capset` alone sufficient — Chrome drops
capabilities via capset even under `--no-sandbox`.
Setuid/setgid/setgroups/seccomp/unshare/clone3/io_uring and
other candidate groups were not needed and remain denied.
Privilege argument: adapter cap-drop=ALL + no-new-privileges
leaves an empty bounding set and empty permitted/effective, so
all five capability sets are empty and kernel capset rules
bound results by existing sets, so successful capset is a
no-op (raise attempts EPERM in-box, Opus ISSUE owner-beta,
no Critical/High). Validator
unchanged (`capset` was never dangerous-listed); shipped-profile
tests re-pinned (SHA, 221/215 counts, capset presence).

## Unreleased — bounded socket creation in seccomp fence (2026-12-13, Task B)

Shipped `fleet/priv/sandbox/seccomp.json` now allows bounded
socket creation so AF_INET loopback (recastroom e2e) and
AF_UNIX (Chrome) can run in-fence: 7 entries / 220 names,
SHA-256 `1e3fe528…` (was 3 / 212, `caef23a6…`), default
ERRNO ENOSYS, archMap x86_64 + aarch64, no sub-architectures.
214 plain ALLOW (added `connect`/`bind`/`listen`/`accept`/
`accept4`; `socketpair` removed from plain); `socket` and
`socketpair` each only as single-name entries with exactly
one arg filter, `arg0 EQ 1` (AF_UNIX) / `EQ 2` (AF_INET) —
no AF_INET6/NETLINK/PACKET. Egress argument: family is fixed
at creation, adapter enforces inspect-verified
`network=none`, so AF_INET is loopback-in-private-netns at
most and AF_UNIX stays inside mount/net namespaces (snapshot
is a staged regular-files-only copy; socket inodes refuse).
Validator hardened for every profile, not just shipped:
executing-action (ALLOW/LOG/NOTIFY/TRACE) entries naming
`socket`/`socketpair` must name it alone with exactly
`{index: 0, op: SCMP_CMP_EQ, value: 1|2}` and no `valueTwo`;
unfiltered, other domains/ops, extra args, and bundled names
refuse. Duplicate JSON keys in a profile also refuse (OTP
`:json` first-wins vs Go last-wins parser differential, Opus
review 2026-12-13: ISSUE, no Critical/High; G1 sub-arch
verified clean, snapshot-socket and moduledoc wording fixed,
type/protocol unfiltered recorded as residual). Targeted
podman tests 184/0. Residuals: Z690 host proof of EQ
enforcement + `lo`-up state under `network=none` still owed
(if `lo` is down, AF_INET bind can fail `EADDRNOTAVAIL`);
socket type/protocol unfiltered (SOCK_RAW stays
CAP_NET_RAW-gated); `socketpair(AF_INET)` inert. Observe
unchanged; nothing sent, no PR/push/merge.

## Unreleased — sandbox gate config path (2026-12-13, poll 6)

Operator sandbox configuration is now deployable:
`VAOS_FLEET_SANDBOX_CONFIG_FILE` (absolute JSON) configures
adapter, exact command->check allowlist, limits, and Podman
host config at runtime; unset keeps the fail-closed Noop,
malformed raises at boot, nothing atomized from the file.
`SandboxRunner` strips the exact RepoSetup `export …; `
prefix (whitelisted names, exports discarded) before the
exact allowlist lookup, so a Python target's gate commands
can map to operator checks. `RepoSetup.find_executable`
only accepts an absolute-path probe line, so a sandbox
run statement is never recorded as an executable.

## Unreleased — seen id+version + drain 900s (2026-12-13)

Poll-3 bug: in-memory seen set keyed by issue id only, so an
edited issue was rejected same-boot. Now keyed id+version
(matching SeenSet), with in-flight guard both cycle and
event paths (edit during live coder run defers, revives
after drain). Drain default 300s→900s capped, timeout chain
900<1000<1020<1050. Opus ISSUE after two fix rounds.

## Unreleased — gate_reasons: per-item why on the cycle record (2026-12-13)

The first producing poll gated 2 and admitted 0, and the
`sdlc_cycle` audit record could not say why: it counted
`gated` and stopped. The cycle gate now classifies in one
pass (`classify_items/3`, replacing `eligible_items/3`):
eligibility is exactly the pre-existing rule, and every
gated item gets a `gate_reasons` entry in the cycle
payload (and the caller report) — item id/version/number,
the first gate check failed (`admission_disabled`,
`global_stop`, `discovery_failed`,
`prior_disposition_not_revived`, `seen_version_recorded`,
`prior_trigger_undecided`, `disposition_not_positive`,
`category_repo_mismatch`, `category_malformed`,
`category_not_auto`), disposition, filter reason, seen
state, final category, live-configured accept mode,
trigger id, and whether the evidence predates the cycle.
`length(gate_reasons) == gated` by construction, feed
order preserved. `Intake.discover/2` returns
not-revived prior dispositions as flagged markers carrying
their recorded evidence instead of absence (absence now
means discovery itself failed), so a restart no longer
labels recorded decisions as unrecorded; markers are
never eligible and a duplicated snapshot item keeps its
first decision. The fleet digest cycle row and the
control `run_once` summary surface the reasons
allowlisted and capped at 50 with a
`gate_reasons_truncated` count (the audit record itself
is uncapped). Opus adversarial review: first pass DO NOT
ISSUE (restart mislabel, 1 MiB control-line overflow),
fixed; re-review ISSUE. Targeted 73 tests, 0 failures;
full suite 1 doctest, 1153 tests, 0 failures, 1 excluded
(disposable copy, OTP 27.3.4 / Elixir 1.18.4). Observe
and producing semantics unchanged; nothing sent.

## Unreleased — Slice 9 fix: tri-state runner outcome, gates fail closed (2026-12-13)

Fixes the Opus adversarial review's DO NOT ISSUE findings
(HIGH-1, MEDIUM-2/3/4) on the Slice 9 entry below, whose
"refusal read as a failing command" claim was wrong in
the regression gate: a refused command exited 1 on base
and patched, read `:fail_to_fail`, and `:fail_to_fail`
passes — so a tests-only mandate with no reproduction
could reach `:verified` with zero commands executed, and
an infra-failed base run could credit a `:fail_to_pass`
fix never observed. `SandboxRunner.run/2` now returns a
tri-state `{output, exit_code, outcome}` with outcome
`:ran` | `:not_executed` (unmapped/invalid config,
sandbox unavailable/denied, invalid limits — nothing
dispatched) | `:infra_error` (start failure, unverified
run, adapter crash, unrecognized result, unproven
receipt). The gates fail closed on any non-`:ran` side:
reproduction/regression readings become
`:not_executed`/`:infra_error` (never
`:reproduced_and_fixed`, never `:fail_to_pass`), the
regression and CI verdicts fail, and the overall status
can never be `:verified` on unexecuted evidence; the
tester likewise records `outcome` and fails. The
injected runner seam is preserved: a legacy
`{output, exit_code}` pair is read as `:ran`
(`SandboxRunner.normalize_result/1`; malformed results
are `:infra_error`). Receipts are now identity- and
proof-checked: `check_name` must match the requested
check, `exit_status` must be an integer, and
`host_proof` must be present and not `unproven_*` —
otherwise `:infra_error`, including for an exit-0
receipt (the gated microVM adapter's unproven receipts
no longer become unqualified passes); `check_failed`
details must likewise name the requested check to count
as `:ran`. The ratchet's `:vacuous_reproduction`, blind
under hash-only sandbox tails (no startup-signature text
to match), now also fires when both failing sides carry
the identical `output_hash`; a startup death whose
hashes differ remains indistinguishable from a genuine
failure in hash-only evidence. `RepoSetup` setup steps
and probes consume the tri-state (a refused step is a
setup failure; `find_executable` only trusts a
provably-ran exit-0 probe, so refusal text can never be
recorded as a path). Added the missing end-to-end
default-path test (`Gates.evaluate/3` with no runner,
tests-only mandate, no reproduction → `:rejected`, not
`:verified`), an infra-failed-base no-credit test,
receipt identity/proof tests, and tester/ratchet
tri-state tests. Targeted tests: sandbox_runner +
gates + tester + ratchet + ratchet_gates + repo_setup =
72 tests, 0 failures (2026-12-13); full suite not run
here. Observe unchanged, no flip. Local only; nothing
sent.

## Unreleased — Slice 9: gates + tester default runners sandbox-only (2026-12-13)

The default command runners in `Cybernetic.Workloads.SDLC.Gates`
and `Workers.Tester` no longer hand mandate command strings to a
host shell. Both now delegate to the new
`Cybernetic.Workloads.SDLC.SandboxRunner`, which maps a command
to a sandbox check name **only** through an exact-string operator
allowlist (`config :cybernetic, :sandbox_command_checks`, e.g.
`%{"mix test" => :mix_test}`; no trimming, prefix, or substring
matching) and runs it via `Cybernetic.Sandbox.run_check/3` with
the working copy as snapshot ref and limits from
`:sandbox_command_limits` (default `%{}` → Sandbox defaults).
Fail-closed everywhere, never a host fallback: an unmapped
command, a non-map allowlist, an invalid mapped check name,
invalid limits, the default `Cybernetic.Sandbox.Noop` adapter
(`:sandbox_unavailable`), start-failed/unverified runs, and an
adapter that raises/throws/exits all return a non-zero exit (1);
`{:error, {:check_failed, details}}` returns its own
`exit_status`, and never 0. A receipt counts as a pass only when
its own `exit_status` is 0 (the gated microVM adapter can return
a guest-exit receipt). No adapter and no allowlist are configured
by default, so out of the box every default-path gate/tester
command is refused: gates read it as a failing command
(reproduction `:still_failing_on_patched`, regression
`:fail_to_fail`, CI fail), the tester as verdict `:fail`, exit
code 1. Receipts carry `output_hash` only, so output tails under
the default runner carry the check name, exit status, and hash
(or the refusal reason) — not the command's output text.
`RepoSetup`'s Python path runs its setup steps and
`export …; `-prefixed commands through the same runner: under the
default runner they are unmapped and the command gates fail
closed as `:setup_failed`; the prefixed commands embed the
per-run copy path, so exact matching cannot map them — a Python
target needs an injected runner until RepoSetup has a sandbox
path of its own. The injected `ctx.runner` / `target.runner` seam
is preserved unchanged; `git apply` and the other host tool paths
(git, opencode, eos, Podman port, wasm sidecar) are untouched, as
are `sandbox.ex`/`podman.ex`. Observe dispatch unchanged.
Existing gate/tester/dispatch tests that relied on the old
default now inject a test-only host runner
(`test/support/host_shell_runner.ex`) for their own fixture
commands. Targeted tests: sandbox_runner + gates + tester + tester_db_checks + ratchet_gates = 44 tests, 0 failures (2026-12-13); full suite not run here. Local only; nothing sent.

## Unreleased — seccomp allowlist adopted as shipped profile (2026-12-12)

Jay adopted the pinned approved-syscall allowlist as the shipped
`fleet/priv/sandbox/seccomp.json`, replacing the transformed
distro profile (24 entries / 427 names, SHA `8519270e…`, a
dangerous-name blacklist that allowed unfiltered `clone`).
Shipped now: 3 entries / 212 names, SHA-256 `caef23a6…`,
default `SCMP_ACT_ERRNO` (ENOSYS), archMap x86_64 + aarch64;
210 plain ALLOW, `clone` only with no `CLONE_NEW*` flags
(MASKED_EQ `(flags & 0x7e020080) == 0`), `mknodat` FIFO-only.
Socket creation, setuid/chown/capset, SysV IPC, mq, aio,
clock-set, syslog, legacy 32-bit: absent, denied by default.
Host evidence Z690 / Podman 4.9.3 2026-12-12: adapter exit 0,
output hash identical to prior profile, escape rows 11/0,
NEWUSER/NEWNET ENOSYS. Validator now also refuses MASKED_EQ
zero-mask / valueTwo-outside-mask shapes (swapped-encoding
defect). Residuals: busybox `mkfifo` ENOSYS in-adapter vs
C-probe success (undiagnosed, fail-closed); BEAM-in-box and
aarch64 unproven; operator-supplied profiles remain
blacklist-checked, not allowlist-pinned. Observe unchanged,
no caller wired. Local only; nothing sent.

## Unreleased — H2 fix: Podman adapter false-ok on start failure (2026-12-12)

`Cybernetic.Sandbox.Podman` no longer returns `{:ok, receipt}`
for a container that never started. Previously any
`podman start --attach` exit status — including the cand-160
host run's client-error 125 with the attach socket missing —
returned a receipt carrying the proven
`host_proof: :owner_beta_fence_proven_z690_podman_4_9_3` label,
filled `limits_verified`, and an `output_hash` over Podman's
error text (Opus High H2, host proofs 2026-12-12 evening).
Now `{:ok, receipt}` means the check provably ran and exited 0:
after start, before cleanup, the adapter inspects the container
again and binds the client exit status to inspect `State`
evidence (exited, not running, strict-integer `ExitCode` equal
to the client status, real `StartedAt`/`FinishedAt`, no state
error). A workload that ran and exited non-zero returns
`{:error, {:check_failed, details}}` (a workload exit 125 is
distinguished from a Podman client-error 125 by State, not by
code or output text); a never-started container returns
`{:error, {:container_start_failed, details}}` whatever the
client status; an unprovable run returns
`{:error, {:container_run_unverified, details}}`. Error details
carry cleanup/container/check_name/exit_status/output_hash,
never `host_proof` or `limits_verified`. This supersedes the
non-zero-exit-is-a-receipt semantics (and its test); contract
wording updated in `Cybernetic.Sandbox` and `RUN.md`. The gated
microVM adapter's guest-exit receipt semantics are unchanged
(inert, `host_proof: :unproven_microvm_self_host`); aligning it
is a separate decision. Post-start `State` shape is
fake-modeled in tests — a differing host shape fails closed
until re-proven on Z690. Observe dispatch unchanged, no caller
wired, seccomp profile untouched. Full core 1 doctest + 1108
tests, 0 failures, 1 excluded (+5 net; podman targeted
176/0). Local only; nothing sent.

## Unreleased — slice 3 integrated: microVM adapter, gated (2026-12-12)

`Cybernetic.Sandbox.MicroVM` + Firecracker launcher integrated after
Opus R4 ISSUE (36/0), byte-identical to reviewed cust-a3 source;
guest contract and Z690 proof harness shipped under
`fleet/priv/sandbox/microvm/`. Gated inert: self-host leg refuses
unless `self_host_proven: true`, hosted leg refuses unless
`vendor_proven: true` — neither is set anywhere, no caller wired,
customer mode still refuses without proof, observe dispatch
unchanged. Host proof still owed (Z690 unreachable 2026-12-12;
Firecracker/kernel/rootfs + /dev/kvm access unproven). +36 tests.


## Unreleased — slice 6 integrated: eBPF observe/alert (2026-12-12)

`Cybernetic.Sandbox.Observe` integrated after Opus R2 ISSUE + Astra
R7 ISSUE (0 findings), byte-identical to reviewed cust-a6 source:
event records (egress/escape-matrix/timeout-kill/policy-deny),
TAP/proxy/host-eBPF/artifact telemetry normalization with provenance
stamping (host-eBPF claims unverified/synthetic, microVM blindness
refused), alert thresholds as data, Tetragon-shaped synthetic
schema. Observation only: `host_ebpf_available?/0` is hard-coded
`false`, no eBPF program loaded, no Tetragon invoked, alerts
delivered nowhere. NOT wired: no caller, observe dispatch
unchanged. Live eBPF/Tetragon/TAP/proxy feeds unproven (Z690 host
leg blocked, probe staged); thresholds untuned placeholders.
+58 tests.

## Unreleased — slice 5 integrated: WASM policy sidecar (2026-12-12)

Signed hash-pinned WASM policy sidecar (`Cybernetic.Policy.WasmSidecar`
+ `StubVerifier` + `Compiler`, issue #20 shape: policy in WASM, work in
Podman) integrated after Opus R3 ISSUE, byte-identical to reviewed
cust-a5 source. Modes: `:stub` rule parsing, `:wasm_node` real WASM
bytecode execution in a disposable Node/V8 sidecar
(`fleet/priv/policy_sidecar/wasm_sidecar.js`, honestly not Wasmtime, no
fuel metering), `:wasmtime` denies `:wasmtime_unavailable` — wasmtime
host proof still owed. Fail-closed throughout: HMAC + SHA-256 pin,
single monotonic deadline, child SIGKILLed on timeout/oversize, env
wipe + allowlist, sidecar override gated behind
`:allow_wasm_sidecar_override` (default false). NOT wired: no caller,
Runtime `:backend: :wasm` still returns `:wasm_not_implemented`,
observe dispatch unchanged; wiring decision remains Jay's. +46 tests.

## Unreleased — slice 4 integrated: fetch helpers (2026-12-12)

`Cybernetic.Sandbox.Fetch` pure §6 helpers integrated after Opus
ISSUE (fetch.ex SHA-256 `d737cd97…`): pip requirements shape
byte-allowlist, bounded lockfile verification returning verified
bytes, shared-cache refusal, input-addressed cache key/path,
SSRF/egress validators for a future executor. Helpers only — no
fetch executor exists, nothing wired, observe behavior unchanged;
moduledoc §6 disclaimer preserved (nothing here satisfies §6 by
itself; repo-authored hashes are attacker-chosen). Pagination fix
in `github_feed.ex` preserved. Full core 1 doctest + 963 tests,
0 failures, 1 excluded. Local only; packet refresh after all
integrations land; nothing sent.

## Unreleased — slices 2+7 integrated: sandbox fence + GoldRush widening (2026-12-12)

Sandbox named-check API (`Cybernetic.Sandbox`, slice-1 contract
ratified with optional receipt keys + post-create cleanup error
shape) with the owner-beta Podman adapter host-proven on Z690 /
Podman 4.9.3 (receipts carry the scoped host_proof value);
customer mode refuses without a microVM, default adapter fails
closed. Shipped transformed seccomp profile
(`fleet/priv/sandbox/seccomp.json`, 24 entries / 427 names) +
snapshot helper; IDMappings host_id==0 guard. GoldRush widening
ledger in the supervision tree: autonomous dispatch widens only
when admission + trust are both enabled — in observe, active
matches record would-widen evidence only. Durable kill state
requires `VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH` (absolute,
prod boot refuses without it; state file 0600, directory-synced
rename); owner resume token from a 0600-class file env, unset =
resume refused. Full core 1 doctest + 932 tests, 0 failures,
1 excluded (baseline 659; +273). Docs lint 41 blocks, 0 fail.
Local only; no tarball/packet rebuild, nothing sent.

## Unreleased — slices 2+7 integrated: Podman sandbox + GoldRush widening (2026-12-12)

Slice 2 (Podman sandbox adapter + snapshot helper + ratified
`Cybernetic.Sandbox` behaviour) and slice 7 (GoldRush widening
modules, funnel, fence wiring) integrated together after the
slice-7 Z690 host proof passed. Observe gating preserved:
autonomous widening dispatch widens only when admission and
trust loop are both enabled; in observe an active match records
`:would_widen`/`:would_refuse` audit evidence only. Sandbox
default stays fail-closed Noop; Podman adapter is
operator-configured only, `:customer` refuses
`:customer_mode_requires_microvm` (microVM leg unproven),
receipt `host_proof` scoped to the owner-beta fence proven on
Z690/Podman 4.9.3. Shipped seccomp profile
`fleet/priv/sandbox/seccomp.json` (24 entries / 427 names,
validated through the adapter by test); IDMappings require
`host_start > 0` (keep-id shapes refuse). Widening config:
`VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH` (absolute; BootGate
requires it in prod — upgrading instances must set it or boot
refuses) and `VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE`
(0600-class file; unset = resume fail-closed); state file
written 0600. Full core 1 doctest + 931 tests, 0 failures,
1 excluded (baseline 659); docs lint 41 blocks, 0 fail,
exit-code harness 56/56. Astra integration review ISSUE
(0 findings); Neon summary-only DO NOT ISSUE, residuals
recorded in the integration receipt. Nothing pushed, published,
or sent; no admission/trust/producing/auto enabling.

## Unreleased — hint-block docs, license inventory (2026-12-11)

`HINT-BLOCK.md` documents the exact `s1-proof` parser format
(fields, completeness bar, quirks, week-1 checklist) with one
copy-paste example per kind; a new test extracts the examples from
the document itself and proves each complete through the real
`GitHubFeed.snapshot/2` + `Intake.complete_hint?/1` (parser proof,
not a live GitHub rehearsal). `LICENSES.md` inventory rebuilt from
exact locked Hex metadata (55 packages; former gaps filled,
`uniq`/`ranch`/`recon` corrected, multi-file cases named) and the
LICENSE files of all 17 exact Go modules; provenance gaps stated
plainly (kernel author names do not prove sole copyright; smoke
script still in kit pending manual review). Fixed VERSIONING's
budgets sentence (install record, no runtime reader) and README's
stale file count. Full core 1 doctest + 659 tests, 0 failures,
1 excluded; docs lint 41 blocks, 0 fail. Local tarball rebuilt;
no sale, deploy, or external write.

## Unreleased — real Link shape, 90-day archive, self-hosted package (2026-12-11)

One unauthenticated read-only GitHub pagination attempt
(phoenixframework/phoenix, 61 open items, 2 pages, sequential,
no retry) proved the shipped validator would have refused real
GitHub: the next link is the canonical
`/repositories/:id/issues` path with an opaque `after` cursor,
and the last page carries only `rel="prev"`. The validator now
accepts exactly that shape plus the legacy repo path, nothing
else, and binds canonical links by content — every real row's
`repository_url` must be the configured repo or the whole
snapshot refuses. No second GitHub attempt was made; the fix is
tested offline against the measured shape. Audit retention:
`bin/fleet-control archive-audit ARCHIVE_DIR` verifies the whole
chain plus checkpoint, copies daily files older than 90 days
outside the audit directory with a SHA-256 manifest carrying
the verified head anchor, and deletes nothing — not rolling
deletion, not live pruning (boot/status still verify the live
chain whole; disk reclamation is a future explicit decision).
`LICENSES.md` records the GPL-3.0 kernel posture (filtered buildable
source with exclusions named, separate HTTP process, no added restrictions) and the
dependency inventory with its gaps; a local self-hosted tarball
with checksums was built, not sold or deployed. Targeted 10/10,
full core 1 doctest + 657 tests, 0 failures, 1 excluded.

## Unreleased — whole-history timers on cursors, idle again (2026-12-11)

The standing cost the chain-scale proof below priced, fixed in
the kit. The Goldrush engine keeps every `budget_denial`
timestamp over the audit log's proven cursor tail
(`Log.entries_since/1`; first tick of an incarnation and any
unprovable cursor full, unpruned because a rule's window is
its own parameter and rules register at runtime), one barrier
refresh per tick serving the traffic check and every
`denial_spike` verdict with the whole-chain read's bounds
exactly, and both Goldrush timers are scheduled after their
work, never before, so no tick is ever queued behind itself.
The System 3* audit cycle folds its period entries and
whole-chain logged-algedonic count from the same cursor
(retained at or after the period start, a clock stepped
backwards discarding the cursor for the full read) and keeps
its full `verify_chain` every cycle, untouched — that
verification is the cycle's duty and floor, seconds at ~250k
entries, not hidden. The on-demand audit report (arbitrary
period), boot gate, status, operator verify/anchor/adoption,
and digest stay whole-chain; no format, cadence, alarm, or
audit-record change. Five new tests (window/report equivalence
across tails, foreign-byte fallback, stepped-back clock,
tick never queued behind itself); targeted 31/31, full core
1 doctest + 654 tests, 0 failures, 1 excluded. The disposable
250,250-entry daemon proof rerun on the same loaded CPU-shared
VM: a clean 44.9 s no-client/no-cycle window burned 0.31 CPU-s
(0.007 cores, against about 1.0 core before), the undisturbed
cycle 9.4 s (the full verify; 31.5-44.5 s before), idle RSS
about 0.59 GB flat, status 9.4 s, verify 8/8 19.9 s, stop
append during a cycle 1.2 s, clean shutdown. Bounds: the
first tick/cycle of an incarnation still decode full
(transient RSS to about 1.9 GB here, concurrent first
replays), every cycle still re-hashes history so averaged
CPU grows with it (0.19 cores over the measured idle-plus-cycle
window), denial timestamps and the unchanged readers grow
with their records, no retention ships, and the VM restarted
after the clean shutdown, so no restart leg was re-measured.

## Unreleased — disposable daemon at chain scale, priced (2026-12-11)

No product code change; a measured local boundary and an open
item recorded in `FINALIZATION.md`. A disposable production
release (loopback PostgreSQL 16.16, invented observe/default-off
instance, 24 h interval, standing stop) booted over a synthetic
250,250-entry, 250-file chain from the real audit log: socket in
10.7 s, idle status 14.4-14.8 s, verify 8/8 in 27.2 s, clean
shutdown/restart. The standing cost is the finding: the
per-minute `audit_cycle` decodes the whole chain twice around a
full verify (31.5-44.5 s in the daemon here), and the 5 s
Goldrush `denial_spike` tick decodes it twice more, so at this
size ticks run back to back — about a CPU core even with no
client and no cycle, BEAM RSS swinging to about 3.3 GB, on one
loaded CPU-shared VM. Status and stop appends were slowed, never
blocked. Stopped, synthetic, tmpfs, five cycles: no
unstopped-cycle, GitHub, systemd, 14-day, leak, retention, or
other-host sizing claim; the timer fix is an open item, not done
here.

## Unreleased — short disposable soak, stopped timer (2026-12-11)

No product code change; a measured local boundary recorded in
`FINALIZATION.md`. A disposable production release (loopback
PostgreSQL 16.16, invented observe/default-off instance, 20 s
interval) took the authenticated global stop before its first
tick and then ran 75 stopped timer passes over 25 min 05 s
boot-to-last-tick: gaps 19.999-20.030 s, +0.102 s cumulative
drift, 25 per-minute `audit_cycle` records, zero
cycles/admissions/workers/feed records, status/verify-8-of-8/
digest clean at every ~2.5-minute sample, BEAM RSS and file
descriptors flat within sample noise (38 FDs, 24 threads
throughout), clean shutdown, restart with the stop standing and
one further stopped tick. About 25 minutes, stopped only: no
unstopped-cycle, GitHub, systemd, reboot, 14-day, leak, or
retention claim.

## Unreleased — seq-bounded incremental hot replays (2026-12-11)

The caller-side replay cost the whole-chain-read item below left,
taken off the hot paths without a format change or a seq-range
index. `Cybernetic.Audit.Log.entries_since/1` reuses the mailbox
barrier (now also carrying the log's head sequence and hash) with
a caller-held cursor — directory, head, each file's byte size —
and reads only the new bytes by `:file.pread/3`, only when the
tail proves itself the chain's continuation: remembered files a
prefix of the listing, closed files size-exact, sequences
consecutive, `prev_hash` linked from the cursor, last entry
exactly the log's head. Truncation, a missing/resized closed
file, foreign or unparseable bytes, a cursor past the head, or
any mismatch falls back to the full snapshot, and a chain that
is not consecutive, linked, and head-exact earns no cursor.
`replay_cached/3` keeps small derived values beside cursors in
the log process (first store wins under concurrency; a restart
drops the cache, so the first replay of an incarnation is full).
Changed callers: the global stop and the trigger registry
(intake), the belief-snapshot anchors (restore and the per-pass
snapshot check), standing holds at spawn, and the algedonic
ladder, which owns its cursor and retains only the record types
it reads. Not changed: boot gate, status, operator
verify/anchor/adoption, digest, and the whole-history or
state-dependent readers (improvement scores, policy, audit
report, goldrush windows, the cycle's gate fold). Rechecked
disposable and synthetic through the real log, one loaded VM:
250,249 spread entries, first full stop replay ~3.8 s, stop
after a 10-entry tail ~5 ms, empty tail ~4.4 ms (the 250-file
barrier), 1,000-entry tail ~8 ms, full verify unchanged
(~5.9-6.3 s this run); 25,000 in one day, tail ~0.1 ms. Five new
tests (equivalence across rotation, barrier exclusion, cached
tail/restart/concurrency, invalidation, truncated head);
targeted 77/77, full core 1 doctest + 649 tests, 0 failures,
1 excluded. A hot replay stays a read, not a verification: an
in-place same-size edit of already-read bytes is boot/status/
operator detection, never the cursor's; no retention ships
(`RUN.md` section 5).

## Unreleased — audit whole-chain reads off the log process (2026-12-11)

The scale ceilings the drills below named, fixed at one seam.
`entries_between/2` and `verify_chain/0` no longer run inside
`Cybernetic.Audit.Log`: the log answers a short mailbox barrier
(audit file names, byte sizes, UTC date — ordered after the
caller's earlier casts) and the caller reads exactly those
prefixes, so the result is the chain as of the barrier, a
concurrent append or midnight rotation is simply not in it, and
a file truncated below its snapshot size fails verification
plainly instead of verifying shorter. The production boot gate
and daemon-down operator paths keep direct-disk verification,
now over one directory listing per verification; chain format,
checkpoint, and anchors are unchanged. Reverse accumulation
ends the per-day quadratic list appends (append, verify, file
infos). Synchronous records, `head/0`, and the barrier share one
60 s queue timeout sized from measured fsync bursts (~27.9 ms
per append, worst sync 45 ms, on one loaded VM); the fleet
control authorize call and client timeouts are matched to it
(status 180 s), and a synchronous-record timeout is now
`:timeout_may_have_landed` (`audit_timeout_may_have_landed` over
the socket) — unknown, never a refused stop or missing anchor.
Rechecked disposable and synthetic through the real log:
250,249 entries spread 1,000 a day verified in the caller in
8.4–8.5 s where status previously timed out at 5 s, an append
during that verify landed in 1.7 ms with the snapshot unchanged,
25,000 entries in one day verified in ~0.37 s median against
~5.4 s, and a stop-shaped record behind 300 queued casts on
btrfs landed confirmed in 9.4 s. Five new tests; targeted 67/67,
full core 1 doctest + 644 tests, 0 failures, 1 excluded. No
release daemon at scale, no retention policy, and caller-side
replay reads still grow with history (`RUN.md` section 5).

## Unreleased — audit recovery fix from scale/midnight/disk-full drills (2026-12-11)

One product fix, in `Cybernetic.Audit.Log` recovery, found by
disposable synthetic drills (no live state, no GitHub host). A
reboot after a boot-anchored day wrote a second, mismatched daily
anchor on its first append, and an empty newest audit file — the
leavings of a disk-full first append of a new day, measured on a
256 KiB tmpfs — recovered sequence 0, so the next append restarted
at seq 1 and overwrote the head checkpoint over valid history.
Recovery now skips empty files and carries only the hashes after
the file's last anchor; three tests pin both shapes plus entries
after a same-file anchor. Measured, not changed: boot re-hash
~0.28 s / ~1.6 s / ~3.4 s at 10k/50k/100k synthetic entries spread
1,000 a day on one loaded VM (8.5–8.8 s at 250k; a single 25k-entry
day ~5.4 s, quadratic list appends), ~28 ms per append on that
VM's btrfs (two fsyncs), checkpoint/snapshot `ENOSPC` leaving
recoverable state, and a mid-line torn append refusing boot until
the backup pair is restored (`RUN.md` section 5). The remaining
scale ceilings are named in `FINALIZATION.md`, not fixed here.
Targeted 50/50; full core 1 doctest + 639 tests, 0 failures,
1 excluded. No release daemon at scale, power-loss, systemd,
reboot, or 14-day claim.

## Unreleased — audit-cast settles replaced by polling (2026-12-11)

Kit tests and docs only, no product behavior change. The fleet
suites' 14 fixed 150/200 ms audit-cast settle lines (six files;
the intake and observe-gating definitions served several call
sites each), plus a 50 ms policy-verdict settle the earlier count
had not named, now go through one shared test helper,
`Cybernetic.TestSupport.AuditWait`: it re-reads the audit log
through its synchronous call every 25 ms until the expected
entries are present or a 15 s deadline passes, and its failure
message names the expectation and the sequence/type of what was
seen, never payloads. Exact counts and fields stay the callers'
assertions, so an overshoot still reds. Absence is not polled:
the observe-gating no-dispatch and default-off admission claims
first await the cycle record the same synchronous cycle casts
last, then assert the forbidden entries and spy messages are
absent. The three remaining 10 s latch fallbacks (worker bound,
envelope breach, fleet-control pass) are gone in favour of
explicit release, the cascade's 60 s in-flight sleeper is held
until forced retirement ends it, and the allowed-policy 5 s
occupancy task is latch-held and monitored. One helper test
covers a delayed cross-process cast and the payload-free timeout
(636 tests; kit 466 files). Proof, one host, disposable copy
(disclosed pinned Hex/Rebar/dependency staging, then offline, no
GitHub host): 3/3 sequential runs of the ten changed suites
(107 tests, 0 failures) and 3/3 full core runs green (1 doctest +
636 tests, 0 failures, 1 excluded) — no stability claim beyond
those runs. Direction-safe sleeps, bounded poll intervals, the
300 ms trace-drain and 200 ms no-run negative windows, and the
bundled ledger suite's own fixed waits were classified in the
audit record, not changed here.

## Unreleased — sibling isolation driven samples + cadence audit (2026-12-11)

Kit tests and docs only, no product behavior change. The sibling
quota-death test carried bar (b')'s race in milder form — at a
100 ms cadence it polled A's metrics every 50 ms inside the
~300 ms gate-closed window, so a loaded host could schedule it
out past the 4th sample and into a call on a dead S3. Its cadence
is now parked and the same `:check_resources` message the timer
sends is driven one sample at a time, each synchronized by a
metrics call: exact count, measured memory over the envelope,
closed gate, B admitting while A is closed, death at the 4th,
exactly four `quota_violation` records. An audit of every other
governor-cadence test found and fixed the same mechanism in gate
recovery (500 ms cadence, a 1.2 s hold that allocation speed
could stretch to four samples — now latch-held with driven
violation and clean samples) and gate-stuck (twelve evaluations
that had to fit between violations 1 and 4 — now driven), parked
the self-amendment test whose planted usage a real sample would
overwrite, and removed a 10 s latch expiry from the amendment
measurement test. Timer-fires coverage is named, not assumed: the
intervention hog test stays automatic at 1 s because it observes
no intermediate state (its `:allocated` handshake, the one
raceable step, is gone, replaced by an audit assertion of at
least four over-envelope samples), and the amendment and
measurement tests stay automatic at 100 ms because their heap
never approaches the envelope. Nothing skipped, quarantined, or
weakened. Proof, one host, disposable copy (disclosed pinned
Hex/Rebar/dependency staging, then offline, no GitHub host):
16/16 targeted runs of the seven audited tests and 3/3 full core
runs green (1 doctest + 635 tests, 0 failures, 1 excluded) — no
stability claim beyond those runs. Non-governor timing leftovers
(fixed audit-cast settles, latch fallbacks) were classified, not
changed, in the audit record.

## Unreleased — timing bar (b') fixed at its mechanism + section-6 stdout (2026-12-11)

Kit test and docs only, no product behavior change. `bar (b')` was
racing itself: at a 100 ms governor cadence the child's subtree
crosses its 32 MB envelope part-way through allocating the hog list
(allocation measured ~725 ms even alone), so its own S3 could
sample four consecutive violations and self-stop the child —
correctly — before the task finished allocating and sent
`:allocated`; the gate-closed window between violations 1 and 4
was also only ~300 ms wide. The test now parks the automatic
cadence and drives the same `:check_resources` message the timer
sends, one sample at a time, each synchronized by a metrics call
(signal ordering makes it a barrier): exact violation count,
measured memory over the envelope, closed gate, and liveness at
violations 1-3, death at the 4th, exactly four `quota_violation`
records, no `kill_child` call in the trace window, sibling
untouched. Nothing is skipped, quarantined, or weakened; the
measurement, verdict, gate, and self-stop stay the child's own,
and that the timer fires at all rests on the other cadence-driven
hog tests. Proof, one host, disposable copy (disclosed pinned
Hex/Rebar/dependency staging, then offline, no GitHub host):
26/26 targeted runs and 3/3 full core runs green (1 doctest + 635
tests, 0 failures, 1 excluded) — no stability claim beyond those
runs. Also corrected: `RUN.md` section 6 success stdout is exactly
two lines, the shutdown command's JSON then the confirmation
(earlier entries saying the confirmation alone were inexact), and
the docs exit-code harness shutdown stub now prints that JSON
shape and asserts both lines exactly (56/56 scenarios, docs lint
41 blocks, harness tests 9/9).

## Unreleased — bundled suites re-run + section-6 real-daemon recheck (2026-12-11)

Verification only, no product behavior change. In a disposable copy
(disclosed pinned Hex/Rebar/dependency staging and Ubuntu PostgreSQL
16.16 packages, then offline; no GitHub host, poll, token, or LLM):
ledger standalone 438/438, kernel Go 84 tests + 30 subtests (vet
clean), webhook 18 + 5 subtests (vet clean), Python suites
25+8+12+7+16+9, docs lint 41 blocks, exit-code harness 56/56, and a
clean offline production release. `mix hex.audit` at
2026-12-11T10:45–10:46Z found no retired or security advisory
packages on the fleet (test/dev) or ledger (test) locks; a counts-only
secret-shaped grep of kit and release found no real secret (fixtures
and mechanisms only, plus the disclosed ephemeral cookie in the
disposable daemon log). The fleet full core was **not green**: 1
doctest + 635 tests, 1 excluded, with the known timing test
`bar (b')` failing both full runs and passing alone — still not
claimed stable. The section-6 redirection got its real-daemon walk:
disposable PostgreSQL 16.16 on loopback, observe/default-off at
86,400,000 ms, 8/8 verify, then the section-6 block verbatim — rc 0,
empty stderr, no ERROR line, pid and socket gone. One minor:
stdout carries the shutdown JSON before the confirmation line, so
`RUN.md`'s "only the confirmation line" is not exact.

## Unreleased — rehearsal-12 minor + stubbed exit-code harness (2026-12-11)

Docs and a maintainer harness only, no product behavior change.
Docs-alone rehearsal 12 walked the exit-code fixes scripted-operator
style (74 fresh-shell blocks/commands, 0 unexpected exit codes,
8/8 at every boot, anchored backup/restore, a clean offline
rebuild; no major) and found one minor: section 6 shutdown printed
the silent socket's "not answering" error to stderr on complete
success, 5/5, though it exited 0 — a log-scraping operator could
misread success as failure. The silent-socket probe's output is now
discarded (`>/dev/null 2>&1`); success is the confirmation line
alone, and no pid, a refused shutdown, still running, and a socket
something still answers each keep their own plain stderr message
and non-zero exit. Code unchanged: the recipe, not
`fleet-control`, wanted that silence.
`tools/check_docs_exit_codes.py` ships the rehearsal's discipline in
the only safely disposable form: it extracts every fenced block
from the four operator docs, requires each to be registered in
order by anchor (a new, moved, or missing block fails and is not
run), runs the 18 key blocks verbatim against stubs in fresh
disposable directories with an empty environment and a closed PATH
(scenario stubs plus the few named real coreutils; anything else is
not found), and refuses the other 23 with their reasons printed —
apt, Docker, Postgres backup/restore, useradd, systemd enable,
placeholders, `run-once`, single commands, the exploratory
`exit last` block. 56 scenarios script success and each failure
outcome (shutdown clean with empty stderr / zombie / no pid /
failed status with valid JSON / refused / still running / still
answering, readiness ready/retry/NOT READY with and without a log,
guards, accumulator, chains stopping, `set -e` subshells, empty
secret prompts, fixture refusal, grep absent/present/missing,
restore modes, systemd up/down, the stop drill); an unscripted stub
call exits 99 and the `sudo` stub dispatches only to `systemctl`.
Limits in its docstring: stubs prove shell logic against scripted
answers, never the real commands; no daemon, Postgres, network, or
GitHub; not a sandbox for untrusted documents, not an installer,
not a rehearsal substitute. Tests: harness 9/9 (shipped docs
56/56, registry, safety scan, unregistered/unsafe refusal, closed
PATH, and mutations reintroducing the rehearsal-12 stderr leak and
a masked readiness failure both caught), docs lint 41 blocks clean
and 16/16, existing Python suites green. Kit 465 files. The
redirection has **not yet had a real-daemon walk** — a targeted
section-6 recheck, or the next rehearsal, is owed.

## Unreleased — rehearsal-11 minors + exit-code docs lint (2026-12-11)

Docs and a lint only, no product behavior change. Docs-alone
rehearsal 11 ran every block in a brand-new shell (59 block runs;
the restore block in a fresh shell at cwd `/` with zero carried
variables, 8/8 five times, no major) and found three minors:
section 4 bundled the optional GitHub-token prompt into the
password block, so a literal paste forced a prompt and Enter
would write an empty token line; section 6 shutdown exited 1 on
complete success (the final silent-socket `status`, and the same
family in section 8's `grep -c` printing 0); section 5 readiness
could exit 0 on `NOT READY` when the log `tail` succeeded. The
token is now its own optional block — the password block is the
whole no-token path, an empty token answer is refused, and the
docs say the feed treats only an absent token as
unauthenticated (code inspected, unchanged). Shutdown judges the
silent socket in a condition and exits 0 only on pid-gone plus
silent, non-zero on no pid, a refused shutdown, still running
(the old block could exit 0 there, a passing `status` masking
it), or a socket something still answers, with `pipefail` in the
pid capture; readiness exits non-zero on `NOT READY`; the
anchored drill's absence check is a `grep -q` verdict that keeps
exit 2 a failure. Auditing the rest found the same classes
throughout: sequences whose exit code was only the last
command's (config, build, Postgres, env, drill config, systemd
setup — now `set -e` subshells; a failed migration could start a
daemon, a failed stop could be followed by `run-once`, a passing
chain could mask a failing `verify` — now an `&&` chain or an
accumulator that runs both checks), a fixture guard whose
unexpected success was masked, a readable journal masking a dead
service, `systemctl is-active` exiting non-zero on the wanted
`inactive`, a failed env source still setting `$REL`, and menus
pasted as sequences (TOOLCHAIN's `--all` failing a healthy
pre-build host, anchor prefix/exact, digest windows, the optional
restore anchor — now separate blocks; OBSERVE's exploratory greps
declared `exit last`). `tools/check_docs_shell.py` now also
checks exit-code shapes statically: no `grep -c`, `|| true`,
unpaired `|| echo`, pipeline without `pipefail`, `set -e` outside
a subshell, bare expected-failure command, or unconditional
non-zero ending; failure messages paired with `false`/non-zero
`exit` per branch; a top-level block is one command, a chain, a
`set -e` subshell, a control structure, an accumulator, or a
declared `exit verdict|last`. Its docstring states the limits —
shapes, not general shell semantics; control-body sequences,
commands that exit 0 on failure, and inline prose are outside
it. Tests: lint 16/16, 41 blocks clean and `bash -n` clean, 11
mutations of the shipped docs reintroducing each defect class all
fail the lint, the corrected snippets extracted verbatim and run
against stubs in a disposable directory (32/32 exit codes: every
shutdown outcome, readiness, grep absent/present/missing,
accumulator, fixture, token, source, build, systemd, stop drill),
existing Python suites green. No daemon, network, or GitHub
contact; the fixes are **not yet docs-alone rehearsed** —
rehearsal 12 is owed.

## Unreleased — rehearsal-10 minors + fresh-shell docs lint (2026-12-11)

Docs and a lint only, no product behavior change. Docs-alone
rehearsal 10 walked the corrected section 8 (anchored
backup/restore with a correct manifest, pre-checkpoint adoption;
functional pass, no major) and found two minors: the restore
block never set `$BACKUP`, so the normal disaster case — a fresh
shell or a new host — failed closed at the checksums and left the
operator to infer it; and the section 8 drill as written never
created a standing stop, while the general recipe says to confirm
one survives and `OBSERVE.md`'s stop drill includes a `run-once`
section 8 forbids for drills. The restore block now names
`$BACKUP` itself; the anchored leg creates the stop while the
daemon is up (`stop rehearsal-restore-drill`, no `run-once`, no
lift) and requires the restored instance to show
`"stopped": true` with 3 entries. `tools/check_docs_shell.py`
(stdlib, reads files, runs nothing) now lints every fenced shell
block in `RUN.md`, `SETUP.md`, `OBSERVE.md`, and `TOOLCHAIN.md` as
if pasted into a fresh shell: each variable read must be set
earlier in the block, guarded with `: "${VAR:?...}"`, or named in
a `# docs-lint: carried|sourced` declaration (an unread
declaration fails too). On the unmodified docs it found 20 gaps in
32 blocks — `$BACKUP`, the backup block's `$KIT` read before its
own guard plus its four sourced `PG*` names, `$NEW_ROOT`, and
carried `$REL`/`$KIT` across the operator recipes — with no false
positives on loop/read variables, single-quoted awk, comments, or
quoted heredocs; all are now set or guarded, the restore-modes
block chained to its guard with `&&` so it cannot chmod the wrong
directory. Digest file mode is stated as unpromised (invoking
umask; the 0700 directory is the protection), and the digest
date placeholders no longer parse as shell redirections. Limits
in the lint's docstring and `RUN.md`: fenced blocks and named
variables only — not inline prose, working directory, or the
exported environment a command needs but never names — and an
interactive shell refuses only the guarded command. Tests: lint
12/12 (fixtures plus the shipped docs), all 32 blocks `bash -n`
clean, guards proven to refuse in a fresh shell, existing Python
suites green. No daemon was run for this change and the fixes are
**not yet docs-alone rehearsed** — rehearsal 11 is owed.

## Unreleased — rehearsal-9 section 8 defects (2026-12-11)

Docs only, no product behavior change. Docs-alone rehearsal 9
passed all four drill variants and the anchored backup/restore
leg, and found one major: the backup manifest recipe said
`sha256sum fleet/mix.lock`, kit-root-relative, so from a drill
root (no `fleet/`) the block exited 0 with `mix_lock_sha256=`
silently empty — a manifest identifying no release. RUN.md
section 8 now distinguishes instance root from `$KIT` (the same
directory normally, different in a drill), hashes
`$KIT/fleet/mix.lock` with no pipeline to mask a failure, and
runs the whole backup as one fail-closed subshell that captures
and checks every manifest field before creating anything (the
manifest also records `pgdatabase`); restore checks
`mix_lock_sha256` and `start_erl` against `$KIT` before restoring
anything. Minors: the restore database is named explicitly
(`$RESTORE_PG*`; a drill's fresh database is never `vaos_fleet`)
and the env rewrite lists every key that must change,
`PGDATABASE` included; the fresh-root shapes are stated (normal:
same kit built there; drill: bare root, no kit inside), the
recipe creates the root and refuses one already holding
`state/`; the expected fixture-creation line is given for all
four variants. Proven in a targeted disposable check (disclosed
Ubuntu-only Postgres debs and Hex/Rebar + locked-deps staging,
then proxies stripped and `HEX_OFFLINE=1`, zero GitHub contact)
that extracted the corrected backup/restore blocks from RUN.md
and executed them: normal kit-root and drill-root backups with
correct manifests, missing-`mix.lock` and empty-field aborts
creating nothing, a manifest-mismatch restore refusal, restore
into a nonexistent bare root and different database with
byte-identical snapshot/audit and 8/8 verify, and all four
creation lines matching the docs. Bounds: this test VM, extracted
Postgres 16.16 loopback, observe, no cycle/poll/systemd/reboot
claim, and the fixes are **not yet docs-alone rehearsed** —
rehearsal 10 is owed.

## Unreleased — disposable rehearsal fixture + rehearsal-8 minors (2026-12-11)

Docs-alone rehearsal 8 passed every leg the docs gave a recipe
for and found the exact legs section 8 is proudest of —
belief-data backup/restore, snapshot anchoring, both adoption
successes — unreachable docs-alone: no operator recipe created
belief or legacy state, and the docs rightly forbid hand-editing
a checkpoint or forging a snapshot. `bin/fleet-control
rehearse-fixture <anchored|pre-checkpoint|unanchored-snapshot|
unanchored-format1>` now ships that drill (RUN.md section 8),
disposable-only by construction: the only argument is a
whitelisted variant, beliefs and records are fixed and invented
(first audit record `rehearsal_fixture`; three active beliefs,
one rewritten, plus a tombstone), and it refuses unless an
explicit inline opt-in, one `vaos-rehearsal-*` repository,
observe/off categories, a 24-hour-or-longer interval, no token,
key, grant, trigger, bus, admission/trust flag, or remote
distribution, the daemon down, a completely empty audit
directory with no checkpoint, and an empty belief database all
hold. It deletes, overwrites, and adopts nothing; legacy states
are created from scratch in that empty instance, never derived
from existing state. The guards are against accident and casual
misuse, not a hostile host owner, who already holds release
`eval` and the state files. Minors from the same rehearsal:
section 8 restore gives the symbolic chmod (`tar -p` under a
setgid parent measured 2700; numeric `chmod 700` preserves
setgid); `--help` explains `adopt-continuity-snapshot`;
`adopt-audit-checkpoint` now refuses `:daemon_running` while the
control socket answers, documented and tested. Proven in a
disposable copy (disclosed Ubuntu-only Postgres debs and
Hex/Rebar + locked-deps staging, then proxies stripped and
`HEX_OFFLINE=1`, zero GitHub contact): fixture tests 5/5,
targeted 39/39, full core 1 doctest + 635 tests, 0 failures,
1 excluded, and a release proof of all four variants — anchored
backup/restore with belief data under a setgid parent,
pre-checkpoint adoption refused socket-answering then adopted,
format-2 and format-1 unanchored snapshots adopted and restored
from the file alone, 8/8 verify at every boot. Bounds: this test
VM, extracted Postgres 16.16 loopback, observe instances, manual
daemon, no cycle/poll/systemd/reboot/14-day claim, and the drill
itself is **not yet docs-alone rehearsed** — rehearsal 9 is owed.

## Unreleased — audit-anchored continuity snapshot (2026-12-11)

Format 2 validated shape, not provenance: a hand-forged
well-shaped `belief-state.bin` with high stamps would have
merged. The writer now anchors every snapshot in the
hash-chained audit record — a `belief_state_snapshot` entry
holding only SHA-256, format, entry and byte counts, and
origin, never belief content — intent-first (temp file
fsynced, anchor appended synchronously, then the atomic
rename), so no legitimate crash bricks or leaves an
unanchored file; restore accepts any anchored hash, not
only the latest, and rollback to an older anchored snapshot
is the stated price (it merges to nothing against a current
database). An unchanged store writes no snapshot and no
anchor. Boot hashes the file before decoding a byte:
unanchored or anchor-mismatched bytes (forged, corrupt,
truncated, another instance's) are refused undecoded and
recorded, the daemon boots from Postgres, and there is no
disable flag. A pre-anchoring file is not silently blessed:
with the database current the first pass rewrites and
anchors it; when the file is the only copy,
`bin/fleet-control adopt-continuity-snapshot` (daemon down,
refuses while the control socket answers, chain and
checkpoint verified first, shape validated, origin
`adopted`) is the one-time path, and it refuses when any
snapshot anchor already exists. Proven in a disposable copy
(disclosed Ubuntu-only Postgres debs and Hex/Rebar +
locked-deps staging, then proxies stripped and
`HEX_OFFLINE=1`, zero GitHub contact): targeted 55/55, full
core 1 doctest + 630 tests, 0 failures, 1 excluded, and a
release proof — anchored seed with an unchanged rewrite
writing nothing, a forged high-stamp file refused
`:snapshot_anchor_mismatch` with the database readback
identical, a wiped freshly migrated database restored
exactly from the anchored file including the tombstone,
stable again, and a format-1 upgrade instance refused
unanchored, adoption refused daemon-up and on second use,
adopted daemon-down, restored, stable; 8/8 verify at every
boot. Bounds: this test VM, extracted Postgres 16.16
loopback, observe instances, eval-seeded beliefs, single
`nonode@nohost` identity, crash windows constructed not
killed, same-host rewrite of audit + checkpoint + snapshot
caught only by the operator-held off-host anchor, no
cycle/systemd/reboot/14-day claim.

## Unreleased — format-2 continuity snapshot (2026-12-11)

`belief-state.bin` was format 1: active beliefs plus a wall
clock, so a file-only restore lost tombstones, stamps, the
version clock, the delta index, and both counters, and its
re-assertion could resurrect a tombstoned belief or clobber
a newer database write. The writer now writes format 2 —
the store's complete persisted state, exactly the shape its
database snapshot row carries, nothing invented and no
session state — and restore is the store's own semantics,
atomically: a pristine store under the snapshot's node id
adopts it verbatim; every other case merges by
last-writer-wins decisive stamps (newer tombstone kills an
older active copy, newer active copy survives, learned
entries appended to the local delta index, clock merged by
maximum, write version raised past reuse, extra database
ids never deleted); equal stamps carrying different
entries, and corrupt/truncated/trailing/unknown-format/
malformed files, are refused whole and recorded, with no
disable flag and no partial apply. A restore that would
change nothing is still a silent no-op. Format-1 files
still restore active-only with exactly their old semantics
until the first pass rewrites them. Proven in a disposable
copy (disclosed Ubuntu-only Postgres debs and Hex/Rebar +
locked-deps staging, then proxies stripped and
`HEX_OFFLINE=1`, zero GitHub contact): targeted 30/30, full
core 1 doctest + 627 tests, 0 failures, 1 excluded, and a
release proof — three boots at identical version/index 6,
1,494-byte snapshot row, and audit count apart from one
intentional stop, then a wiped, freshly migrated database
restoring from the file alone with exported-state hash and
snapshot-row term strictly equal to the original including
the tombstone, 8/8 verify at every boot, stable again.
Bounds: this test VM, extracted Postgres 16.16 loopback,
observe instance, eval-seeded beliefs, single
`nonode@nohost` identity, no cycle/systemd/reboot/14-day
claim.

## Unreleased — idempotent boot belief restore (2026-12-11)

Every daemon boot used to re-assert `belief-state.bin` even
when Postgres already held it: one `belief_state_restored`
record, fresh write stamps, and a delta index (and snapshot
row) that grew with restart count. `Continuity.restore_snapshot/1`
now skips only exact coverage — every file entry active in the
store with strictly equal value and confidence — writing
nothing and recording nothing. Content is the only comparison
the format-1 file supports (active beliefs plus a wall clock;
no version, stamps, or tombstones), so empty or unreadable
database, a missing or tombstoned entry, and any value or
confidence difference all take the previous full re-assertion,
corrupt files still fail recorded, and extra database beliefs
or tombstones are never deleted. The fleet boot op now also
polls the restore worker's finished flag, since a cold or
already-current boot writes no record to wait for. Proven in a
disposable copy (disclosed Ubuntu-only Postgres debs and
Hex/Rebar + locked-deps staging, then proxies stripped and
`HEX_OFFLINE=1`, zero GitHub contact): targeted 25/25, full
core 1 doctest + 624 tests, 0 failures, 1 excluded on rerun
(one unrelated timing failure first run, green alone and on
the rerun), and a release proof — four boots at identical
version/index 5, 1,466-byte snapshot row, and audit count
apart from one intentional stop, then a wiped, freshly
migrated database restoring the exact active beliefs from the
file alone and stable again, 8/8 verify at every boot. Bounds:
this test VM, extracted Postgres 16.16 loopback, observe
instance, eval-seeded beliefs, no cycle/systemd/reboot/14-day
claim; a file-only restore returns active beliefs only, not
tombstones, stamps, or counters.

## Unreleased — belief-data backup/restore proof (2026-12-11)

Docs only. RUN.md section 8 and FINALIZATION.md no longer call
belief-data restore unproven: a local disposable proof seeded
three active beliefs plus a tombstone through the shipped
BeliefSet write-through and Continuity snapshot seams (no cycle,
no GitHub), backed up by the section-8 recipe, and restored into
a fresh root and PostgreSQL 16.16 cluster with byte-identical
snapshot row, belief-state.bin, audit, and checkpoint before
boot, then 8/8 verify twice. Bounds: this test VM, extracted
Postgres, release copied not rebuilt for the restore root, no
cycle/systemd/reboot/14-day/encryption/off-host claim.

## Unreleased — setgid exact modes + finalization audit (2026-12-11)

Docs-alone rehearsal 6 passed all functional key checks and reported
one exact-mode minor: under a setgid parent the daemon log directory
was 2700 (numeric shell `chmod 700` preserves a directory's setgid
bit) and state subdirectories 2770, with no group/other access
through them. Fixed in the kit only: the log directory and known logs
are set symbolically (`a-st`) to exactly 0700/0600 or the daemon
start refuses, foreground/systemd unchanged; the installer sets
`state/` and every state subdirectory exactly 0700; an audit or
digest directory the code itself creates is exactly 0700, an existing
one is the operator's and is neither re-moded nor refused; RUN.md's
backup recipe uses the symbolic form. Proven in a disposable copy
(disclosed Hex/Rebar + locked-deps staging, then proxies stripped and
`HEX_OFFLINE=1`, zero GitHub contact): installer 12/12, targeted
39/39, full core 1 doctest + 622 tests, 0 failures, 1 excluded, and
a setgid-parent simulation. No docs-alone rehearsal of this fix yet.
The same leg audited `FINALIZATION.md` claim by claim against the
local receipts and corrected the stale scope: rehearsals 4–6, the one
real single-page observe poll and the rate-limit stop on multi-page
selection, test hermeticity, 138 current `fleet/lib` files against
the 129/297 extraction measure, the timing test's later green runs
(still no stability claim), and the burned upstream kernel secret as
an owner-gated item. No sale, legal, pricing, deployment, or
install-time claim changed or added.

## Unreleased — rehearsal-5 minors: daemon log, socket, pid, scope (2026-12-11)

Docs-alone rehearsal 5 passed and reported four minors; all four
are fixed here, in the kit only. (1) Daemon mode's
`tmp/log/run_erl.log` — where run_erl records the full BEAM
command line, `-setcookie` included (ephemeral and authorizing
nothing in the default none mode, a real cookie if one was
supplied or the dangerous opt-in taken) — is now disclosed in
RUN section 5 as sensitive, and a daemon start runs under
`umask 077` (`rel/env.sh.eex`, daemon commands only; foreground
keeps the operator's umask), tightening a log directory or known
log files left wider by an earlier version to 0700/0600 or
refusing to start. The verify recipe names `run_erl.log` too,
with the bound stated: `--log` checks the control secret's bytes,
never the release cookie, so a PASS does not make the file safe
to share. (2) A clean shutdown now removes the control socket
file it bound: `Cybernetic.FleetControl` traps exits so
supervisor shutdown reaches `terminate/2` (a dead acceptor stops
the pair for restart, never a deaf server), and removal matches
device and inode, so a replacement at the path is never deleted;
a killed daemon's stale socket is still cleared and rebound at
boot. (3) RUN section 6's shutdown recipe fails plainly, shutting
nothing down, when the captured pid is empty, non-numeric, or
zero-led, instead of waiting on `/proc//stat`. (4) Stop records
now carry `scope: "fleet"` like lifts always did — both are
fleet-wide, there is no per-repo stop; readers key on the record
type, so an earlier scope-less stop stands unchanged and the
digest leaves its scope empty. Proven locally in a disposable
copy, proxies stripped and `HEX_OFFLINE=1` after disclosed
Hex/Rebar + locked-deps staging, zero GitHub contact: targeted
42/42, full core 1 doctest + 620 tests, 0 failures, 1 excluded,
a tiny Mix release daemon showing 0700/0600 fresh and tightened
from 0755/0644, and the section-6 recipe extracted verbatim
refusing six bad pid shapes and completing on a disposable
process. Bounds: no full kit daemon/Postgres boot in this leg
(the socket mechanism is proven under a supervisor, the log
modes on the same Mix release script), no systemd/reboot/14-day
claim.

## Unreleased — exqlite offline build, interval and shutdown docs (2026-12-11)

Docs-alone rehearsal 4 found the first-build disclosure omitted a
real fetch: exqlite 0.44.0 (transitive via the ledger) defaults to
downloading a precompiled SQLite NIF from a GitHub release at
compile time. Verified against the locked package source (its
`make_force_build` reads `Application.get_env(:exqlite,
:force_build, false)`; no env-var form), the kit now ships
`config :exqlite, force_build: true` in `fleet/config/config.exs`
for every environment, `cc`/`make` are required in `TOOLCHAIN.md`
and the checker, and RUN/SETUP/TOOLCHAIN/fleet README/ledger
provenance disclose the removed fetch, unpinned Hex/Rebar
installers, and lockfile-pinned-not-vendored deps (no fully
offline first build without seeded caches). The vendored ledger
snapshot stays upstream-unchanged; standalone ledger builds need
the same line in their own config. Also: RUN section 1 and SCHEMA
document changing `SDLC_FLEET_INTERVAL_MS` (`--interval-ms` at
generation or edit the env line, positive integer, restart to
apply, first pass one interval after boot), and RUN section 6
proves shutdown by the daemon's exact pid (captured before
shutdown, /proc wait with zombie handling, kills nothing; systemd
via is-active/MainPID), not a silent socket. Proven locally in a
clean disposable copy, proxies stripped and `HEX_OFFLINE=1` after
disclosed Hex staging, zero GitHub contact: local
`CC sqlite3_nif.o / CC sqlite3.o / LD sqlite3_nif.so`, prod release
exit 0, NIF opened `:memory:`, targeted fleet tests and the Python
checker/config suites green. Bounds: no apt/Docker/systemd/reboot
proof in this leg, no daemon boot, no install-time or 14-day claim.

## Unreleased — off-host audit anchor, no sender (2026-12-11)

The checkpoint below cannot catch a consistent rewrite of both
local sides; the operator's own copy now can.
`bin/fleet-control anchor` (daemon up or down, no tree, nothing
written or sent) verifies chain plus checkpoint and prints one
deterministic line, `vaos-fleet-audit-anchor:v1:<seq>:<hash>`,
to keep where the host cannot write; empty, corrupt, or
mismatched chains print no anchor. `verify-chain --anchor
<line>` requires it in addition to full chain/checkpoint
verification, by default as a verified prefix (the chain may
have grown), with `--exact` requiring it to still be the head.
Consistent truncation is `:audit_behind_anchor`, a consistent
rewrite `:anchor_mismatch`, growth under `--exact`
`:audit_ahead_of_anchor`, and anything not exactly the printed
form `:malformed_anchor`, never echoed. The digest carries no
anchor, deliberately: it never re-verifies, may be windowed or
forensic, and lives on the same host. The hash is not a secret;
its off-host integrity is the value, and boot does not read it.
Proven locally: targeted 44/44, full core 617 tests 0 failures,
and a disposable prod release where local verification passed a
consistent truncation and a consistent four-entry rewrite and
the held anchor caught both, then the exact restore verified
8/8 with the standing stop. Bounds: a prefix anchor says
nothing about later entries beyond chain/checkpoint, omitted
records stay invisible, and an anchor the attacker can alter
proves nothing.

## Unreleased — durable audit head checkpoint (2026-12-10)

The boot gate below could not see a cleanly deleted tail or a
wholesale internally-consistent rewrite; now it can. Every audit
append fsyncs the line, then atomically replaces a 0600 head
checkpoint outside the audit directory
(`<audit_dir>.head-checkpoint.json`, `{version, seq, head_hash}`
only — a state file, not Postgres, because the gate runs before
the Repo). Boot and `verify-chain`/`verify` (still 8 checks)
require the checkpoint to be a verified prefix of the chain in
the same single pass: audit ahead is the crash window and boot
advances the checkpoint; truncation, rewrite, same-sequence
different hash, deleted chain start, and missing, corrupt,
non-regular, unreadable, or group/other-writable checkpoints
refuse production boot, no disable flag. A pre-checkpoint
instance refuses until the one-time daemon-down
`bin/fleet-control adopt-audit-checkpoint`, which verifies the
whole chain first and refuses if a checkpoint exists. The
installer sets `state/` 0700, and RUN.md section 8 backs up and
restores audit and checkpoint as one consistent pair. Proven
locally: targeted 40/40, full core 613 tests 0 failures, and a
disposable prod release (PostgreSQL 16.16, observe/default-off,
no cycle) where truncation and rewrite refused boot with no
socket or process, adoption and prefix recovery worked, and the
valid restore verified 8/8 with the standing stop. Honest
bounds: a same-host attacker who can write both sides can rewrite
both, omitted records stay invisible, Erlang stdlib has no
directory fsync, and appends cost two fsyncs.

## Unreleased — audit-chain boot gate (2026-12-10)

Production boot now refuses a corrupt audit chain, closing the
limit the backup/restore rehearsal disclosed below.
`Cybernetic.BootGate` re-verifies the audit JSONL with the same
`Cybernetic.Audit.Log.verify_dir` behind `bin/fleet-control
verify-chain` — last in the gate, before any child starts, so no
database pool, fleet, audit log, or control socket ever runs on a
bad chain. Missing, empty, and valid chains boot; hash mismatch,
truncated/non-JSON lines, malformed entries (a plain
`:invalid_entry` now, not a crash), sequence and `prev_hash`
breaks within or across files, anchor root/count mismatches,
unreadable files, and an unanchored past day refuse. The single
exemption is the state boot recovery is designed for: the newest
non-empty past-day file left unanchored by downtime across
midnight, which recovery anchors on boot (strict `verify-chain`
still reports it daemon-down). No disable flag — restore from
backup or start fresh, never edit entries. Daemon boot only:
`verify-chain`, `bin/migrate`, and `bin/digest` stay usable on a
corrupt chain. Errors carry reason, sequence, and file name only.
Proven locally: targeted 34/34, full core 607 tests 0 failures,
and a disposable prod release against extracted PostgreSQL 16.16
(invented repo, observe/default-off, no cycle) where a one-byte
edit and a truncated last line each refused boot with no socket
or process left, and the restored audit verified 8/8. Boot
re-hashes the whole chain; omitted records and a wholesale
rewritten chain remain invisible, as before.

## Unreleased — backup/restore recipe (2026-12-10)

Docs only; no product code change. RUN.md section 8 is a locally
rehearsed backup/restore recipe for an observe instance: stop the
daemon, `pg_dump -Fc`, tar of config/env/`state/` (socket
excluded), a release-identifying manifest, and SHA256SUMS at
0700/0600 — the backup contains the database password, any
GitHub token, and the control secret, so encrypt it before it
leaves the host and never commit or share it. The rehearsal
restored into a fresh root and fresh PostgreSQL 16.16 cluster on
a different port with byte-identical audit/digest/config, 8/8
verify twice across a restart, and the standing global stop
preserved. Corruption fails plainly at `sha256sum -c`,
`pg_restore --exit-on-error`, and pre-boot `verify-chain`, but
the daemon itself still boots on a corrupt chain and only
reports it in status — the recipe says so and makes the pre-boot
check mandatory. No cycle ran, so belief data restore is
unproven; no reboot, 14-day, container, encryption, or schedule
claim.

## Unreleased — toolchain reproducibility (2026-12-10)

Docs and a checker only; no product code change, no download or
external fetch of any kind. `TOOLCHAIN.md` pins the measured proof
versions (OTP 27.3.4, Elixir/Mix 1.18.4, Python 3.12.3, PostgreSQL
16.16, cc 13.3.0, GNU Make 4.3, Hex 2.8.0, Rebar3 3.28.0, Go 1.27.3
optional) against the declared floors (fleet Elixir `~> 1.18`,
ledger `~> 1.17`, kernel `go 1.25.0`, webhook `go 1.23`; no Node, no
declared Python version), and `tools/check_toolchain.py` verifies a
host offline — never installs or downloads, floors plus deviation
warnings by default, `--strict` for the exact proven pins, with
stub tests. RUN.md's apt Postgres recipe is no longer called the
tested route: the proofs ran extracted 16.16 binaries on loopback,
and apt/Docker/toolchain installs remain unrehearsed. No toolchain
checksums ship and none were verified; no `.tool-versions` (the
plugin string is unverified here); Hex/Rebar installers stay
unpinned and dependencies stay lockfile-pinned, not vendored.

## Unreleased — test hermeticity (2026-12-10)

Tests and docs only; no product code change, no external contact.
Static audit of every shipped suite (fleet Elixir, config/installer
Python, webhook Go, bundled ledger/kernel). The repo-spec fleet
test now swaps only the normalized entries' target feed for an
offline stub before any pass (real normalization, all assertions
kept), so it no longer polls the real GitHubFeed. The test helper
no longer probes AMQP, DNS, or PostgreSQL, no longer starts the
Repo by default, and ambient keys/services never auto-enable
real-contact tags: `:amqp_required` (the one shipped live test),
`:db_required`, `:requires_non_wildcard_dns`, and
`:skip_if_no_api_keys` are excluded by default and run only with
explicit operator approval via `--include` (exact command and
rate-limit warning in fleet/README.md, Tests).

## Unreleased — scheduler timer proof (2026-12-10)

Test and docs only; no product code change, no GitHub contact.
A regression test in `fleet_test.exs` proves, with an injected
stub feed, that the timer's first pass runs one interval after
boot (not at boot), a subsequent pass follows, observe cycles
admit and dispatch nothing, and a global stop blocks a later
timer pass without calling the feed again. A disposable
production release (invented repo, observe/default-off,
20-second interval, loopback PostgreSQL) with an authenticated
global stop placed before the first tick then recorded two
`fleet_pass` records with `global_stop: true` 20.001 s apart,
zero cycles/admissions, verify 8/8, chain and digest clean.
That proves production timer arming, cadence, and stop; an
unstopped production timer cycle remains unproven here because
it would contact GitHub (the feed origin is hardcoded, and no
insecure base-URL override was added).

## Unreleased — systemd docs brought current (2026-12-10)

Docs only; no unit or product behavior change. RUN.md §7 and
FINALIZATION.md no longer call the dedicated-user/systemd
recipe unrehearsed: it passed 2026-12-10 in a local disposable
proof (test VM, systemd 255, `/var/tmp` root not `/opt`,
dedicated system user, disposable loopback PostgreSQL 16.16 —
not `postgresql.service` ordering, not a container), including
enable, journal, verify 8/8, restart persistence, clean
authenticated stop, crash auto-restart, and DB-down refusal.
Reboot survival was not tested (enable symlink only). RUN.md now
also says the initial `systemctl status` command line can show
the release's ephemeral `--cookie` value (distribution `none`,
ephemeral, never used) and that `is-active` is not readiness
(`Type=simple`; the control socket is). Stale present-tense
rehearsal scope in FINALIZATION.md updated to the later local
docs-alone rehearsal 3, with its limits; dated history kept as
history. Verify each step on your host; test reboot there.

## Unreleased — RUN log path (2026-12-10)

`bin/fleet-control verify --log` relative paths now resolve in
the operator's invocation directory, not the release bin
directory the wrapper changes into, so RUN.md's relative `$REL`
command works as written. Regression test in operator checks.

## Unreleased — audit coordinates (2026-12-10)

Local kit only; nothing enabled or deployed; coordinates only
(no candidate archive, search, selection, self-editing, new
roles, admission change, or lineage projection).
`Cybernetic.Audit.Coordinates` (moduledoc = record/field map):
category/work records (dispositions, accepted/denied/
dead-lettered/duplicate, patch gated, worker records, EOS
completion, coder accounting transitions) carry `accept_mode`
(configured FINAL category — a fixed-kind rule that moves the
kind no longer leaves the candidate's mode behind),
`effective_mode` (off stays off; auto only with admission
explicitly enabled and no stop, clamped to observe in intake
without an admission road), and `tool_grants` from the live
ChildS5 envelope. `sdlc_cycle` carries per-kind
`accept_modes` + `admission_enabled`. There is no per-tool
node grant list, so none is fabricated: `magg_management`
granted/none, `magg_backend` default-ceiling-unenumerated,
`non_magg` outside the gate, all `unknown` with no readable
envelope; observed `tool` stays separate. The unwired GitHub
MCP adapter records its closed read-tool ceiling. Improvement
candidate records carry deterministic `candidate_id`
(`cand:v1:` + full SHA-256 of node/type/key/change, canonical
length-prefixed encoding; replay-stable, old persisted windows
derive it, lost change unknown) and `parent_candidate_id:
"unknown"` (no candidate derives from another).
Fleet/telemetry/supervision/stop records are not stamped.
Digest allowlists the fields by value (fixed vocabulary,
well-formed candidate ids), adds an improvements section, and
old records read as nil/unknown. Tests locally: full core
1 doctest, 598 tests, 0 failures, 1 excluded (known timing
bar passed this run; not a stability claim), config 33,
installer 11, prod release exit 0, disposable release digest
over new+old records.

## Unreleased — placeholder guard + operator checks (2026-12-10)

Local kit only; nothing enabled or deployed. The unedited example no
longer validates, installs, or boots (rehearsal-2 defect 1): exact
shipped placeholders, case-insensitive, no substring rule — logins
`example-owner`/`your-login`/`owner-login` (including as a repo's
owner segment), `example-provider`/`example-model`, reserved
`example.com`/`.net`/`.org` kernel hosts — fail the JSON validator
(so the env generator and installer too), production boot hand-set in
any fleet owner/repo env variable (`Cybernetic.Placeholders` +
`BootGate`, raw env), and enabled admission config. A real owner's
repo literally named `example-repo` passes; an empty fleet passes.
Operator checks are now a command, not assertions:
`bin/fleet-control verify --log PATH` (repeatable `--log`) prints one
PASS/FAIL line each for status, default-off/observe interpretation,
audit chain from disk, daemon-pid TCP listeners (`/proc`), epmd/4369,
socket/parent modes, secret-file mode, and secret absence from
audit/digest/named logs (value never printed), non-zero on any
failure, nothing skipped; `verify-chain` runs the chain alone, daemon
up or down. No distribution or RPC. Control refusals (dead socket
included) print one plain error line and exit non-zero — no stack
trace. Doc defects fixed: stale `Fleet.run_once()` name, duplicated
`state/evidence`, hard-coded digest dates, tangled SETUP boot-refusal
wording. Not attempted: systemd/Docker/Postgres-recipe and toolchain
reproducibility. Tests locally: targeted control/boot/operator/
production 37/37, full core 591 tests with only the known recursive
timing bar failing, config 33, installer 11, prod release exit 0, and
a disposable empty-fleet daemon proof (placeholder boot refused,
verify 8/8 PASS, corrupt chain and missing `--log` fail plainly).

## Unreleased — stop/distribution hardening (2026-12-10)

Local kit only; nothing enabled or deployed. Erlang distribution is
off by default (`fleet/rel/env.sh.eex`): epmd is not started, the
release `rpc`/`remote`/`pid`/`stop` commands do not work, the shipped
`releases/COOKIE` is never used (ephemeral random cookie in none
mode), and `sname`/`name` are refused without
`VAOS_FLEET_REMOTE_DISTRIBUTION=explicit-dangerous-opt-in` plus an
operator-supplied cookie of at least 32 characters. Loopback-only
distribution was proven possible and rejected anyway: the Mix release
script passes `--cookie` on the BEAM command line, visible in local
process listings, and a distribution cookie is full RPC authority.
Control is now `bin/fleet-control` over an authenticated Unix socket
(`Cybernetic.FleetControl`): status/stop/lift/run-once/shutdown as
one HMAC-SHA256-signed JSON line per connection, secret read from a
0600 file the installer generates (never argv, socket, audit, or
errors), constant-time compare, ±60-second window, single-use
nonces, 0600 socket, whitelisted status (pid, fleet, default-off
flags, intake, stop state, chain summary), synchronous stop/lift
through the daemon's own hash-chained log, and a production boot gate
requiring the pair. The unauthenticated `FLEET_CONTROL` boot road is
removed (setting it refuses boot). A stop is checked before every
pass and at admission; an in-flight pass is not instantly cancelled.
Host root, the fleet user, and state-filesystem writers remain
outside the scope; a lost secret means an operator stop, rotation,
and restart — no backdoor. RUN/OBSERVE/SETUP/SCHEMA rewritten around
the socket (readiness, drill, systemd ExecStop). Tests locally:
control/env/boot-gate 20/20, full core 582 tests with only the known
recursive timing bar failing, config 29, installer 10.

## Unreleased — GitHub pagination (2026-12-10)

Local kit only; nothing enabled or deployed. The REST feed follows
GitHub's `Link rel="next"` for open issues/PRs (one list, PRs as
rows), 50 per page, bounded at 20 pages / 1,000 items, following
only a same-origin, same-path, same-state/page-size, exactly-next
URL so the token never rides to a response-invented address.
Completeness is exact or refused: bound hit, malformed or cyclic
link, duplicate across pages, exhausted rate limit, or any
mid-pagination error is a `feed_unavailable` cycle with the reason
recorded, never a truncated snapshot. Cycle audit and digest carry
`snapshot_items` and `feed_pages`. The unwired, default-off MCP
adapter treats a full 50-row page as unproven completeness and
falls back atomically to paginated REST. Verified locally against
a loopback stub (123 items / 3 pages, boundaries, malformed/cycle/
rate/duplicate/bound, paginated observe cycle with zero
admissions); full core 568 tests with only the known recursive
timing bar failing, config 29, installer 7, prod release exit 0.
Real GitHub untested.

## Unreleased — local digest delivery (2026-12-10)

Local kit only; nothing enabled, scheduled, sent, or deployed.
`bin/digest` (`Cybernetic.FleetDigest`, distinct from the trust-ledger
projection) reads the audit JSONL only and writes a deterministic
Markdown + JSON digest — Needs owner now / Health / Activity, counts
computed from the lists they summarize, would-acts with trigger
identity and recorded reason, admissions/gated, stop state as of the
window end, dead letters, errors and the 50-item poll limit named,
corrupt lines quarantined with count and location — into absolute
`VAOS_FLEET_DIGEST_DIR`, required only when the command runs, never at
daemon boot. Manual only: no scheduler, sender, LLM summary, or
network; live cadence/channel remains the owner's open ruling, and the
product default is manual plus a digest per batch review.
`--batch-review` adds the observe packet (per-category would-acts,
rules/versions, the spec's proposed >=5 threshold labeled a proposal,
misclassifications unknown without an operator marks file,
kill-criteria checks the record can answer, no auto-graduation).
Allowlisted scalar fields, secret-shaped values redacted, atomic
writes, byte-identical reruns over the same records. Verified
2026-12-10 locally: 11/11 digest tests, full core 559 tests /
0 failures (1 AMQP-tagged excluded), config 29, installer 7, prod
release `bin/digest` run against disposable dirs.

## Unreleased — observe cycle gating (2026-12-10)

Code fix, local kit only; nothing enabled or deployed. The polling
cycle no longer dispatches without consulting dispositions/accept
modes (the gap disclosed below): polling is discovery, and a cycle
admits an item only from a positive owner-locked disposition (same
pass, or a prior `auto` positive on the SeenSet re-offer road) whose
final category is `auto`, with admission explicitly enabled and no
global stop, at the disposition's final kind. Observe/off, non-owner,
deferred, duplicate, stopped, unrecorded, and bus items dispatch no
worker (deterministic triage included), LLM/executor, embeddings
probe, forecast/settlement, plan, or improvement cycle — even with
producing repos hand-set. The dormant direct-trigger road is closed;
no new way to enable `auto`; generator refusals unchanged; coder
accounting, event trust locks, SeenSet, and human-only promotion
preserved. `RUN.md`/`OBSERVE.md`/`FINALIZATION.md` updated.

## Unreleased — rehearsal defect patch (2026-12-10)

Docs only, no product behavior change, after the first docs-alone
rerun failed as literally written (near-pass with workarounds; scope
in `FINALIZATION.md`). `RUN.md` now leads with the distribution
truth — epmd and the BEAM listener are not loopback-only, the cookie
is RPC authority, trusted firewalled host required, distribution
port pinned on the start/daemon invocation only — and fixes the
Postgres recipes (apt update/start/readiness, prompt-entered
passwords, pinned container image with env-file and health wait),
daemon readiness wait with log path and exit-0-on-crash warning,
ambient-environment unset list, exact config-edit fields, toolchain
sources and OTP patch check, ports/resources, uninstall
role/epmd, and a dedicated-user + systemd recipe (unrehearsed,
labeled). `OBSERVE.md`: UTC audit dates, `anchors`, pre-pass empty
audit, silent stop/lift with `stopped?()` confirmation, exact
`FLEET_CONTROL` sequence. Constitution/SETUP/README scope wording
no longer overstates ceilings, rules, digest, or model against
`config/SCHEMA.md`. A fresh docs-alone rerun is still owed.

## Unreleased — run/observe documentation (2026-12-10)

Local kit candidate only: nothing deployed or enabled, no fresh observe
window claimed. After a docs-alone rehearsal failed on the missing run
recipe, the kit now ships `RUN.md` (prerequisites, release build,
Postgres provisioning, env, `bin/migrate`, daemon, RPC verification,
stop/uninstall), `OBSERVE.md` (the intake truth: read-only polling ships
and runs, event intake does not; dispositions/would-acts live in the
audit JSONL, no digest file; stop drill; 14-day checklist), and a tested
secret-free observe-only `config/generate_env.py` that refuses `auto`,
enabled flags, and `producing: true`. Disclosed gap: the polling cycle
dispatches local triage without consulting accept modes, so producing
must stay unset in observe. Installer model-key wording is present/absent
and its owner taps match the shipped intake.

## Unreleased — release unblock (2026-12-10)

Local kit candidate only: nothing deployed or enabled. The full
production release proof rerun passed locally the same day (clean
copy, `MIX_ENV=prod` release with ERTS, `bin/migrate` and daemon
boot/RPC against isolated PostgreSQL 16.16, default-off, BeliefSet
and audit restart persistence, closed/unmigrated/audit-dir/HMAC
negatives) — local proof only, no deployment or live claim.

- Retired HTTPoison/hackney (its `h2` collided with the OTel
  exporter's chatterbox on four `h2_*` modules, so `mix release`
  could not assemble) for `Cybernetic.HTTP` over Req/Finch: caller
  shapes preserved, transport retry/redirect/body-decoding pinned
  off, proxy env honoured except loopback/`no_proxy`. Lock 63 -> 55
  entries, deletions only.
- `Cybernetic.Release.migrate/1` + `bin/migrate` overlay: bounded,
  class-only failures, no Mix, no application tree.
- `Cybernetic.BootGate`: production requires an absolute
  `VAOS_FLEET_AUDIT_LOG_DIR`; `CYBERNETIC_HMAC_SECRET` only when
  AMQP signing is live; no invented JWT requirement; bloom `/tmp`
  default removed (NonceBloom is in-memory only, disclosed).

## Unreleased — DB readiness gate (2026-12-10)

Local kit candidate only: not a release, nothing deployed or enabled.

- `Cybernetic.Repo.Readiness`: full-tree boot fails fast, typed and
  secret-free, if Postgres is down or unmigrated
  (`VAOS_FLEET_DB_READINESS_TIMEOUT_MS`, default 30,000, no disable
  setting; test tree unaffected). Proven locally against live,
  closed-port, and unmigrated PostgreSQL 16.16, default-off, with
  BeliefSet restart read-back. Hex lock advisory-clean as dated
  2026-12-10. Stale `:req_anthropic` runtime config removed.

## Unreleased — closure/packaging (2026-12-10)

Local kit candidate only: not a release, not for sale, nothing
deployed or enabled, no fresh instance.

- `fleet/`: extracted by measured dependency closure, **129/297 lib
  files = 43.4%** (12–32% band false), 17 documented cuts,
  accounting/admission/trust/production construction and GitHub MCP
  adapter all default off; `fleet/README.md` +
  `fleet/docs/PRODUCTION-ADMISSION.md` (env contract, effective-5
  unmetered ceiling, Postgres/AMQP/first-fetch limits).
- `components/`: ledger pinned `d49adf2c` (MIT), kernel pinned
  `b55995ba` (GPL-3.0, local/unpushed), manifests + provenance.
- `webhook-endpoint/`: canonical trigger identity
  `fleet:v1:{repo}:{issues|pull_request}:{number}:{updated_at}`,
  generic `sender_not_owner`; observe only, not deployed.
- `config/`: `admission.enabled` (default false, must match
  `trust_loop`); budgets documented as install record, not wired.
- Docs finalized against packaged code (`FINALIZATION.md` resolved
  vs remaining). Remaining: fresh observe instance, App/deployment,
  Dec 23 review, GPL legal, real metering ruling.

## Unreleased — 0.0.0-skeleton (2026-12-09)

Package skeleton from the parallel product build, Stream E. Not a
release, not for sale, no extracted codebase.

- `DISTILLATION.md`: evidence-based inventory of the reference
  instance (273 `lib` modules censused; workloads 16 core / 2 optional
  / 3 excluded; dormant and dead areas named; the "~20% subset" claim
  checked and left as a 12–32% band pending a dependency-closure build).
- `config/`: schema version 1, generic example (all categories
  observe, all stream flags off), stdlib validator that rejects
  invariant keys and secret values, 20 tests.
- `ratchet/`: registry version 1, three generic seeds
  (`assertion_rewrite`, `vacuous_reproduction`,
  `guard_list_weakening`), append-only rules.
- `installer/` + `SETUP.md`: agent-guided, local-only installer
  skeleton (dry run by default, refuses a fresh install with an auto
  category), 4 tests; owner taps named.
- `README.md`, `templates/CONSTITUTION.md`, `VERSIONING.md`,
  `FINALIZATION.md`.

Known not-done: extraction and closure build, GitHub App install,
code-closed trust loop, live webhook/MCP paths, any customer instance.
