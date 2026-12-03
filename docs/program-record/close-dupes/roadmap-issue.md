# Remediation Roadmap — from the 2026-11-23 audit

This issue turns the full-repo audit ([docs/AUDIT-2026-11-23.md](https://github.com/jmanhype/cybernetic-amcp/blob/main/docs/AUDIT-2026-11-23.md), 42 Craft Anything study runs, 178+ evidence-backed findings) into a work queue. Every open issue now carries an `audit:` verdict label (29 partial, 5 no-evidence, 4 stub, 1 built). Items are ordered by how much of the system they unblock, not by effort.

## P0 — Wire what already exists

- [ ] **Start the orphaned supervisors.** `Content.Supervisor` and `Capabilities.Supervisor` are implemented but are not children of `Cybernetic.Application`, so the six CMS connectors and the capability layer never run. S3's `ControlSupervisor` also appears never to be started. (#70, #63, #67)
- [ ] **Close the VSM loop.** S2 `coordinate_operation` is a self-declared simulation returning fixed results, and S3's audit/health inputs are hard-coded placeholders — `determine_health_status` always returns `:healthy`, which makes the intervention path unreachable. The five systems exchange messages, but the control flow never closes. (#65, #63)
- [ ] **Make MCP return results.** MCP Handler responses never carry tool results, and `MCP.Core`/`Server`/`HermesClient`/`MAGGAdapter` are stubs. (#66)

## P1 — Correctness and integrity

- [ ] **Real embeddings, real index.** Capability and semantic-container embeddings are SHA-256 pseudo-vectors with an exhaustive O(n) cosine scan; the HNSW path returns `{:error, :hnsw_not_configured}`. (#18, #69, #17)
- [ ] **Fix the deployment story.** Postgres image is not the pgvector pg17 #78 claims; the docker `.env.example` omits `JWT_SECRET`/`PASSWORD_SALT` and leaves `SECRET_KEY_BASE`/HMAC empty, which production config validation rejects; the README points at a different compose path with extra manual steps; Redis requires a password its health check doesn't use. (#78)
- [ ] **Route LLM calls through the budget.** `LLMBridge` bypasses both the Router's provider-chain selection and its S3 budget check, and an unconfigured provider maps to `Providers.Null`, which returns a *successful* no-op — the system can look healthy while doing nothing. (#9, #67)
- [ ] **WASM validator: implement or drop the claim.** `ValidatorHost` always returns `{:error, :no_wasm_runtime}`. (#11, #20)

## P2 — Hardening and test integrity

- [ ] **AuthManager hardening.** Unknown usernames skip Argon2 verification (timing leak), lockout is in-memory only, and the audit integration is explicitly disabled. (#4, #5)
- [ ] **Give alerts a sink.** Resilience alerts have no notification path — no Slack, webhook, or PagerDuty — and the adaptive breaker's recovery timer can half-open it early. (#16)
- [ ] **Fix weak tests.** Some suites pass with zero assertions when their processes are absent, GoldRush smoke tests use `assert true`, and the pipeline golden tests are skipped. There are no dedicated test files for the CMS connectors or the circuit breakers.

---
*Opened 2026-11-23 from the audit dossier. Verdicts and evidence references for every item are in the dossier and in the Craft project findings (fnd_001–fnd_178+).*
