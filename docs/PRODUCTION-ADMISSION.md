# Production admission/trust configuration (default off)

Nothing here is enabled by shipping this code. With the two enable
flags unset or `false`, runtime config reads no other variable below,
no client is constructed, no ledger or kernel is contacted, and
observe behavior is unchanged. Enabling is an owner ruling per
deployment; a Category reaching `auto` remains the separate
`SDLC_FLEET_ACCEPT_MODES` ruling and is never implied by these flags.

## Environment

Required together when enabled (placeholders only):

| Variable | Rule |
|---|---|
| `VAOS_FLEET_ADMISSION_ENABLED` | exactly `true` |
| `VAOS_FLEET_TRUST_LOOP_ENABLED` | exactly `true` (one flag alone refuses boot) |
| `VAOS_KERNEL_BASE_URL` | `https://kernel.example.com` — remote HTTPS only; plaintext `http` only for exact `127.0.0.1`, `[::1]`, or `localhost`; no userinfo/query/fragment/path prefix |
| `VAOS_API_SECRET` | deployment secret, at least 32 bytes, no whitespace; same secret the kernel holds; never commit or log it |
| `VAOS_FLEET_LEDGER_STORE_PATH` | absolute normalized `.json` file path whose parent exists, e.g. `/var/lib/vaos/ledger.json` (distinct from build-time `VAOS_LEDGER_PATH`) |
| `VAOS_FLEET_OWNER` | sole originator login, e.g. `owner-login` |
| `VAOS_FLEET_AGENT_ID` | kernel agent id, e.g. `vaos-fleet` |

Optional: `VAOS_KERNEL_RECEIVE_TIMEOUT_MS` and
`VAOS_KERNEL_CONNECT_TIMEOUT_MS` (100–15000, default 5000 each);
`VAOS_FLEET_INITIALIZE_NODES` (below). There is no insecure-TLS,
proxy, dev-fallback, or default URL/path setting: Req/Finch verified
TLS defaults and no environment proxy are the transport policy.

## Startup order and failure modes

`config/runtime.exs` stores raw named values only when a flag is not
unset/`false` (release runtime config cannot rely on app modules).
`Cybernetic.Trust.ProductionConfig.install!/0` then runs first in
`Cybernetic.Application.start/2`, before children: it validates
everything, constructs the kernel and ledger client structs (no
network, no agent registration, no budget), installs `:admission`
and `:trust_loop` with the one ledger path/name supervision also
uses, and deletes the raw map. Partial or malformed enabled config
raises a secret-free `ArgumentError` naming the variable and reason,
and the application refuses to boot — deliberately, rather than
silently observing or running enabled-but-untrusted. A kernel that
is down at boot does not block boot; enabled trust runs fail closed
per disposition. Registration stays idempotent inside an enabled
trust run, never at boot.

## First budget initialization

Budgets are never fabricated. For a named first initialization set
`VAOS_FLEET_INITIALIZE_NODES=sdlc/<repo-name>` (comma-separated node
ids) for one boot: the Fleet's existing boot-intake/live-pass call to
`Admission.initialize/2` installs a missing ledger and persists
before returning; known is a no-op, corrupt/dark is refused, unnamed
unknown nodes stay unspendable. Remove the variable after that boot.

## Remainder

Deployment secrets/hosting, ledger packaging and durable volume,
enabling the flags, any Category to `auto`, named first
initialization, effective-5 unmetered coder ceiling ruling, webhook/
App, and push/PR/merge are all separate owner-gated steps. Product
setup docs (`vaos-fleet-product/SETUP.md`, config schema) should link
here when that surface is next revised; this file owns the env
contract.
