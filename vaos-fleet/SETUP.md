# SETUP — agent-guided install

Pattern: an agent does the mechanical steps and stops at every owner
tap. A tap is a decision or a credential only the owner may make.
The agent never taps on the owner's behalf, never asks for a secret
value in chat, and never widens scope because a step went well.

**Status of this document:** the local steps, the packaged builds
(`fleet/`, `components/`, `webhook-endpoint/`), the JSON→env generator,
and the operator recipes (`RUN.md`, `OBSERVE.md`) exist and are tested
locally where stated, all default off. There is no GitHub App to install
and no deployment/hosting recipe: intake is the fleet's own read-only
polling, with the limits and the enforced cycle gating stated plainly in
`OBSERVE.md`. No fresh instance has run a real observe window — make no
install-time claim.
Runtime needs: Postgres for a full fleet boot, migrated first with
`bin/migrate`; default-off admission/trust does not make it optional.
If the database is down or unmigrated, boot refuses within
`VAOS_FLEET_DB_READINESS_TIMEOUT_MS` (default 30,000 ms) — in daemon
mode that refusal shows only in the daemon log and a timed-out
readiness wait, never in the daemon exit code (`RUN.md`). A release
also needs an absolute `VAOS_FLEET_AUDIT_LOG_DIR`, an absolute
`VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH` (durable widening kill/rollback
state; directory 0700, file written 0600; optional owner resume token
file `VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE`, unset = resume
refused), the authenticated
control socket/secret pair, no shipped placeholder in any fleet
owner/repo variable (`RUN.md` section 1), and
`CYBERNETIC_HMAC_SECRET` only when AMQP signing is enabled. The full
release proof passed locally 2026-12-10 (see `fleet/README.md`).
Optional: an AMQP broker,
and a first-build Hex/Go dependency fetch (deps are lockfile-pinned,
not vendored — no fully offline first build without seeded caches;
the exqlite NIF builds locally via shipped `force_build`, never a
GitHub-release precompiler download, so `cc`/`make` are required);
see `TOOLCHAIN.md`, `fleet/README.md` and `components/README.md`.
Proven tool versions, floors, unrehearsed install routes, and the
checksum gap are in `TOOLCHAIN.md`; `python3 tools/check_toolchain.py`
checks a host without installing or downloading anything.
GoldRush widening ships in the tree but is shadow-only in observe:
active rule matches record would-widen evidence and change no envelope
until admission + trust are both enabled under that same ruling.
Sandbox checks default fail-closed; the owner-beta Podman adapter is
operator-configured only and customer mode refuses without a microVM
(`RUN.md`, security section).
Admission/trust env, only under a separate owner ruling:
`fleet/docs/PRODUCTION-ADMISSION.md` (both flags together; effective
5 unmetered coder tasks/node/day). DatabaseState `db_checks` and
CraftStudy degrade without externally registered tools.

## Before you start (agent)

1. Read `README.md`, `config/SCHEMA.md` and
   `templates/CONSTITUTION.md`. State the invariants back to the owner
   in one short list. If the owner wants auto-merge, bot-originated
   work, or a fleet-wide go-live, stop: this is the wrong product,
   and no config will make it that product.
2. Ask only for what observe needs: GitHub login, repositories, and
   which kinds per repo. Ceilings, digest cadence, and model
   provider/model are install-record fields with no runtime reader
   in this kit (`config/SCHEMA.md`) — fill them as a record if the
   owner wants, never present them as wired, and ask for no model
   key for observe. Confirm the host first: Erlang distribution is
   off by default and control is an authenticated local Unix socket,
   so no control port needs firewalling — but whoever can read the
   0600 control secret (or write the state filesystem) holds control
   (`RUN.md`, top).

## Local steps (agent, tested)

1. Copy `config/vaos-fleet.example.json`, fill it from the owner's
   answers, every category `observe`, `admission` / `trust_loop` /
   `github_mcp` / `webhook` all `false`. The unedited example fails
   validation by design (exact placeholder set: `RUN.md` section 1).
2. `python3 config/validate_config.py <config>` — fix every error;
   never delete a check to get to VALID.
3. `python3 installer/install.py <config>` (dry run), show the owner
   the output, then `--apply` on their word. This creates local state
   directories (`state/` relative to `--root`, default the current
   directory; idempotent), generates the 0600 control secret only
   when absent (never printed), and contacts nothing. `state/audit`, as an
   absolute path, becomes `VAOS_FLEET_AUDIT_LOG_DIR` in `RUN.md`.
4. `python3 config/generate_env.py <config> > vaos-fleet.env` — the
   secret-free, observe-only env (refuses `auto`, enabled flags, and
   `producing: true`). Then build, provision Postgres, migrate, start,
   and verify exactly per **`RUN.md`**; run the window per
   **`OBSERVE.md`**.

## Owner taps

1. **Repositories and token.** The owner picks the repositories. No
   GitHub App ships and no cron file is needed: the fleet polls GitHub
   read-only itself (`OBSERVE.md`). For private repos the owner supplies
   a read-only `GITHUB_TOKEN` from their secret store; never write scope,
   never in config. The agent does not choose repositories or hold keys.
2. **Model key.** Not needed for observe, and no LLM provider is
   live-tested in this kit. If one is set later, the owner puts it in
   their own secret store; the agent verifies presence only.
3. **Constitution.** Owner reads, edits the configurable parts of, and
   signs the one-pager, and keeps the signed copy with the config. No
   code reads or checks it — it is a manual record, and invariant edits
   are caught by reading, or not at all. If the owner edits the invariant
   section, the install stops.
4. **Observe.** Owner starts the window per `RUN.md` + `OBSERVE.md`: at
   least 14 days, dispositions and would-acts in the audit log (manual
   local `bin/digest`; no schedule or sender), zero admissions enforced in code, and the stop drill exactly as documented there.

## Graduation (owner ruling, never an install step)

After the window, the owner reviews the batch and rules **one category
(repo × kind) at a time**, each behind a proven budget gate
(`Cybernetic.VSM.Node.Accounting`; unmetered ceiling in
`fleet/docs/PRODUCTION-ADMISSION.md`). A category containing
`coder` does not leave observe until its budget gate is proven for
that category. Widening later — a new repo, a new kind, a new rule —
re-enters at observe for the widened scope only. Record each ruling;
config `auto` without a `graduation_reference` does not validate.

## Failure manners

- A step fails: report what failed, what was and was not touched, and
  stop. No retry with wider permissions, no fallback credential, no
  "temporary" auto mode.
- State will not restore exactly: the run refuses. That is the design
  working, not a bug to route around.
- Anything asks for a secret value in chat or config: refuse and point
  at the secret store.
