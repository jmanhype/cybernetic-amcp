# cybernetic-amcp — Open Issue Catalog (62)

Source: GitHub API, repo [jmanhype/cybernetic-amcp](https://github.com/jmanhype/cybernetic-amcp), pulled 2026-11-23. Raw JSON: `issues-open.json` in this folder.

## Headline findings

- **62 open issues, only 39 unique titles.** 23 titles in the 2025-09-13 batch were filed twice: #2–#24 re-appear as #25–#47 with near-identical bodies. Closing one of each duplicate pair would cut the board to 39 real items.
- Phases: phase:Later = 18, phase:Next = 17, phase:Now = 27
- Statuses: status:In Progress = 4, status:To Do = 58 — almost everything is still "To Do"; #4/#27 (Replay Protection) and #7/#30 (Telegram Agent) are marked In Progress.
- No open issue #1 or #75 in the open set (numbers 48–62 are also absent — closed items / PRs in that range).
- Code-evidence mapping (is it built? partial? stub?) is NOT claimed here — that is the Craft Anything run, blocked pending Jay's go-ahead on the execution-risk check.

## Duplicate map (23 pairs)

- #2 / #25 — Phoenix Edge Gateway
- #3 / #26 — aMCP Envelope v1
- #4 / #27 — Replay Protection at Edge
- #5 / #28 — Tamper-Evident Audit
- #6 / #29 — Admin Console (Read-Only)
- #7 / #30 — Telegram Agent → Webhook + RBAC
- #8 / #31 — GoldRush Rules (Shadow Mode)
- #9 / #32 — LLM SOP Drafts
- #10 / #33 — k6/Artillery Harness
- #11 / #34 — CAIL.CID + IPFS Bridge
- #12 / #35 — CAIL.Provenance (Merkle-DAG)
- #13 / #36 — Cross-Surface Memory
- #14 / #37 — Deterministic Cache @ Edge
- #15 / #38 — CEP → Workflow Hooks
- #16 / #39 — Zombie Detection & Drain
- #17 / #40 — Quantizer (PQ/VQ)
- #18 / #41 — HNSW ANN
- #19 / #42 — BeliefSet (Delta-CRDT)
- #20 / #43 — Policy → WASM Pipeline
- #21 / #44 — Live Stream Relay (Astro Demo)
- #22 / #45 — Twitter Spaces Bridge (MVP)
- #23 / #46 — SDKs (Elixir/Rust/JS)
- #24 / #47 — Rules Catalog & Marketplace

---

## #2 — Phoenix Edge Gateway

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/2
- Opened: 2025-09-13 · Updated: 2025-09-14 · Comments: 1
- Labels: phase:Now, status:To Do
- **Duplicate of: #25** (same title, near-identical body)

**Context:**  
The Edge Gateway is the primary ingress point for all API traffic, handling authentication, rate limiting, and routing. It's critical for security, performance, and multi-tenancy.

**User Story:**  
As a system administrator, I want a secure, scalable gateway that handles all API traffic with proper authentication and rate limiting, so that I can protect backend services while ensuring reliable access for authorized clients.

**Technical Approach:**
- Architecture: Phoenix-based API gateway with pluggable middleware
- Key Components: OIDC auth, tenant isolation, rate limiter, circuit breaker
- Integration Points: SSE for real-time events, Telegram webhook forwarding

**Acceptance Criteria:**
- [ ] POST /v1/generate endpoint operational
- [ ] GET /v1/events SSE stream working
- [ ] POST /telegram/webhook forwarding active
- [ ] OIDC authentication integrated
- [ ] Per-tenant rate limiting enforced
- [ ] Circuit breaker patterns implemented
- [ ] TLS 1.3 enforced
- [ ] Prometheus metrics exposed

**Dependencies:**
- Depends on: Core Phoenix app structure
- Enables: All API-based integrations

**Original DoD:**
API: POST /v1/generate, GET /v1/events (SSE), POST /telegram/webhook. Guards: OIDC, tenant, rate-limit, circuit-break, quotas. DoD: TLS 1.3; Prom metrics.

---

## #3 — aMCP Envelope v1

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/3
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #26** (same title, near-identical body)

**Context:**
Standardized message envelope format for all aMCP (Adaptive Model Context Protocol) communications, ensuring consistent message structure across the system.

**User Story:**
As a system integrator, I want a standardized message format with clear versioning and metadata, so that I can reliably parse and route messages between components.

**Technical Approach:**
- Architecture: JSON-based envelope with schema validation
- Key Components: Version header, metadata fields, payload wrapper, signature block
- Integration Points: All message producers and consumers

**Acceptance Criteria:**
- [ ] JSON schema defined and validated
- [ ] Version negotiation implemented
- [ ] Metadata fields standardized
- [ ] Payload encryption optional
- [ ] Signature verification working
- [ ] Backward compatibility maintained
- [ ] Schema registry operational
- [ ] Validation < 1ms per message

**Dependencies:**
- Depends on: Core messaging infrastructure
- Enables: All inter-service communication

**Original DoD:**
Standard JSON envelope with version, metadata, payload. DoD: All services produce/consume v1 format.

---

## #4 — Replay Protection at Edge

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/4
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:In Progress
- **Duplicate of: #27** (same title, near-identical body)

**Context:**
Protection against replay attacks at the edge gateway, preventing malicious reuse of valid requests to compromise the system.

**User Story:**
As a security officer, I want protection against replay attacks, so that intercepted requests cannot be reused to gain unauthorized access or trigger duplicate actions.

**Technical Approach:**
- Architecture: Nonce tracking with sliding window
- Key Components: Nonce generator, cache store, time window manager
- Integration Points: Edge gateway, all authenticated endpoints

**Acceptance Criteria:**
- [ ] Nonce generation for each request
- [ ] Sliding window cache implemented
- [ ] Duplicate detection < 1ms
- [ ] Time-based expiration working
- [ ] Cache size limits enforced
- [ ] Distributed cache for HA
- [ ] Metrics for replay attempts
- [ ] Alert on threshold breach

**Dependencies:**
- Depends on: Edge Gateway, Cache infrastructure
- Enables: Secure API operations

**Original DoD:**
Nonce/timestamp checks; sliding window cache. DoD: Duplicate requests rejected within window.

---

## #5 — Tamper-Evident Audit

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/5
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #28** (same title, near-identical body)

**Context:**
Immutable audit logging system that detects any tampering attempts, ensuring compliance and forensic capabilities.

**User Story:**
As a compliance auditor, I want tamper-evident audit logs, so that I can trust the integrity of historical records for investigations and compliance reporting.

**Technical Approach:**
- Architecture: Hash-chained log entries with merkle trees
- Key Components: Log writer, hash chainer, merkle tree builder, verifier
- Integration Points: All auditable actions, compliance reporting

**Acceptance Criteria:**
- [ ] Hash chain implementation complete
- [ ] Merkle tree generation working
- [ ] Verification API operational
- [ ] Tamper detection < 100ms
- [ ] Log rotation with chain preservation
- [ ] Cryptographic proofs generated
- [ ] External timestamp authority integration
- [ ] Compliance report generation

**Dependencies:**
- Depends on: Cryptographic libraries, Storage
- Enables: Compliance, forensics

**Original DoD:**
Hash-chain entries; merkle roots published. DoD: Tamper detection works; audit trail verifiable.

---

## #6 — Admin Console (Read-Only)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/6
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #29** (same title, near-identical body)

**Context:**
Read-only administrative console for system monitoring, providing visibility into system health and operations without modification capabilities.

**User Story:**
As a system operator, I want a read-only view of system status and metrics, so that I can monitor operations without risk of accidental changes.

**Technical Approach:**
- Architecture: Phoenix LiveView dashboard with real-time updates
- Key Components: Metric collectors, status aggregators, LiveView components
- Integration Points: All system components, metrics backend

**Acceptance Criteria:**
- [ ] LiveView dashboard rendering
- [ ] Real-time metric updates via WebSocket
- [ ] System health indicators visible
- [ ] Service status dashboard complete
- [ ] Log streaming implemented
- [ ] Search and filter capabilities
- [ ] Mobile-responsive design
- [ ] Role-based view restrictions

**Dependencies:**
- Depends on: Phoenix, Telemetry system
- Enables: Operational visibility

**Original DoD:**
LiveView dashboard showing system status, logs, metrics. DoD: Real-time updates working.

---

## #7 — Telegram Agent → Webhook + RBAC

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/7
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:In Progress
- **Duplicate of: #30** (same title, near-identical body)

**Context:**
Secure Telegram bot integration with role-based access control for administrative commands and user interactions.

**User Story:**
As a Telegram user, I want to interact with the system through a bot that respects my permissions, so that I can perform allowed actions securely.

**Technical Approach:**
- Architecture: Webhook-based bot with RBAC middleware
- Key Components: Command parser, permission checker, audit logger
- Integration Points: Telegram API, user management system

**Acceptance Criteria:**
- [ ] Webhook endpoint receiving updates
- [ ] Admin chat IDs allowlisted
- [ ] Per-chat rate limiting active
- [ ] Command audit trail created
- [ ] Permission checks enforced
- [ ] Error messages user-friendly
- [ ] Throttling prevents abuse
- [ ] Webhook validation secure

**Dependencies:**
- Depends on: Edge Gateway, User management
- Enables: User interactions via Telegram

**Original DoD:**
Allow-list admin chat IDs; per-chat rate-limit; audit commands. DoD: Commands throttled; audit offset returned.

---

## #8 — GoldRush Rules (Shadow Mode)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/8
- Opened: 2025-09-13 · Updated: 2025-10-05 · Comments: 1
- Labels: phase:Now, status:To Do
- **Duplicate of: #31** (same title, near-identical body)

**Context:**  
Pattern detection system for identifying "gold rush" scenarios - sudden spikes in activity that might indicate opportunities or threats.

**User Story:**  
As a market analyst, I want early detection of unusual activity patterns, so that I can respond quickly to emerging opportunities or risks.

**Technical Approach:**
- Architecture: Rule engine with shadow mode for testing
- Key Components: Pattern detectors, threshold monitors, alert system
- Integration Points: CEP system, notification services

**Acceptance Criteria:**
- [ ] Rule DSL defined and documented
- [ ] Pattern matching in shadow mode
- [ ] Telemetry comparison (shadow vs prod)
- [ ] False positive rate tracked
- [ ] Alert suppression logic working
- [ ] Gradual rollout mechanism
- [ ] Rollback capability verified
- [ ] Performance impact < 5%

**Dependencies:**
- Depends on: CEP System
- Enables: Proactive opportunity detection

**Original DoD:**
Spike/opportunity patterns; match in shadow. DoD: Telemetry compared; false positives logged.

---

## #9 — LLM SOP Drafts

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/9
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #32** (same title, near-identical body)

**Context:**  
Automated generation of Standard Operating Procedures from observed patterns and telemetry data.

**User Story:**  
As an operations manager, I want SOPs automatically drafted from actual system behavior, so that documentation stays current with reality.

**Technical Approach:**
- Architecture: Batch processor with LLM integration
- Key Components: Pattern extractor, prompt builder, draft generator
- Integration Points: Telemetry system, LLM API, document store

**Acceptance Criteria:**
- [ ] Telemetry batch processing working
- [ ] Prompt templates for SOP generation
- [ ] LLM API integration stable
- [ ] Draft quality scoring implemented
- [ ] Human review workflow created
- [ ] Version tracking for drafts
- [ ] One real incident documented
- [ ] Export to markdown/PDF

**Dependencies:**
- Depends on: LLM integration, Telemetry
- Enables: Automated documentation

**Original DoD:**
Batch telemetry → prompt LLM → SOP.Draft persisted. DoD: One incident summarized into a stored draft.

---

## #10 — k6/Artillery Harness

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/10
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #33** (same title, near-identical body)

**Context:**  
Load testing infrastructure to validate performance under various traffic patterns and ensure SLOs are met.

**User Story:**  
As a DevOps engineer, I want automated load testing in CI/CD, so that performance regressions are caught before deployment.

**Technical Approach:**
- Architecture: k6 scripts with Artillery for comparison
- Key Components: Test scenarios, metric collectors, SLO validators
- Integration Points: CI/CD pipeline, monitoring systems

**Acceptance Criteria:**
- [ ] Hit-heavy scenario (90% cache hits)
- [ ] Miss-heavy scenario (90% cache misses)
- [ ] Mixed scenario at 100 RPS
- [ ] SLO gates in CI pipeline
- [ ] Performance regression detection
- [ ] Report generation automated
- [ ] Baseline metrics established
- [ ] Grafana dashboards created

**Dependencies:**
- Depends on: Basic API endpoints
- Enables: Performance validation

**Original DoD:**
Scenarios: hit-heavy, miss-heavy, mixed @100rps. DoD: SLO gates wired into CI.

---

## #11 — CAIL.CID + IPFS Bridge

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/11
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #34** (same title, near-identical body)

**Context:**  
Content-addressable storage integration for immutable data references and distributed content delivery.

**User Story:**  
As a developer, I want content-addressable storage with IPFS compatibility, so that I can store and retrieve immutable data efficiently.

**Technical Approach:**
- Architecture: CID generation with optional IPFS gateway
- Key Components: Hasher, CID encoder, IPFS client, pin manager
- Integration Points: Storage layer, external IPFS nodes

**Acceptance Criteria:**
- [ ] put/1 returns valid CID
- [ ] get/1 retrieves content by CID
- [ ] pin/unpin manages persistence
- [ ] stat shows content metadata
- [ ] verify/2 checks integrity
- [ ] Test vectors from IPFS spec pass
- [ ] Gateway mode optional
- [ ] Distributed pinning support

**Dependencies:**
- Depends on: Storage infrastructure
- Enables: Immutable content references

**Original DoD:**
API: put/1 -> cid, get/1, pin/unpin, stat, verify/2. DoD: Test vectors pass.

---

## #12 — CAIL.Provenance (Merkle-DAG)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/12
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #35** (same title, near-identical body)

**Context:**  
Provenance tracking using Merkle DAGs to maintain verifiable history of data transformations and lineage.

**User Story:**  
As a compliance officer, I want verifiable data lineage tracking, so that I can prove the origin and transformations of any piece of data.

**Technical Approach:**
- Architecture: Merkle DAG with cryptographic proofs
- Key Components: DAG builder, proof generator, verifier
- Integration Points: All data transformation points

**Acceptance Criteria:**
- [ ] link/3 creates parent-child relationships
- [ ] verify_path/2 validates lineage
- [ ] Random DAGs verification tested
- [ ] Lineage retrieval working
- [ ] Proof generation < 100ms
- [ ] Storage overhead < 10%
- [ ] Pruning strategy implemented
- [ ] GraphQL API for queries

**Dependencies:**
- Depends on: CID infrastructure
- Enables: Audit trails, compliance

**Original DoD:**
API: link(child, parents, meta), verify_path/2. DoD: Random DAGs verify; lineage retrievable.

---

## #13 — Cross-Surface Memory

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/13
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #36** (same title, near-identical body)

**Context:**  
Unified memory system that maintains context across different interaction surfaces (API, Telegram, Web).

**User Story:**  
As a user, I want my conversation context preserved across different interfaces, so that I don't have to repeat information when switching channels.

**Technical Approach:**
- Architecture: Distributed session store with CID references
- Key Components: Session manager, context merger, CID store
- Integration Points: All user-facing interfaces

**Acceptance Criteria:**
- [ ] conversation_cid per user/session
- [ ] Context retrieval by CID
- [ ] Telegram recall working
- [ ] Admin detail shows memory
- [ ] Cross-surface handoff smooth
- [ ] Memory expiration configurable
- [ ] Privacy controls enforced
- [ ] GDPR compliance verified

**Dependencies:**
- Depends on: CID system, Session management
- Enables: Seamless multi-channel UX

**Original DoD:**
Contract: conversation_cid per user/session. DoD: Telegram recall via CID; admin detail shows memory.

---

## #14 — Deterministic Cache @ Edge

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/14
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #37** (same title, near-identical body)

**Context:**  
Edge caching layer with deterministic key generation for predictable cache behavior and optimal hit rates.

**User Story:**  
As a user, I want fast responses for repeated queries, so that the system feels responsive even under load.

**Technical Approach:**
- Architecture: Multi-tier cache with deterministic keys
- Key Components: Key generator, cache store, invalidator, prefetcher
- Integration Points: Edge Gateway, backend services

**Acceptance Criteria:**
- [ ] Deterministic key generation
- [ ] get/put/invalidate operations
- [ ] Prefetch API working
- [ ] Hit-ratio dashboard visible
- [ ] Cache warming on startup
- [ ] TTL and LRU policies
- [ ] Invalidation propagation < 1s
- [ ] Multi-region support

**Dependencies:**
- Depends on: Edge Gateway
- Enables: Sub-second responses

**Original DoD:**
Keys: model+params_hash+input_hash. API: get/put/invalidate, prefetch. DoD: Hit-ratio chart.

---

## #15 — CEP → Workflow Hooks

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/15
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #38** (same title, near-identical body)

**Context:**  
Integration between Complex Event Processing and workflow execution for automated response to detected patterns.

**User Story:**  
As an automation engineer, I want workflows triggered by complex events, so that responses are automated based on detected patterns.

**Technical Approach:**
- Architecture: Event-driven workflow executor
- Key Components: Hook registry, workflow engine, context builder
- Integration Points: CEP system, workflow definitions

**Acceptance Criteria:**
- [ ] Workflow.run/2 behavior defined
- [ ] Shadow mode toggle working
- [ ] Active mode execution verified
- [ ] Context passing validated
- [ ] Error handling robust
- [ ] Retry logic implemented
- [ ] Execution history tracked
- [ ] Performance metrics collected

**Dependencies:**
- Depends on: CEP System
- Enables: Event-driven automation

**Original DoD:**
Behaviour: Workflow.run(playbook, ctx). DoD: Shadow→Active toggle; playbook executes.

---

## #16 — Zombie Detection & Drain

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/16
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #39** (same title, near-identical body)

**Context:**  
Cluster health management to detect and isolate unresponsive nodes before they cause problems.

**User Story:**  
As a system administrator, I want automatic detection and isolation of unhealthy nodes, so that the cluster remains stable.

**Technical Approach:**
- Architecture: Gossip-based failure detection
- Key Components: Heartbeat monitor, suspect marker, drain controller
- Integration Points: Cluster membership, load balancer

**Acceptance Criteria:**
- [ ] Gossip heartbeat protocol active
- [ ] Suspect marking after N misses
- [ ] Auto-drain of suspect nodes
- [ ] Drain events in audit log
- [ ] False positive rate < 1%
- [ ] Detection time < 30s
- [ ] Graceful shutdown honored
- [ ] Cluster rebalancing automatic

**Dependencies:**
- Depends on: Cluster infrastructure
- Enables: High availability

**Original DoD:**
Gossip heartbeat, suspect after N misses. DoD: Auto-drain suspect nodes; log visible.

---

## #17 — Quantizer (PQ/VQ)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/17
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #40** (same title, near-identical body)

**Context:**  
Vector quantization for reducing memory footprint of embeddings while maintaining search quality.

**User Story:**  
As a developer, I want compressed vector storage with minimal quality loss, so that I can scale to millions of vectors affordably.

**Technical Approach:**
- Architecture: Product/Vector quantization with tunable precision
- Key Components: Codebook trainer, encoder, decoder
- Integration Points: Vector database, search system

**Acceptance Criteria:**
- [ ] fit/1 trains codebook
- [ ] encode/1 compresses vectors
- [ ] decode/1 reconstructs vectors
- [ ] Recall/storage trade-off tunable
- [ ] Recall@10 > 95% target met
- [ ] 8x compression achieved
- [ ] Training time < 1 hour
- [ ] Incremental training supported

**Dependencies:**
- Depends on: Vector storage
- Enables: Large-scale vector search

**Original DoD:**
API: fit/1, encode/1, decode/1; recall/storage knobs. DoD: Recall@10 target met.

---

## #18 — HNSW ANN

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/18
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #41** (same title, near-identical body)

**Context:**  
Hierarchical Navigable Small World graphs for approximate nearest neighbor search at scale.

**User Story:**  
As a search user, I want fast similarity search over millions of items, so that I get relevant results instantly.

**Technical Approach:**
- Architecture: HNSW graph with dynamic insertion
- Key Components: Graph builder, search algorithm, rebalancer
- Integration Points: Vector store, search API

**Acceptance Criteria:**
- [ ] upsert/2 adds vectors
- [ ] search/3 returns neighbors
- [ ] Concurrent operations safe
- [ ] p95 latency < 10ms
- [ ] Recall@10 > 98%
- [ ] 1M vectors supported
- [ ] Incremental index updates
- [ ] Graph persistence implemented

**Dependencies:**
- Depends on: Vector infrastructure
- Enables: Semantic search at scale

**Original DoD:**
API: upsert/2, search/3; concurrent insert/search. DoD: p95 & recall targets met.

---

## #19 — BeliefSet (Delta-CRDT)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/19
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #42** (same title, near-identical body)

**Context:**  
Distributed belief tracking using Conflict-free Replicated Data Types for eventual consistency across nodes.

**User Story:**  
As a distributed system, I want shared beliefs that converge without coordination, so that all nodes eventually agree.

**Technical Approach:**
- Architecture: Delta-CRDT with causal consistency
- Key Components: State lattice, delta generator, merger
- Integration Points: Cluster communication, persistence

**Acceptance Criteria:**
- [ ] Support notes/tasks/policies types
- [ ] Decay and confidence tracking
- [ ] Multi-node convergence proven
- [ ] Convergence metrics visible
- [ ] Partition tolerance verified
- [ ] Memory overhead acceptable
- [ ] Serialization efficient
- [ ] Conflict resolution deterministic

**Dependencies:**
- Depends on: Cluster infrastructure
- Enables: Distributed consensus

**Original DoD:**
Types: notes/tasks/policies; decay & confidence. DoD: Multi-node convergence metric shown.

---

## #20 — Policy → WASM Pipeline

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/20
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #43** (same title, near-identical body)

**Context:**  
Compilation pipeline for turning policy specifications into WASM modules for safe execution.

**User Story:**  
As a policy author, I want my policies compiled to WASM and distributed safely, so that they execute consistently everywhere.

**Technical Approach:**
- Architecture: Spec parser → WASM compiler → distribution
- Key Components: Parser, compiler, WASM runtime, distribution system
- Integration Points: Policy store, edge nodes

**Acceptance Criteria:**
- [ ] Spec → WASM compilation working
- [ ] Modules served at /policies/:id.wasm
- [ ] SSE notification on updates
- [ ] Client installation verified
- [ ] Telemetry round-trip complete
- [ ] Sandboxing enforced
- [ ] Version management working
- [ ] Hot reload capability

**Dependencies:**
- Depends on: Policy system
- Enables: Edge policy execution

**Original DoD:**
Spec → wasm_module; served at /policies/:id.wasm; SSE install. DoD: One policy live in client; telemetry round-trip.

---

## #21 — Live Stream Relay (Astro Demo)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/21
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #44** (same title, near-identical body)

**Context:**  
Live streaming infrastructure demo showing RTMP/WebRTC ingest with event notifications.

**User Story:**  
As a content creator, I want to stream live content with automatic notifications, so that my audience knows when I'm live.

**Technical Approach:**
- Architecture: Media server with event emission
- Key Components: RTMP server, WebRTC gateway, event emitter
- Integration Points: Telegram notifications, web player

**Acceptance Criteria:**
- [ ] RTMP ingest working
- [ ] WebRTC playback functional
- [ ] media.ingest events emitted
- [ ] Telegram announces streams
- [ ] Start/stop events visible
- [ ] Multiple streams supported
- [ ] Bandwidth limits enforced
- [ ] Recording capability added

**Dependencies:**
- Depends on: Event system, Notifications
- Enables: Live content features

**Original DoD:**
RTMP/WebRTC ingest → media.ingest events; Telegram announces. DoD: Start/stop events visible.

---

## #22 — Twitter Spaces Bridge (MVP)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/22
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #45** (same title, near-identical body)

**Context:**  
Integration with Twitter Spaces for scheduling and announcement automation.

**User Story:**  
As a community manager, I want Spaces automatically scheduled and announced, so that attendance is maximized.

**Technical Approach:**
- Architecture: Twitter API integration with scheduler
- Key Components: API client, scheduler, announcement system
- Integration Points: Twitter API, Telegram, admin panel

**Acceptance Criteria:**
- [ ] Schedule via API working
- [ ] Announcement automation complete
- [ ] Join links stored and shared
- [ ] Admin panel shows status
- [ ] Telegram notifications sent
- [ ] Error handling robust
- [ ] Rate limits respected
- [ ] Analytics tracking added

**Dependencies:**
- Depends on: External API integration
- Enables: Social media automation

**Original DoD:**
Schedule/announce via API; join link stored. DoD: Admin + Telegram show live Spaces link.

---

## #23 — SDKs (Elixir/Rust/JS)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/23
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #46** (same title, near-identical body)

**Context:**  
Client SDKs for major languages to simplify integration with the Cybernetic AMCP platform.

**User Story:**  
As a developer, I want native SDKs in my language, so that integration is straightforward and idiomatic.

**Technical Approach:**
- Architecture: Language-specific clients with shared protocol
- Key Components: Protocol handlers, retry logic, SSE clients
- Integration Points: All public APIs

**Acceptance Criteria:**
- [ ] Envelope helpers implemented
- [ ] Message signing working
- [ ] SSE client with reconnection
- [ ] Retry/backoff logic tested
- [ ] Quickstart examples work in CI
- [ ] Documentation complete
- [ ] Published to package registries
- [ ] TypeScript definitions included

**Dependencies:**
- Depends on: Stable API
- Enables: Third-party integrations

**Original DoD:**
Envelope helpers, signing, SSE client, retry/backoff. DoD: Quickstart works in CI.

---

## #24 — Rules Catalog & Marketplace

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/24
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #47** (same title, near-identical body)

**Context:**  
Marketplace for sharing and distributing rule packages with verification and trust mechanisms.

**User Story:**  
As a rule author, I want to package and share my rules securely, so that others can benefit from my work.

**Technical Approach:**
- Architecture: Package registry with signing and verification
- Key Components: Package format, signer, verifier, registry
- Integration Points: Rule engine, distribution system

**Acceptance Criteria:**
- [ ] Export/import of rule packs
- [ ] Digital signatures on bundles
- [ ] Signature verification working
- [ ] Cross-environment deployment
- [ ] Version management system
- [ ] Dependency resolution
- [ ] Trust metrics visible
- [ ] Revenue sharing model

**Dependencies:**
- Depends on: Rule engine, PKI
- Enables: Rule ecosystem

**Original DoD:**
Export/import packs; signed bundles. DoD: Pack moves between envs with signatures verified.

---

## #25 — Phoenix Edge Gateway

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/25
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #2** (same title, near-identical body)

**Context:**  
The Edge Gateway is the primary ingress point for all API traffic, handling authentication, rate limiting, and routing. It's critical for security, performance, and multi-tenancy.

**User Story:**  
As a system administrator, I want a secure, scalable gateway that handles all API traffic with proper authentication and rate limiting, so that I can protect backend services while ensuring reliable access for authorized clients.

**Technical Approach:**
- Architecture: Phoenix-based API gateway with pluggable middleware
- Key Components: OIDC auth, tenant isolation, rate limiter, circuit breaker
- Integration Points: SSE for real-time events, Telegram webhook forwarding

**Acceptance Criteria:**
- [ ] POST /v1/generate endpoint operational
- [ ] GET /v1/events SSE stream working
- [ ] POST /telegram/webhook forwarding active
- [ ] OIDC authentication integrated
- [ ] Per-tenant rate limiting enforced
- [ ] Circuit breaker patterns implemented
- [ ] TLS 1.3 enforced
- [ ] Prometheus metrics exposed

**Dependencies:**
- Depends on: Core Phoenix app structure
- Enables: All API-based integrations

**Original DoD:**
API: POST /v1/generate, GET /v1/events (SSE), POST /telegram/webhook. Guards: OIDC, tenant, rate-limit, circuit-break, quotas. DoD: TLS 1.3; Prom metrics.

---

## #26 — aMCP Envelope v1

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/26
- Opened: 2025-09-13 · Updated: 2025-09-30 · Comments: 1
- Labels: phase:Now, status:To Do
- **Duplicate of: #3** (same title, near-identical body)

**Context:**  
Complex Event Processing engine for real-time stream processing, pattern matching, and event correlation across multiple data sources.

**User Story:**  
As a data analyst, I want to define complex event patterns and have them detected in real-time across multiple streams, so that I can trigger automated responses to business-critical events.

**Technical Approach:**
- Architecture: GenStage pipeline with Broadway for backpressure
- Key Components: Pattern matchers, windowing functions, event correlators
- Integration Points: Feeds from all event sources, outputs to action handlers

**Acceptance Criteria:**
- [ ] CEP.start_link/1 initializes supervisor tree
- [ ] Event feed consumption working
- [ ] Pattern matching engine operational
- [ ] Window types (tumbling, sliding, session) implemented
- [ ] 1000 events/sec throughput achieved
- [ ] Backpressure handling verified
- [ ] Memory usage stable under load

**Dependencies:**
- Depends on: Event bus infrastructure
- Enables: Workflow automation, anomaly detection

**Original DoD:**
Pattern match on streams, fold windows (tumbling/sliding/session), output to next stage. DoD: Handles 1k events/sec.

---

## #27 — Replay Protection at Edge

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/27
- Opened: 2025-09-13 · Updated: 2025-09-30 · Comments: 1
- Labels: phase:Now, status:In Progress
- **Duplicate of: #4** (same title, near-identical body)

**Context:**  
Hybrid storage layer combining ETS for hot data with DuckDB for analytical queries, providing both speed and analytical capability.

**User Story:**  
As a developer, I want fast in-memory access for hot data and powerful analytical queries for historical data, so that I can build features that need both real-time and historical context.

**Technical Approach:**
- Architecture: ETS tables with DuckDB backing store
- Key Components: Write-through cache, query router, data tiering
- Integration Points: All services requiring state persistence

**Acceptance Criteria:**
- [ ] ETS tables configured with persistence
- [ ] DuckDB connection pool established
- [ ] Write-through caching implemented
- [ ] Query routing logic working
- [ ] 10k writes/sec to ETS achieved
- [ ] Sub-second analytical queries verified
- [ ] Data consistency between layers maintained

**Dependencies:**
- Depends on: Phoenix app initialization
- Enables: All stateful operations

**Original DoD:**
ETS + DuckDB for state. DoD: 10k writes/sec to ETS, sub-second analytical query.

---

## #28 — Tamper-Evident Audit

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/28
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #5** (same title, near-identical body)

**Context:**  
Centralized context management for AI agents, handling prompt templates, model serving, and conversation history.

**User Story:**  
As an AI agent developer, I want a shared context that manages prompts and model serving, so that I can focus on agent logic without worrying about infrastructure.

**Technical Approach:**
- Architecture: Nx.Serving with pooled model instances
- Key Components: Prompt registry, context store, model pool
- Integration Points: All AI agents and LLM operations

**Acceptance Criteria:**
- [ ] Nx.Serving configured with model pool
- [ ] Prompt templates loaded and cached
- [ ] Context isolation per agent verified
- [ ] Model warm-up on startup
- [ ] Request batching operational
- [ ] Memory limits enforced
- [ ] Graceful degradation on overload

**Dependencies:**
- Depends on: Nx/Bumblebee setup
- Enables: All AI agent features

**Original DoD:**
Nx.Serving for prompts/models. DoD: Multi-agent share templates; batch requests.

---

## #29 — Admin Console (Read-Only)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/29
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #6** (same title, near-identical body)

**Context:**  
Central orchestrator for routing requests to appropriate handlers based on intent, context, and available resources.

**User Story:**  
As a system operator, I want intelligent request routing that considers intent and system load, so that requests are handled efficiently by the most appropriate service.

**Technical Approach:**
- Architecture: Rule-based router with ML-enhanced intent detection
- Key Components: Intent classifier, load balancer, handler registry
- Integration Points: All request handlers and services

**Acceptance Criteria:**
- [ ] Intent classification accuracy >90%
- [ ] Round-robin and weighted routing working
- [ ] Circuit breaker per destination
- [ ] Request queuing with priorities
- [ ] Telemetry for routing decisions
- [ ] A/B testing capability
- [ ] Shadow traffic support

**Dependencies:**
- Depends on: Edge Gateway, AgentContext
- Enables: Smart routing, load distribution

**Original DoD:**
Central router/interpreter deciding next hop. DoD: Intent identified; route resolved.

---

## #30 — Telegram Agent → Webhook + RBAC

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/30
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:In Progress
- **Duplicate of: #7** (same title, near-identical body)

**Context:**  
Secure Telegram bot integration with role-based access control for administrative commands and user interactions.

**User Story:**  
As a Telegram user, I want to interact with the system through a bot that respects my permissions, so that I can perform allowed actions securely.

**Technical Approach:**
- Architecture: Webhook-based bot with RBAC middleware
- Key Components: Command parser, permission checker, audit logger
- Integration Points: Telegram API, user management system

**Acceptance Criteria:**
- [ ] Webhook endpoint receiving updates
- [ ] Admin chat IDs allowlisted
- [ ] Per-chat rate limiting active
- [ ] Command audit trail created
- [ ] Permission checks enforced
- [ ] Error messages user-friendly
- [ ] Throttling prevents abuse

**Dependencies:**
- Depends on: Edge Gateway, User management
- Enables: User interactions via Telegram

**Original DoD:**
Allow-list admin chat IDs; per-chat rate-limit; audit commands. DoD: Commands throttled; audit offset returned.

---

## #31 — GoldRush Rules (Shadow Mode)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/31
- Opened: 2025-09-13 · Updated: 2025-10-05 · Comments: 1
- Labels: phase:Now, status:To Do
- **Duplicate of: #8** (same title, near-identical body)

**Context:**  
Pattern detection system for identifying "gold rush" scenarios - sudden spikes in activity that might indicate opportunities or threats.

**User Story:**  
As a market analyst, I want early detection of unusual activity patterns, so that I can respond quickly to emerging opportunities or risks.

**Technical Approach:**
- Architecture: Rule engine with shadow mode for testing
- Key Components: Pattern detectors, threshold monitors, alert system
- Integration Points: CEP system, notification services

**Acceptance Criteria:**
- [ ] Rule DSL defined and documented
- [ ] Pattern matching in shadow mode
- [ ] Telemetry comparison (shadow vs prod)
- [ ] False positive rate tracked
- [ ] Alert suppression logic working
- [ ] Gradual rollout mechanism
- [ ] Rollback capability verified

**Dependencies:**
- Depends on: CEP System
- Enables: Proactive opportunity detection

**Original DoD:**
Spike/opportunity patterns; match in shadow. DoD: Telemetry compared; false positives logged.

---

## #32 — LLM SOP Drafts

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/32
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #9** (same title, near-identical body)

**Context:**  
Automated generation of Standard Operating Procedures from observed patterns and telemetry data.

**User Story:**  
As an operations manager, I want SOPs automatically drafted from actual system behavior, so that documentation stays current with reality.

**Technical Approach:**
- Architecture: Batch processor with LLM integration
- Key Components: Pattern extractor, prompt builder, draft generator
- Integration Points: Telemetry system, LLM API, document store

**Acceptance Criteria:**
- [ ] Telemetry batch processing working
- [ ] Prompt templates for SOP generation
- [ ] LLM API integration stable
- [ ] Draft quality scoring implemented
- [ ] Human review workflow created
- [ ] Version tracking for drafts
- [ ] One real incident documented

**Dependencies:**
- Depends on: LLM integration, Telemetry
- Enables: Automated documentation

**Original DoD:**
Batch telemetry → prompt LLM → SOP.Draft persisted. DoD: One incident summarized into a stored draft.

---

## #33 — k6/Artillery Harness

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/33
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Now, status:To Do
- **Duplicate of: #10** (same title, near-identical body)

**Context:**  
Load testing infrastructure to validate performance under various traffic patterns and ensure SLOs are met.

**User Story:**  
As a DevOps engineer, I want automated load testing in CI/CD, so that performance regressions are caught before deployment.

**Technical Approach:**
- Architecture: k6 scripts with Artillery for comparison
- Key Components: Test scenarios, metric collectors, SLO validators
- Integration Points: CI/CD pipeline, monitoring systems

**Acceptance Criteria:**
- [ ] Hit-heavy scenario (90% cache hits)
- [ ] Miss-heavy scenario (90% cache misses)
- [ ] Mixed scenario at 100 RPS
- [ ] SLO gates in CI pipeline
- [ ] Performance regression detection
- [ ] Report generation automated
- [ ] Baseline metrics established

**Dependencies:**
- Depends on: Basic API endpoints
- Enables: Performance validation

**Original DoD:**
Scenarios: hit-heavy, miss-heavy, mixed @100rps. DoD: SLO gates wired into CI.

---

## #34 — CAIL.CID + IPFS Bridge

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/34
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #11** (same title, near-identical body)

**Context:**  
Content-addressable storage integration for immutable data references and distributed content delivery.

**User Story:**  
As a developer, I want content-addressable storage with IPFS compatibility, so that I can store and retrieve immutable data efficiently.

**Technical Approach:**
- Architecture: CID generation with optional IPFS gateway
- Key Components: Hasher, CID encoder, IPFS client, pin manager
- Integration Points: Storage layer, external IPFS nodes

**Acceptance Criteria:**
- [ ] put/1 returns valid CID
- [ ] get/1 retrieves content by CID
- [ ] pin/unpin manages persistence
- [ ] stat shows content metadata
- [ ] verify/2 checks integrity
- [ ] Test vectors from IPFS spec pass
- [ ] Gateway mode optional

**Dependencies:**
- Depends on: Storage infrastructure
- Enables: Immutable content references

**Original DoD:**
API: put/1 -> cid, get/1, pin/unpin, stat, verify/2. DoD: Test vectors pass.

---

## #35 — CAIL.Provenance (Merkle-DAG)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/35
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #12** (same title, near-identical body)

**Context:**  
Provenance tracking using Merkle DAGs to maintain verifiable history of data transformations and lineage.

**User Story:**  
As a compliance officer, I want verifiable data lineage tracking, so that I can prove the origin and transformations of any piece of data.

**Technical Approach:**
- Architecture: Merkle DAG with cryptographic proofs
- Key Components: DAG builder, proof generator, verifier
- Integration Points: All data transformation points

**Acceptance Criteria:**
- [ ] link/3 creates parent-child relationships
- [ ] verify_path/2 validates lineage
- [ ] Random DAGs verification tested
- [ ] Lineage retrieval working
- [ ] Proof generation < 100ms
- [ ] Storage overhead < 10%
- [ ] Pruning strategy implemented

**Dependencies:**
- Depends on: CID infrastructure
- Enables: Audit trails, compliance

**Original DoD:**
API: link(child, parents, meta), verify_path/2. DoD: Random DAGs verify; lineage retrievable.

---

## #36 — Cross-Surface Memory

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/36
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #13** (same title, near-identical body)

**Context:**  
Unified memory system that maintains context across different interaction surfaces (API, Telegram, Web).

**User Story:**  
As a user, I want my conversation context preserved across different interfaces, so that I don't have to repeat information when switching channels.

**Technical Approach:**
- Architecture: Distributed session store with CID references
- Key Components: Session manager, context merger, CID store
- Integration Points: All user-facing interfaces

**Acceptance Criteria:**
- [ ] conversation_cid per user/session
- [ ] Context retrieval by CID
- [ ] Telegram recall working
- [ ] Admin detail shows memory
- [ ] Cross-surface handoff smooth
- [ ] Memory expiration configurable
- [ ] Privacy controls enforced

**Dependencies:**
- Depends on: CID system, Session management
- Enables: Seamless multi-channel UX

**Original DoD:**
Contract: conversation_cid per user/session. DoD: Telegram recall via CID; admin detail shows memory.

---

## #37 — Deterministic Cache @ Edge

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/37
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #14** (same title, near-identical body)

**Context:**  
Edge caching layer with deterministic key generation for predictable cache behavior and optimal hit rates.

**User Story:**  
As a user, I want fast responses for repeated queries, so that the system feels responsive even under load.

**Technical Approach:**
- Architecture: Multi-tier cache with deterministic keys
- Key Components: Key generator, cache store, invalidator, prefetcher
- Integration Points: Edge Gateway, backend services

**Acceptance Criteria:**
- [ ] Deterministic key generation
- [ ] get/put/invalidate operations
- [ ] Prefetch API working
- [ ] Hit-ratio dashboard visible
- [ ] Cache warming on startup
- [ ] TTL and LRU policies
- [ ] Invalidation propagation < 1s

**Dependencies:**
- Depends on: Edge Gateway
- Enables: Sub-second responses

**Original DoD:**
Keys: model+params_hash+input_hash. API: get/put/invalidate, prefetch. DoD: Hit-ratio chart.

---

## #38 — CEP → Workflow Hooks

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/38
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #15** (same title, near-identical body)

**Context:**  
Integration between Complex Event Processing and workflow execution for automated response to detected patterns.

**User Story:**  
As an automation engineer, I want workflows triggered by complex events, so that responses are automated based on detected patterns.

**Technical Approach:**
- Architecture: Event-driven workflow executor
- Key Components: Hook registry, workflow engine, context builder
- Integration Points: CEP system, workflow definitions

**Acceptance Criteria:**
- [ ] Workflow.run/2 behavior defined
- [ ] Shadow mode toggle working
- [ ] Active mode execution verified
- [ ] Context passing validated
- [ ] Error handling robust
- [ ] Retry logic implemented
- [ ] Execution history tracked

**Dependencies:**
- Depends on: CEP System
- Enables: Event-driven automation

**Original DoD:**
Behaviour: Workflow.run(playbook, ctx). DoD: Shadow→Active toggle; playbook executes.

---

## #39 — Zombie Detection & Drain

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/39
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Next, status:To Do
- **Duplicate of: #16** (same title, near-identical body)

**Context:**  
Cluster health management to detect and isolate unresponsive nodes before they cause problems.

**User Story:**  
As a system administrator, I want automatic detection and isolation of unhealthy nodes, so that the cluster remains stable.

**Technical Approach:**
- Architecture: Gossip-based failure detection
- Key Components: Heartbeat monitor, suspect marker, drain controller
- Integration Points: Cluster membership, load balancer

**Acceptance Criteria:**
- [ ] Gossip heartbeat protocol active
- [ ] Suspect marking after N misses
- [ ] Auto-drain of suspect nodes
- [ ] Drain events in audit log
- [ ] False positive rate < 1%
- [ ] Detection time < 30s
- [ ] Graceful shutdown honored

**Dependencies:**
- Depends on: Cluster infrastructure
- Enables: High availability

**Original DoD:**
Gossip heartbeat, suspect after N misses. DoD: Auto-drain suspect nodes; log visible.

---

## #40 — Quantizer (PQ/VQ)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/40
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #17** (same title, near-identical body)

**Context:**  
Vector quantization for reducing memory footprint of embeddings while maintaining search quality.

**User Story:**  
As a developer, I want compressed vector storage with minimal quality loss, so that I can scale to millions of vectors affordably.

**Technical Approach:**
- Architecture: Product/Vector quantization with tunable precision
- Key Components: Codebook trainer, encoder, decoder
- Integration Points: Vector database, search system

**Acceptance Criteria:**
- [ ] fit/1 trains codebook
- [ ] encode/1 compresses vectors
- [ ] decode/1 reconstructs vectors
- [ ] Recall/storage trade-off tunable
- [ ] Recall@10 > 95% target met
- [ ] 8x compression achieved
- [ ] Training time < 1 hour

**Dependencies:**
- Depends on: Vector storage
- Enables: Large-scale vector search

**Original DoD:**
API: fit/1, encode/1, decode/1; recall/storage knobs. DoD: Recall@10 target met.

---

## #41 — HNSW ANN

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/41
- Opened: 2025-09-13 · Updated: 2025-09-30 · Comments: 1
- Labels: phase:Later, status:To Do
- **Duplicate of: #18** (same title, near-identical body)

**Context:**  
Hierarchical Navigable Small World graphs for approximate nearest neighbor search at scale.

**User Story:**  
As a search user, I want fast similarity search over millions of items, so that I get relevant results instantly.

**Technical Approach:**
- Architecture: HNSW graph with dynamic insertion
- Key Components: Graph builder, search algorithm, rebalancer
- Integration Points: Vector store, search API

**Acceptance Criteria:**
- [ ] upsert/2 adds vectors
- [ ] search/3 returns neighbors
- [ ] Concurrent operations safe
- [ ] p95 latency < 10ms
- [ ] Recall@10 > 98%
- [ ] 1M vectors supported
- [ ] Incremental index updates

**Dependencies:**
- Depends on: Vector infrastructure
- Enables: Semantic search at scale

**Original DoD:**
API: upsert/2, search/3; concurrent insert/search. DoD: p95 & recall targets met.

---

## #42 — BeliefSet (Delta-CRDT)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/42
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #19** (same title, near-identical body)

**Context:**  
Distributed belief tracking using Conflict-free Replicated Data Types for eventual consistency across nodes.

**User Story:**  
As a distributed system, I want shared beliefs that converge without coordination, so that all nodes eventually agree.

**Technical Approach:**
- Architecture: Delta-CRDT with causal consistency
- Key Components: State lattice, delta generator, merger
- Integration Points: Cluster communication, persistence

**Acceptance Criteria:**
- [ ] Support notes/tasks/policies types
- [ ] Decay and confidence tracking
- [ ] Multi-node convergence proven
- [ ] Convergence metrics visible
- [ ] Partition tolerance verified
- [ ] Memory overhead acceptable
- [ ] Serialization efficient

**Dependencies:**
- Depends on: Cluster infrastructure
- Enables: Distributed consensus

**Original DoD:**
Types: notes/tasks/policies; decay & confidence. DoD: Multi-node convergence metric shown.

---

## #43 — Policy → WASM Pipeline

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/43
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #20** (same title, near-identical body)

**Context:**  
Compilation pipeline for turning policy specifications into WASM modules for safe execution.

**User Story:**  
As a policy author, I want my policies compiled to WASM and distributed safely, so that they execute consistently everywhere.

**Technical Approach:**
- Architecture: Spec parser → WASM compiler → distribution
- Key Components: Parser, compiler, WASM runtime, distribution system
- Integration Points: Policy store, edge nodes

**Acceptance Criteria:**
- [ ] Spec → WASM compilation working
- [ ] Modules served at /policies/:id.wasm
- [ ] SSE notification on updates
- [ ] Client installation verified
- [ ] Telemetry round-trip complete
- [ ] Sandboxing enforced
- [ ] Version management working

**Dependencies:**
- Depends on: Policy system
- Enables: Edge policy execution

**Original DoD:**
Spec → wasm_module; served at /policies/:id.wasm; SSE install. DoD: One policy live in client; telemetry round-trip.

---

## #44 — Live Stream Relay (Astro Demo)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/44
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #21** (same title, near-identical body)

**Context:**  
Live streaming infrastructure demo showing RTMP/WebRTC ingest with event notifications.

**User Story:**  
As a content creator, I want to stream live content with automatic notifications, so that my audience knows when I'm live.

**Technical Approach:**
- Architecture: Media server with event emission
- Key Components: RTMP server, WebRTC gateway, event emitter
- Integration Points: Telegram notifications, web player

**Acceptance Criteria:**
- [ ] RTMP ingest working
- [ ] WebRTC playback functional
- [ ] media.ingest events emitted
- [ ] Telegram announces streams
- [ ] Start/stop events visible
- [ ] Multiple streams supported
- [ ] Bandwidth limits enforced

**Dependencies:**
- Depends on: Event system, Notifications
- Enables: Live content features

**Original DoD:**
RTMP/WebRTC ingest → media.ingest events; Telegram announces. DoD: Start/stop events visible.

---

## #45 — Twitter Spaces Bridge (MVP)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/45
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #22** (same title, near-identical body)

**Context:**  
Integration with Twitter Spaces for scheduling and announcement automation.

**User Story:**  
As a community manager, I want Spaces automatically scheduled and announced, so that attendance is maximized.

**Technical Approach:**
- Architecture: Twitter API integration with scheduler
- Key Components: API client, scheduler, announcement system
- Integration Points: Twitter API, Telegram, admin panel

**Acceptance Criteria:**
- [ ] Schedule via API working
- [ ] Announcement automation complete
- [ ] Join links stored and shared
- [ ] Admin panel shows status
- [ ] Telegram notifications sent
- [ ] Error handling robust
- [ ] Rate limits respected

**Dependencies:**
- Depends on: External API integration
- Enables: Social media automation

**Original DoD:**
Schedule/announce via API; join link stored. DoD: Admin + Telegram show live Spaces link.

---

## #46 — SDKs (Elixir/Rust/JS)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/46
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #23** (same title, near-identical body)

**Context:**  
Client SDKs for major languages to simplify integration with the Cybernetic AMCP platform.

**User Story:**  
As a developer, I want native SDKs in my language, so that integration is straightforward and idiomatic.

**Technical Approach:**
- Architecture: Language-specific clients with shared protocol
- Key Components: Protocol handlers, retry logic, SSE clients
- Integration Points: All public APIs

**Acceptance Criteria:**
- [ ] Envelope helpers implemented
- [ ] Message signing working
- [ ] SSE client with reconnection
- [ ] Retry/backoff logic tested
- [ ] Quickstart examples work in CI
- [ ] Documentation complete
- [ ] Published to package registries

**Dependencies:**
- Depends on: Stable API
- Enables: Third-party integrations

**Original DoD:**
Envelope helpers, signing, SSE client, retry/backoff. DoD: Quickstart works in CI.

---

## #47 — Rules Catalog & Marketplace

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/47
- Opened: 2025-09-13 · Updated: 2025-09-13 · Comments: 0
- Labels: phase:Later, status:To Do
- **Duplicate of: #24** (same title, near-identical body)

**Context:**  
Marketplace for sharing and distributing rule packages with verification and trust mechanisms.

**User Story:**  
As a rule author, I want to package and share my rules securely, so that others can benefit from my work.

**Technical Approach:**
- Architecture: Package registry with signing and verification
- Key Components: Package format, signer, verifier, registry
- Integration Points: Rule engine, distribution system

**Acceptance Criteria:**
- [ ] Export/import of rule packs
- [ ] Digital signatures on bundles
- [ ] Signature verification working
- [ ] Cross-environment deployment
- [ ] Version management system
- [ ] Dependency resolution
- [ ] Trust metrics visible

**Dependencies:**
- Depends on: Rule engine, PKI
- Enables: Rule ecosystem

**Original DoD:**
Export/import packs; signed bundles. DoD: Pack moves between envs with signatures verified.

---

## #63 — Capability Layer Implementation (Semantics-Aware Discovery)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/63
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement the semantics-aware capability discovery layer with HNSW indexing and embeddings infrastructure. This enables intelligent service discovery and capability matching across the system.

## MVP Components

### A) Capability & Discovery
- [ ] **Capability Manifests (VCV-like)** - Typed struct + validation
  - Fields: id, version, {embed_model, vector}, capabilities, constraints (max_cost, latency_sla), security, limits, deps, health, meta
  - File: `lib/cybernetic/capability/manifest.ex`
  
- [ ] **Ingestion & Sync** - RegistrySync workers for auto-discovery
  - Sources: Hermes (local/remote), MAGG (mounted/proxied), Optional EMQX/MQTT via bridge
  - File: `lib/cybernetic/mcp/registry_sync.ex`
  
- [ ] **HNSW Capability Index** - Rust NIF over hnsw-rs
  - Sharded create/upsert/search, ef tuning, top-K + constraint filters
  - Files: `lib/cybernetic/capability/index_server.ex`, `lib/cybernetic/native/hnsw.ex`, `native/cybernetic_hnsw/*`
  - Related: #41

### B) Embeddings (via req_llm)
- [ ] **Single & Batch Embeddings** - ReqLLM.Embedding.generate/3 wrapper
  - Support text or list, provider/model resolution (openai, together, ollama, etc.)
  - File: `lib/cybernetic/vsm/system4/embeddings/provider.ex`
  
- [ ] **Validation & Normalization**
  - Automatic dimension/encoding checks, L2 normalization, configurable pad/truncate policy
  - File: `lib/cybernetic/vsm/system4/embeddings/validate.ex`
  
- [ ] **Usage Accounting & Budgets**
  - Telemetry for token/compute usage, budget bucket hooks for S4
  
- [ ] **Caching**
  - ETS cache keyed by {model,input}, optional CRDT-backed cache for cross-node sharing
  - File: `lib/cybernetic/vsm/system4/embeddings/cache.ex`

## Stretch Goals
- [ ] Index Persistence - Snapshot + warm restore, periodic compaction, checksum & version gates
- [ ] Trust & Health Scoring - Blend cost/latency with success rate, error rate, proximity

## Dependencies
- req_llm for embedding generation
- hnsw-rs via Rustler for vector indexing
- Existing AMQP infrastructure
- Related to Delta-CRDT (#42) for distributed caching

## Labels
phase:Now, status:To Do, epic:capability-layer

---

## #64 — Planner & Collaboration System (AMQP Topics)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/64
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement the distributed planning and collaboration layer using AMQP topics for DAG-based task planning, multi-agent collaboration, and plan selection.

## MVP Components

### C) Planner & Collaboration
- [ ] **Planner Service** 
  - Queries HNSW → proposes DAG plans → emits proposals on `cap.plan.proposal`
  - File: `lib/cybernetic/planner/planner.ex`
  
- [ ] **Plan Merge & Selection**
  - Merge policy (cost/latency first cut)
  - Emits `cap.plan.merge` with selected graph
  - File: `lib/cybernetic/planner/graph.ex`
  
- [ ] **k-Round Collaboration Rooms**
  - Temporary AMQP channels `cap.collab.{request_id}` for R rounds of refinement/critique
  - File: `lib/cybernetic/capability/topics.ex`
  
- [ ] **Plan Data Structures**
  - DAG representation for execution plans
  - Plan proposal/merge message schemas
  - File: `lib/cybernetic/planner/graph.ex`

## Stretch Goals
- [ ] Consensus/Scoring Enhancements - Add trust priors, quorum rules, timeouts/backoff for noisy collaborators
- [ ] Plan Versioning & Idempotency - Deterministic plan IDs, at-least-once execution with idempotent nodes

## Dependencies
- AMQP/RabbitMQ infrastructure
- HNSW Capability Index (Issue #63)
- Execution Framework for running plans

## Integration Points
- Consumes capability queries from HNSW index
- Publishes plan proposals to AMQP topics
- Feeds selected plans to Executor Router

## Testing Requirements
- Unit tests for plan merge logic
- Integration tests for AMQP topic collaboration
- Property tests for plan DAG validity

## Labels
phase:Now, status:To Do

---

## #65 — Execution Framework (Runic/Handoff)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/65
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement the execution layer with pluggable backends for running DAG-based plans. Supports both in-process (Runic) and distributed (Handoff) execution strategies.

## MVP Components

### D) Execution Layer
- [ ] **Executor Behaviour**
  - Abstract behaviour for plan execution backends
  - File: `lib/cybernetic/planner/executor.ex`
  
- [ ] **Runic Executor (default)**
  - In-process dataflow DAG execution
  - Each node invokes MCP tool or LLM step
  - File: `lib/cybernetic/planner/executors/runic_executor.ex`
  
- [ ] **Executor Router**
  - Choose backend per plan (:runic by default; :handoff when constraints.distributed=true or alloc hints present)
  - File: `lib/cybernetic/planner/executor_router.ex`

## Stretch Goals
- [ ] **Handoff Executor (distributed)**
  - Cluster DAG execution with allocation/cost hints (GPU, RAM)
  - Good for Nx/GPU-heavy nodes
  - File: `lib/cybernetic/planner/executors/handoff_executor.ex`

## Integration Points
- Receives plans from Planner & Collaboration System (#64)
- Invokes MCP tools via Unified MCP Router
- Reports execution telemetry

## Execution Flow
1. Receive selected plan DAG from planner
2. Router selects appropriate executor based on constraints
3. Executor processes DAG nodes in dependency order
4. Each node can invoke MCP tools or LLM steps
5. Results flow through dataflow edges
6. Final results returned to caller

## Testing Requirements
- Unit tests for executor behaviour
- Integration tests for Runic execution
- Property tests for DAG execution order
- Performance benchmarks for execution strategies

## Dependencies
- Planner & Collaboration System (#64) for plan DAGs
- Unified MCP Router for tool invocation
- Runic library for dataflow execution
- (Stretch) Handoff library for distributed execution

## Labels
phase:Now, status:To Do

---

## #66 — Unified MCP Router (MCP Everywhere)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/66
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement a unified router for MCP (Model Context Protocol) that provides transport-agnostic routing to various MCP servers and tools. Enables seamless invocation across different transports and protocols.

## MVP Components

### E) Routing & Transports
- [ ] **Unified MCP Router**
  - Canonical URI format: `mcp://{transport}/{authority}/{server}/{tool}`
  - Transport dispatch logic
  - File: `lib/cybernetic/mcp/router.ex`
  
- [ ] **Transport Adapters**
  - Hermes adapter (WS/stdio)
  - MAGG adapter (HTTP/gRPC)
  - (Optional) MQTT via EMQX through AMQP bridge
  
- [ ] **Server/Tool Registry Sync**
  - Periodic reconciliation of advertised tools → manifests → HNSW
  - File: `lib/cybernetic/mcp/registry_sync.ex`

## Stretch Goals
- [ ] **MQTT↔AMQP Bridge**
  - Mirror `$mcp-*` MQTT topics into AMQP envelopes
  - Include correlation, RBAC metadata, timeouts, and backpressure
  - File: `lib/cybernetic/bridge/mqtt_amqp_bridge.ex`

## URI Scheme Examples
- `mcp://hermes/local/code-assistant/generate`
- `mcp://magg/remote/data-processor/transform`
- `mcp://mqtt/broker/iot-device/read-sensor`

## Integration Points
- Used by Execution Framework (#65) to invoke tools
- Discovers tools via Capability Layer (#63)
- Respects security policies from envelope layer

## Transport Features
| Transport | Protocol | Discovery | Auth |
|-----------|----------|-----------|------|
| Hermes | WebSocket/stdio | Auto | Token |
| MAGG | HTTP/gRPC | Registry | mTLS |
| MQTT | MQTT/AMQP bridge | Topic | RBAC |

## Testing Requirements
- Unit tests for URI parsing and routing
- Integration tests per transport adapter
- Load tests for concurrent tool invocations
- Mock servers for each transport type

## Security Considerations
- RBAC preservation across transports
- Rate limiting per tool/transport
- Audit logging for all invocations

## Dependencies
- Existing Hermes infrastructure
- MAGG server implementations
- (Optional) EMQX for MQTT bridging
- AMQP infrastructure for bridge

## Labels
phase:Now, status:To Do

---

## #67 — System-4 Capability Integration

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/67
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Integrate the capability discovery and selection layer with System-4's existing req_llm text pipeline. Provides intelligent pre-hooks for capability selection and automatic embedding generation.

## MVP Components

### F) System-4 Glue
- [ ] **Capability Selector Pre-Hook**
  - Given {goal, embedding, constraints} choose either:
    - (a) External MCP tool via capability index
    - (b) An LLM model via existing pipeline
  - Runs BEFORE req_llm text pipeline
  - File: `lib/cybernetic/vsm/system4/capability_selector.ex`
  
- [ ] **Automatic Embedding on Episode**
  - If embedding is missing, compute via req_llm (single)
  - Include validation, caching, and budget accounting
  - Integrates with embedding infrastructure from Capability Layer (#63)
  - File: `lib/cybernetic/vsm/system4/embeddings/selector.ex`

## Integration Flow
1. Episode arrives at System-4
2. Pre-hook checks for embedding (generates if missing)
3. Capability selector queries HNSW index with embedding
4. Based on results and constraints:
   - Route to MCP tool if capability match found
   - Fall through to LLM pipeline if text generation needed
5. Response flows back through System-4 pipeline

## Decision Criteria
- **Use MCP Tool when:**
  - High similarity score in capability index
  - Tool constraints match request requirements
  - Specific capability is advertised
  
- **Use LLM when:**
  - No capability match found
  - Request requires creative generation
  - Constraints favor LLM (e.g., need reasoning)

## Testing Requirements
- Unit tests for selector logic
- Integration tests with HNSW queries
- A/B tests comparing tool vs LLM selection
- Performance benchmarks for decision overhead

## Dependencies
- Capability Layer (#63) for HNSW index and embeddings
- Unified MCP Router (#66) for tool invocation
- Existing req_llm pipeline
- System-4 episode structure

## Observability
- Telemetry events for:
  - `s4.embedding.*` - Embedding generation metrics
  - `s4.selector.decision` - Tool vs LLM selection
  - `s4.selector.latency` - Decision overhead

## Labels
phase:Now, status:To Do

---

## #68 — Goldrush as LLM-CDN (Request Deduplication & Caching)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/68
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Next, status:To Do

## Overview
Transform Goldrush into an LLM Content Delivery Network that provides intelligent request deduplication, caching, and rate limiting across the system. Enables massive fan-in reduction and cost optimization for LLM operations.

## Core Features

### Request Deduplication (10k→1)
- **Fan-in Reduction**: Collapse thousands of similar requests into single LLM call
- **Similarity Detection**: Use embeddings or hashing to identify duplicate requests
- **Request Coalescing**: Batch similar requests within time windows
- **Response Fan-out**: Distribute single response to all waiting requesters

### CID Memoization
- **Content-Addressed Storage**: Use CIDs for deterministic request/response mapping
- **Persistent Cache**: Store LLM responses by content hash
- **Cache Invalidation**: TTL-based or explicit invalidation strategies
- **Integration with CAIL.CID (#11/#34)**

### Rate Limiting (≤1 rps/model)
- **Per-Model Throttling**: Enforce rate limits per LLM provider/model
- **Request Queueing**: Buffer excess requests for batch processing
- **Priority Scheduling**: High-priority requests bypass queue
- **Backpressure Handling**: Graceful degradation under load

### Cached Fan-out
- **Response Broadcasting**: Efficient distribution to multiple consumers
- **Subscription Model**: Clients subscribe to response topics
- **Delta Updates**: Send only changes for incremental responses
- **Compression**: Optimize bandwidth for large responses

## Architecture
```
Requests (10k) → Dedup Layer → Queue → LLM (1 req) → Cache → Fan-out (10k)
                      ↓                                ↑
                   CID Store ←────────────────────────→┘
```

## Implementation Components
- [ ] Request signature generation (hash/embedding)
- [ ] Similarity matching algorithm
- [ ] Request coalescing queue
- [ ] CID-based cache store
- [ ] Rate limiter with token bucket
- [ ] Fan-out distribution system
- [ ] Telemetry and monitoring

## Benefits
- **Cost Reduction**: 99.99% reduction in redundant LLM calls
- **Latency Improvement**: Instant responses for cached content
- **Rate Limit Compliance**: Never exceed provider limits
- **Scalability**: Handle massive request volumes efficiently

## Dependencies
- Existing Goldrush infrastructure
- HNSW for similarity matching (#41)
- CID/IPFS integration (#11/#34)
- AMQP for fan-out distribution

## Metrics
- Cache hit rate
- Deduplication ratio
- Average fan-in factor
- P50/P95/P99 latencies
- Cost savings per day

## Labels
phase:Next, status:To Do

---

## #69 — Semantic Containers (Content + Capabilities + Policy)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/69
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Next, status:To Do

## Overview
Implement Semantic Containers as a unified abstraction for content with embedded capabilities, policies, and semantic understanding. Each container encapsulates content along with its operational context, enabling intelligent routing and processing.

## Container Structure
```elixir
%SemanticContainer{
  # Core Identity
  id: "container-uuid",
  content_root: "cid://Qm...",  # Content-addressed root
  
  # Semantic Layer  
  embedding: [0.1, 0.2, ...],   # Vector representation
  capabilities: [                # What this container can do
    %{action: "transform", constraints: %{...}},
    %{action: "query", constraints: %{...}}
  ],
  
  # Policy Layer
  policy: %{
    access: "public|private|restricted",
    rbac: %{roles: [...], permissions: [...]},
    rate_limits: %{...},
    data_governance: %{...}
  },
  
  # Storage Configuration
  bucket_settings: %{
    provider: "s3|ipfs|local",
    replication: 3,
    ttl: 86400,
    compression: "gzip"
  },
  
  # Metadata
  created_at: "...",
  updated_at: "...",
  version: "1.0.0",
  tags: ["nlp", "transform"]
}
```

## Core Components

### Container Registry
- [ ] Central registry for all containers
- [ ] CRUD operations for container lifecycle
- [ ] Version management and history
- [ ] Relationship tracking between containers

### HNSW Integration
- [ ] Automatic indexing of container embeddings
- [ ] Similarity search across containers
- [ ] Capability-based discovery
- [ ] Policy-aware filtering
- [ ] Integrates with #41/#63

### Content Management
- [ ] Content-addressed storage via CIDs
- [ ] Multi-format support (text, binary, structured)
- [ ] Compression and optimization
- [ ] Deduplication at storage layer

### Policy Engine
- [ ] Policy evaluation on access
- [ ] Dynamic policy updates
- [ ] Policy inheritance and composition
- [ ] Audit logging for compliance

### Bucket Management
- [ ] Multi-provider storage abstraction
- [ ] Automatic replication based on settings
- [ ] TTL enforcement and cleanup
- [ ] Cost optimization strategies

## Use Cases

### Content Transformation Pipeline
```
Input Container → Policy Check → Capability Match → Transform → Output Container
```

### Semantic Search
```
Query Embedding → HNSW Search → Policy Filter → Ranked Results
```

### Multi-tenant Isolation
```
Tenant Request → Container Selection (by policy) → Isolated Execution
```

## Integration Points
- **Capability Layer** (#63): Containers as capability providers
- **HNSW Index** (#41): Semantic similarity search
- **MCP Router** (#66): Containers as MCP endpoints
- **Policy/WASM** (#43): Policy enforcement via WASM
- **CMS Connectors**: Containers as CMS storage abstraction

## Benefits
- **Unified Abstraction**: Single model for content + behavior
- **Semantic Discovery**: Find content by meaning, not just metadata
- **Policy Enforcement**: Built-in governance and compliance
- **Storage Flexibility**: Abstract over multiple storage providers
- **Capability Routing**: Route requests to capable containers

## Implementation Files
- `lib/cybernetic/containers/semantic_container.ex`
- `lib/cybernetic/containers/registry.ex`
- `lib/cybernetic/containers/policy_engine.ex`
- `lib/cybernetic/containers/bucket_manager.ex`

## Testing Requirements
- Unit tests for container CRUD
- Integration tests with HNSW
- Policy evaluation tests
- Multi-provider storage tests
- Performance benchmarks

## Labels
phase:Next, status:To Do

---

## #70 — CMS Connectors (WordPress/Contentful/Strapi/Sanity/Drupal/Ghost)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/70
- Opened: 2025-09-30 · Updated: 2025-09-30 · Comments: 0
- Labels: enhancement, phase:Later, status:To Do

## Overview
Build universal connectors for popular Content Management Systems to automatically sync content into Semantic Containers. Enable bidirectional data flow between CMS platforms and our semantic infrastructure.

## Supported Platforms

### Target CMS Systems
- **WordPress** - REST API / GraphQL
- **Contentful** - Delivery & Management APIs  
- **Strapi** - REST / GraphQL APIs
- **Sanity** - GROQ / GraphQL
- **Drupal** - JSON:API / GraphQL
- **Ghost** - Content & Admin APIs

## Core Features

### Webhook Ingestion
- [ ] Webhook endpoint registration per CMS
- [ ] Event parsing and normalization
- [ ] Automatic content extraction
- [ ] Change detection and deduplication
- [ ] Error handling and retry logic

### Content Transformation
- [ ] CMS-specific parsers for each platform
- [ ] Schema mapping to Semantic Container format
- [ ] Media asset handling and storage
- [ ] Metadata extraction and enrichment
- [ ] Relationship preservation

### Container Generation
- [ ] Automatic Semantic Container creation
- [ ] Embedding generation for content
- [ ] Capability inference from content type
- [ ] Policy inheritance from CMS permissions
- [ ] Bucket settings based on content characteristics

### Optional Write-back
- [ ] Bidirectional sync capabilities
- [ ] Container changes → CMS updates
- [ ] Conflict resolution strategies
- [ ] Audit trail for all changes
- [ ] Rollback capabilities

## Architecture

```
CMS Platform                 Cybernetic
    │                            │
    ├─ Webhook ────────────────→ │ Webhook Receiver
    │                            │      ↓
    │                            │ Parser/Normalizer
    │                            │      ↓
    │                            │ Container Generator
    │                            │      ↓
    │                            │ Semantic Container
    │                            │      ↓
    │ ←──────── Write-back ──── │ (Optional)
```

## Connector Specifications

### WordPress Connector
```elixir
defmodule Cybernetic.CMS.WordPress do
  @behaviour Cybernetic.CMS.Connector
  
  # Webhooks: wp_insert_post, wp_update_post, wp_trash_post
  # API: WP REST API v2
  # Auth: Application passwords / JWT
end
```

### Contentful Connector
```elixir
defmodule Cybernetic.CMS.Contentful do
  @behaviour Cybernetic.CMS.Connector
  
  # Webhooks: Entry.*, Asset.*, ContentType.*
  # API: Content Delivery API / Management API
  # Auth: API keys / OAuth
end
```

### Strapi Connector
```elixir
defmodule Cybernetic.CMS.Strapi do
  @behaviour Cybernetic.CMS.Connector
  
  # Webhooks: entry.*, media.*
  # API: REST / GraphQL
  # Auth: JWT / API tokens
end
```

## Configuration Schema
```yaml
cms_connectors:
  wordpress:
    - name: "main-site"
      url: "https://example.com"
      auth: 
        type: "app_password"
        credentials: "..."
      webhooks:
        - event: "post.published"
          container_policy: "public"
      write_back: true
      
  contentful:
    - name: "marketing"
      space_id: "abc123"
      environment: "master"
      auth:
        type: "api_key"
        key: "..."
      content_types:
        - "blogPost"
        - "landingPage"
```

## Integration Points
- **Semantic Containers** (#69): Target storage format
- **HNSW Index** (#41): Auto-index ingested content
- **Capability Layer** (#63): Infer capabilities from content
- **Policy Engine**: Map CMS permissions to container policies
- **Goldrush LLM-CDN** (#68): Cache generated embeddings

## Implementation Components
- [ ] Common connector behaviour/interface
- [ ] Platform-specific adapters (6 total)
- [ ] Webhook receiver GenServer
- [ ] Content parser/normalizer
- [ ] Container generator
- [ ] Write-back handler
- [ ] Configuration management
- [ ] Health monitoring per connector

## Testing Strategy
- Mock CMS endpoints for unit tests
- Integration tests with CMS sandboxes
- Webhook payload fixtures per platform
- Write-back verification tests
- Load tests for high-volume sites
- Failure recovery scenarios

## Observability
- Metrics per CMS connector:
  - Webhook receipts/sec
  - Container generation rate
  - Parse errors by type
  - Write-back success rate
- Alerts for:
  - Webhook failures
  - Auth expiration
  - Rate limit approaching
  - Parse error spikes

## Benefits
- **Unified Content Layer**: All CMS content in one semantic space
- **Cross-CMS Search**: Query content regardless of source
- **AI-Ready Content**: Automatic embeddings and capabilities
- **Governance**: Centralized policy enforcement
- **Flexibility**: Support multiple CMS platforms simultaneously

## Files
- `lib/cybernetic/cms/connector.ex` (behaviour)
- `lib/cybernetic/cms/wordpress.ex`
- `lib/cybernetic/cms/contentful.ex`
- `lib/cybernetic/cms/strapi.ex`
- `lib/cybernetic/cms/sanity.ex`
- `lib/cybernetic/cms/drupal.ex`
- `lib/cybernetic/cms/ghost.ex`
- `lib/cybernetic/cms/webhook_receiver.ex`
- `lib/cybernetic/cms/write_back.ex`

## Labels
phase:Later, status:To Do

---

## #71 — CBCP: Cybernetic Bucket Control Plane

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/71
- Opened: 2025-10-05 · Updated: 2025-10-05 · Comments: 0
- Labels: enhancement, phase:Next, status:To Do

## Overview
Implement the Cybernetic Bucket Control Plane (CBCP), a feedback-driven control system that continuously tunes throughput classes and placement tiers based on telemetry from Goldrush. This is the **core autonomic loop** that makes the system self-optimizing.

## Core Responsibilities

### 1. Throughput Classes (Rate Shaping)
Rate limiting and shaping for models and tools based on real-time telemetry.

#### Features
- [ ] **Per-Model Rate Limits**
  - Dynamic ≤1 rps enforcement per model
  - Token bucket implementation
  - Burst handling with backpressure
  
- [ ] **Per-Tool Rate Limits**
  - MCP tool-specific quotas
  - Circuit breakers for failing tools
  - Adaptive rate adjustment
  
- [ ] **Request Queueing**
  - Priority-based scheduling
  - Fair queuing across tenants
  - Timeout and TTL enforcement
  
- [ ] **Cost Optimization**
  - Track $/token across providers
  - Route to cheapest available model
  - Budget enforcement per tenant/project

#### Implementation
```elixir
defmodule Cybernetic.CBCP.ThroughputClass do
  @moduledoc """
  Manages rate shaping for models and tools
  """
  
  def enforce_limit(model_or_tool, request) do
    # 1. Check current rate
    # 2. Apply token bucket
    # 3. Queue or reject if over limit
    # 4. Emit telemetry
  end
  
  def update_limits(telemetry_data) do
    # Called by feedback loop from Goldrush
    # Adjust limits based on p50/p95, error rates
  end
end
```

### 2. Placement Tiers (Storage Optimization)
Automatic data placement across storage tiers based on access patterns.

#### Tier Definitions
- **Hot (S3/R2/MinIO)**: Frequent access, <100ms latency, pre-signed URLs
- **Warm (S3 Infrequent Access)**: Occasional access, <1s retrieval
- **Cold (S3 Glacier)**: Archive, minutes-to-hours retrieval
- **HB (Holographic-Blockchain)**: Optional anchoring for provenance

#### Features
- [ ] **Access Pattern Tracking**
  - Count reads/writes per container
  - Track time since last access
  - Measure retrieval latency
  
- [ ] **Automatic Promotion/Demotion**
  - Hot threshold: >10 accesses/day
  - Warm threshold: 1-10 accesses/week
  - Cold threshold: <1 access/month
  - Promotion on cache miss penalty
  
- [ ] **Cost-Aware Placement**
  - Calculate storage cost per tier
  - Factor in retrieval costs
  - Optimize for total cost of ownership
  
- [ ] **Pre-Signed URL Management**
  - Generate on-demand for hot tier
  - Cache pre-signed URLs (TTL-based)
  - Revoke on policy changes

#### Implementation
```elixir
defmodule Cybernetic.CBCP.PlacementTier do
  @moduledoc """
  Manages storage tier placement and optimization
  """
  
  def evaluate_placement(container_id) do
    # 1. Get access stats from telemetry
    # 2. Calculate tier score
    # 3. Promote/demote if needed
    # 4. Emit placement event
  end
  
  def schedule_tier_sweep() do
    # Periodic job to review all containers
    # Batch tier transitions
  end
end
```

### 3. Feedback Loop Integration

```
Goldrush Telemetry → CBCP Analyzer → Policy Updates → Executors/Storage
       ↑                                                        |
       └────────────── Continuous Monitoring ──────────────────┘
```

#### Telemetry Inputs
- **From Goldrush**:
  - p50/p95/p99 latencies
  - Request collapse ratio (fan-in effectiveness)
  - Token spend per model
  - Error rates per tool/model
  - Cache hit rates
  
- **From Storage**:
  - Access patterns per container
  - Retrieval latency by tier
  - Storage costs per tier

#### Control Outputs
- **To MCP Router**: Updated rate limits
- **To Executors**: Throughput constraints
- **To Storage**: Tier placement directives
- **To Cache**: Eviction/warming policies

#### Loop Frequency
- Real-time: Rate limit adjustments (<1s)
- Short-term: Placement reviews (hourly)
- Long-term: Cost optimization (daily)

## Architecture Position

CBCP sits at the **control plane** layer and closes the autonomic loop:

```
User Request → Router → Planner → Executor → Response
                ↓         ↓         ↓
            Telemetry → Goldrush → CBCP → Tune All Components
```

## Integration Points
- **Goldrush** (#8/#31): Primary telemetry source
- **MCP Router** (#66): Apply throughput classes
- **Executors** (#65): Enforce rate limits during execution
- **Semantic Containers** (#69): Placement tier metadata
- **Storage Layer**: S3/R2/MinIO, optional IPFS (#34), optional HB

## Benefits
- **Self-Optimization**: System tunes itself based on actual usage
- **Cost Control**: Automatic tier placement minimizes storage costs
- **Performance**: Hot data stays fast, cold data stays cheap
- **Reliability**: Rate limits prevent provider quota exhaustion
- **Observability**: Central control point for all tuning decisions

## Implementation Files
- `lib/cybernetic/cbcp/throughput_class.ex`
- `lib/cybernetic/cbcp/placement_tier.ex`
- `lib/cybernetic/cbcp/analyzer.ex`
- `lib/cybernetic/cbcp/policy_updater.ex`

## Testing Requirements
- Unit tests for rate limiting algorithms
- Simulation tests for tier placement
- Integration tests with Goldrush telemetry
- Load tests for feedback loop latency
- Cost optimization validation

## Metrics
- Rate limit enforcement accuracy
- Tier placement decision latency
- Cost savings from optimization
- False promotion/demotion rates
- Feedback loop overhead

## Labels
phase:Next, status:To Do

---

## #72 — Frontend/UX Layer (Semantic Search & Chat)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/72
- Opened: 2025-10-05 · Updated: 2025-10-05 · Comments: 0
- Labels: enhancement, phase:Later, status:To Do

## Overview
Build the user-facing frontend layer that provides semantic search, container catalog browsing, and conversational chat interfaces for interacting with the cybernetic system.

## Core Features

### 1. Semantic Container Catalog
Browse and explore all indexed semantic containers.

#### Features
- [ ] **Container Listing**
  - Paginated view of all containers
  - Metadata display (title, type, created, updated)
  - Thumbnail/preview generation
  - Filtering by tags, capabilities, policies
  
- [ ] **Container Details**
  - Full metadata view
  - Capability list with constraints
  - Policy and RBAC visualization
  - Storage tier and access stats
  - Provenance (CIDs, HoloCID if anchored)
  
- [ ] **Bulk Operations**
  - Multi-select containers
  - Batch policy updates
  - Tier migration
  - Export/download

### 2. Semantic Search Interface
Powerful search driven by HNSW vector similarity.

#### Features
- [ ] **Natural Language Queries**
  - "Find documents about refund policies"
  - "Show me similar content to this"
  - Free-text search with semantic understanding
  
- [ ] **"Find Similar" Function**
  - Given a container, find K nearest neighbors
  - Visual similarity clustering
  - Explanation of similarity (shared capabilities, embeddings)
  
- [ ] **Advanced Filters**
  - Combine semantic + metadata filters
  - Capability constraints (e.g., "transformable AND public")
  - Date ranges, authors, tags
  - Cost/latency constraints
  
- [ ] **Search Results**
  - Ranked by similarity score
  - Preview snippets
  - Quick actions (view, download, chat)
  - Visual similarity heatmap

### 3. Conversational Chat Interface
Interactive Q&A with the semantic knowledge base.

#### Features
- [ ] **Chat Sessions**
  - Persistent conversation history
  - Context-aware responses
  - Multi-turn dialogue
  
- [ ] **Query Modes**
  - **Search**: Find existing containers
  - **Generate**: Create new content via LLM
  - **Transform**: Apply tools to containers
  - **Analyze**: Extract insights from containers
  
- [ ] **Rich Responses**
  - Markdown rendering
  - Code highlighting
  - Image/media embedding
  - Provenance citations (CIDs as footnotes)
  
- [ ] **Suggested Actions**
  - "Show me similar containers"
  - "Export this result"
  - "Update container policy"
  - "Create a workflow from this"

### 4. Visual Analytics Dashboard

#### Metrics Display
- [ ] **System Health**
  - Request throughput
  - Cache hit rates
  - Average latency (p50/p95/p99)
  - Cost per day
  
- [ ] **Container Stats**
  - Total containers by type
  - Storage by tier
  - Most accessed containers
  - Growth over time
  
- [ ] **HNSW Index Stats**
  - Index size
  - Query performance
  - Similarity distribution

## Technology Stack

### Frontend Framework
- **Primary**: Phoenix LiveView (real-time, Elixir-native)
- **Alternative**: React/Next.js (if rich client needed)

### Component Libraries
- TailwindCSS for styling
- Heroicons for icons
- Chart.js or D3.js for visualizations

### Real-time Updates
- Phoenix Channels (WebSocket)
- Live updates for search results, chat, metrics

## User Flows

### Flow 1: Semantic Search
```
User → Types query → Frontend → MCP Router
                                     ↓
                              HNSW Search
                                     ↓
                              Ranked Results
                                     ↓
                         Frontend → Display + Actions
```

### Flow 2: Chat Q&A
```
User → Asks question → Frontend → Planner
                                      ↓
                                  DAG Plan
                                      ↓
                                  Executor
                                      ↓
                              LLM/Tool Invocation
                                      ↓
                         Frontend → Stream Response
```

### Flow 3: Find Similar
```
User → Selects container → Frontend → HNSW KNN query
                                            ↓
                                    Similar containers
                                            ↓
                                Frontend → Visual cluster
```

## Integration Points
- **MCP Router** (#66): Query submission
- **HNSW Index** (#41/#63): Semantic search backend
- **Planner/Executors** (#64/#65): Chat Q&A execution
- **Semantic Containers** (#69): Data model
- **CBCP** (#71): Real-time metrics

## Security Considerations
- **RBAC Integration**: Respect container policies
- **Authentication**: User login/session management
- **Authorization**: Filter results by user permissions
- **Audit Logging**: Track user actions

## Implementation Files
- `lib/cybernetic_web/live/catalog_live.ex`
- `lib/cybernetic_web/live/search_live.ex`
- `lib/cybernetic_web/live/chat_live.ex`
- `lib/cybernetic_web/live/dashboard_live.ex`
- `lib/cybernetic_web/components/container_card.ex`
- `assets/js/app.js`
- `assets/css/app.css`

## Testing Requirements
- Component tests for LiveView modules
- E2E tests for user flows
- Accessibility testing (WCAG)
- Performance testing (render times)
- Cross-browser compatibility

## Benefits
- **Discoverability**: Users can find content by meaning
- **Interactivity**: Real-time search and chat
- **Transparency**: Provenance and policy visibility
- **Self-Service**: Users explore without code

## Labels
phase:Later, status:To Do

---

## #73 — Ingest Pipeline (Fetch, Normalize, Containerize, Index)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/73
- Opened: 2025-10-05 · Updated: 2025-10-05 · Comments: 0
- Labels: enhancement, phase:Next, status:To Do

## Overview
Implement a unified ingest pipeline that fetches content from various sources, normalizes it into a consistent format, builds Semantic Containers, generates embeddings, and indexes everything for search.

## Pipeline Stages

### 1. Fetcher
Retrieve content from configured sources with proper error handling.

#### Features
- [ ] **Source Adapters**
  - S3 events (SNS→SQS)
  - Google Drive Changes API
  - CMS webhooks (WordPress, Contentful, etc.)
  - HTTP/HTTPS URLs
  - Local filesystem
  
- [ ] **Content Retrieval**
  - Stream large files efficiently
  - Resume on failure
  - Checksum validation
  - Deduplication via CID
  
- [ ] **Event Processing**
  - Handle create/update/delete events
  - Batch processing for efficiency
  - Rate limiting per source
  - Dead letter queue for failures

#### Implementation
```elixir
defmodule Cybernetic.Ingest.Fetcher do
  def fetch(source_event) do
    # 1. Determine source type
    # 2. Retrieve content (stream if large)
    # 3. Compute CID
    # 4. Check for existing container
    # 5. Emit fetch completion event
  end
end
```

### 2. Normalizer
Transform diverse content formats into a canonical representation.

#### Supported Formats
- [ ] **Documents**
  - HTML → Markdown (preserve structure)
  - PDF → Text (OCR if needed)
  - DOCX/ODT → Markdown
  - LaTeX → Markdown/Text
  
- [ ] **Media**
  - Images → Metadata + OCR text
  - Audio → Transcription (Whisper)
  - Video → Frames + transcription
  
- [ ] **Structured Data**
  - JSON/YAML → Preserved
  - CSV/Excel → Tables
  - XML → JSON

- [ ] **Code**
  - Source files → Syntax highlighted + AST metadata
  - Jupyter notebooks → Cells + outputs

#### Features
- [ ] **Format Detection**
  - MIME type detection
  - File extension mapping
  - Magic number checking
  
- [ ] **Content Extraction**
  - Title, headings, sections
  - Metadata (author, dates, tags)
  - Links and references
  - Embedded media
  
- [ ] **OCR Integration**
  - Tesseract for images
  - PDF text layer extraction
  - Language detection
  
- [ ] **Chunking Strategies**
  - Split large documents
  - Preserve context windows
  - Overlapping chunks for continuity

#### Implementation
```elixir
defmodule Cybernetic.Ingest.Normalizer do
  def normalize(content, mime_type) do
    # 1. Detect format
    # 2. Parse with appropriate parser
    # 3. Extract text + metadata
    # 4. Apply chunking if needed
    # 5. Return normalized content
  end
end
```

### 3. Container Builder
Create Semantic Containers from normalized content.

#### Features
- [ ] **Capability Inference**
  - Detect content type → infer capabilities
  - "article" → ["summarize", "query", "translate"]
  - "code" → ["execute", "explain", "refactor"]
  - "image" → ["ocr", "describe", "transform"]
  
- [ ] **Policy Assignment**
  - Map source permissions to container policy
  - Default policies by content type
  - RBAC from CMS/Drive permissions
  
- [ ] **Metadata Enrichment**
  - Extract entities (NER)
  - Classify topics
  - Detect language
  - Compute readability scores
  
- [ ] **Bucket Settings**
  - Determine initial tier (hot/warm/cold)
  - Set replication based on importance
  - Configure TTL for ephemeral content

#### Implementation
```elixir
defmodule Cybernetic.Ingest.ContainerBuilder do
  def build(normalized_content, source_metadata) do
    %SemanticContainer{
      content_root: compute_cid(normalized_content),
      embedding: nil,  # Generated in next stage
      capabilities: infer_capabilities(normalized_content),
      policy: derive_policy(source_metadata),
      bucket_settings: determine_bucket(normalized_content),
      # ... metadata
    }
  end
end
```

### 4. Embedding Generator
Generate vector embeddings for semantic search.

#### Features
- [ ] **Batch Processing**
  - Group multiple containers
  - Single req_llm batch call
  - Progress tracking
  
- [ ] **Validation**
  - Dimension checking
  - L2 normalization
  - Quality thresholds
  
- [ ] **Caching**
  - Skip if embedding exists
  - CID-based lookup
  - Shared cache across nodes
  
- [ ] **Usage Accounting**
  - Track token usage
  - Budget enforcement
  - Cost attribution

#### Implementation
```elixir
defmodule Cybernetic.Ingest.EmbeddingGenerator do
  def generate_embeddings(containers) do
    # 1. Extract text for embedding
    # 2. Check cache by CID
    # 3. Batch generate missing embeddings
    # 4. Validate and normalize
    # 5. Update containers
  end
end
```

### 5. Indexer
Add containers to HNSW index and storage.

#### Features
- [ ] **HNSW Upsert**
  - Index vector + metadata
  - Apply constraints
  - Handle updates
  
- [ ] **Storage Write**
  - Write to S3 hot tier
  - Store sidecars (metadata, policy)
  - Optional IPFS pin
  - Optional HB anchor
  
- [ ] **Completion Tracking**
  - Mark container as indexed
  - Emit completion event
  - Update catalog

## Pipeline Orchestration

### Flow Architecture
```
Source Event → Fetcher → Normalizer → Container Builder
                                              ↓
                                    Embedding Generator
                                              ↓
                                    HNSW + Storage Indexer
                                              ↓
                                    Search Ready
```

### Error Handling
- Retry transient failures (network, rate limits)
- Dead letter queue for permanent failures
- Partial completion tracking
- Manual review queue for complex failures

### Parallelization
- Concurrent fetching from multiple sources
- Parallel normalization per document
- Batch embedding generation
- Concurrent indexing

## Integration Points
- **Source Connectors**: S3 (#TBD), Drive (#TBD), CMS (#70)
- **Semantic Containers** (#69): Output data model
- **Embeddings** (#63): req_llm integration
- **HNSW Index** (#41/#63): Vector indexing
- **CBCP** (#71): Initial tier placement

## Configuration Example
```yaml
ingest:
  fetchers:
    s3:
      enabled: true
      queue: "s3-events-queue"
      batch_size: 10
    drive:
      enabled: true
      poll_interval: 300
    cms:
      enabled: true
      webhook_path: "/webhooks/cms"
      
  normalizers:
    ocr:
      enabled: true
      languages: ["eng", "spa"]
    chunking:
      max_chunk_size: 2000
      overlap: 200
      
  embeddings:
    model: "text-embedding-3-small"
    batch_size: 100
    cache_ttl: 86400
```

## Implementation Files
- `lib/cybernetic/ingest/fetcher.ex`
- `lib/cybernetic/ingest/normalizer.ex`
- `lib/cybernetic/ingest/container_builder.ex`
- `lib/cybernetic/ingest/embedding_generator.ex`
- `lib/cybernetic/ingest/indexer.ex`
- `lib/cybernetic/ingest/pipeline.ex`

## Testing Requirements
- Unit tests per stage
- Integration tests end-to-end
- Format-specific parser tests
- Load tests with large files
- Failure recovery tests

## Benefits
- **Universal Ingestion**: Single pipeline for all sources
- **Automatic Indexing**: Content becomes searchable immediately
- **Format Agnostic**: Handle any content type
- **Quality**: Validation and normalization ensure consistency

## Labels
phase:Next, status:To Do

---

## #74 — Google Drive Connector (Changes API Integration)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/74
- Opened: 2025-10-05 · Updated: 2025-10-05 · Comments: 0
- Labels: enhancement, phase:Next, status:To Do

## Overview
Implement a Google Drive connector that uses the Changes API to monitor file/folder changes and automatically sync content into Semantic Containers. Complements S3 and CMS connectors for comprehensive content ingestion.

## Core Features

### 1. Changes API Integration
Monitor Drive for file/folder changes in real-time.

#### Features
- [ ] **Change Polling**
  - Long-polling via Changes API
  - Incremental change tokens
  - Page-based iteration
  - Rate limit compliance (10 QPS)
  
- [ ] **Event Types**
  - File created
  - File modified
  - File deleted
  - File moved/renamed
  - Permissions changed
  
- [ ] **Filtering**
  - Watch specific folders
  - File type filters (docs, sheets, slides, PDFs, images)
  - Exclude patterns (.tmp, ~, etc.)
  - Team Drive support

#### Implementation
```elixir
defmodule Cybernetic.Connectors.GoogleDrive do
  use GenServer
  
  def start_link(config) do
    GenServer.start_link(__MODULE__, config, name: __MODULE__)
  end
  
  def init(config) do
    # 1. Authenticate via OAuth2
    # 2. Get initial change token
    # 3. Schedule polling
    {:ok, %{token: nil, config: config}}
  end
  
  def handle_info(:poll_changes, state) do
    # 1. Call Changes API with token
    # 2. Process changes
    # 3. Update token
    # 4. Schedule next poll
  end
end
```

### 2. Authentication & Authorization

#### OAuth2 Flow
- [ ] **Service Account** (recommended for automation)
  - JSON key file
  - Domain-wide delegation for Workspace
  - Automatic token refresh
  
- [ ] **OAuth2 User Flow** (alternative)
  - Authorization code flow
  - Refresh token storage
  - Token expiry handling

#### Permission Mapping
- [ ] **Drive Permissions → Container Policy**
  - Public links → public policy
  - Anyone with link → restricted policy
  - Specific users/groups → RBAC mapping
  - Team Drive inheritance

### 3. Content Fetching

#### Export Formats
- [ ] **Google Docs** → Markdown/HTML
- [ ] **Google Sheets** → CSV/Excel
- [ ] **Google Slides** → PDF/Images
- [ ] **Google Forms** → JSON
- [ ] **Native Files** → Direct download

#### Features
- [ ] **Revision Tracking**
  - Detect version changes
  - Store revision history
  - Diff generation
  
- [ ] **Media Handling**
  - Download images/videos
  - Thumbnail generation
  - EXIF metadata extraction
  
- [ ] **Batch Downloads**
  - Parallel fetching
  - Connection pooling
  - Retry with exponential backoff

### 4. Change Processing Pipeline

```
Drive Change → Fetch File → Export to Format → Normalize
                                                    ↓
                                          Container Builder
                                                    ↓
                                          Ingest Pipeline (#73)
```

#### Features
- [ ] **Deduplication**
  - Skip if CID unchanged
  - Update metadata only if needed
  - Version comparison
  
- [ ] **Deletion Handling**
  - Mark containers as deleted
  - Optionally purge from index
  - Retain provenance
  
- [ ] **Move/Rename**
  - Update container metadata
  - Preserve relationships
  - Update search index

### 5. Webhook Support (Optional)

#### Push Notifications
- [ ] **Webhook Endpoint**
  - Receive Drive push notifications
  - Verify signatures
  - Process immediately
  
- [ ] **Channel Management**
  - Create notification channels
  - Renew before expiry
  - Handle channel failures

## Configuration

```yaml
google_drive:
  auth:
    type: service_account
    key_file: "path/to/service-account.json"
    subject: "user@example.com"  # For domain-wide delegation
    
  monitoring:
    poll_interval: 300  # 5 minutes
    folders:
      - id: "root"
        recursive: true
      - id: "0B1234abcdef"
        recursive: false
        
  filters:
    include_types:
      - "application/vnd.google-apps.document"
      - "application/vnd.google-apps.spreadsheet"
      - "application/pdf"
    exclude_patterns:
      - "*.tmp"
      - "~*"
      
  export:
    docs_format: "text/markdown"
    sheets_format: "text/csv"
    slides_format: "application/pdf"
    
  permissions:
    map_to_rbac: true
    default_policy: "private"
```

## Integration Points
- **Ingest Pipeline** (#73): Feed normalized content
- **Semantic Containers** (#69): Output format
- **MCP Router** (#66): Optional MCP wrapper
- **CBCP** (#71): Tier placement based on Drive metadata

## API Quotas & Limits

### Google Drive API Limits
- **Queries**: 12,000 per minute per project
- **Downloads**: 10,000 per minute per project
- **Changes**: 500 per minute per user

### Optimization Strategies
- Batch requests where possible
- Cache file metadata
- Use partial responses (fields parameter)
- Implement exponential backoff

## Implementation Files
- `lib/cybernetic/connectors/google_drive/client.ex`
- `lib/cybernetic/connectors/google_drive/changes_monitor.ex`
- `lib/cybernetic/connectors/google_drive/file_fetcher.ex`
- `lib/cybernetic/connectors/google_drive/permission_mapper.ex`
- `lib/cybernetic/connectors/google_drive/export.ex`

## Testing Requirements
- Mock Drive API responses
- Integration tests with test Drive account
- Change event fixtures
- Permission mapping tests
- Export format validation
- Rate limit handling tests

## Security Considerations
- **Credential Storage**: Encrypted service account keys
- **Token Security**: Secure refresh token storage
- **Access Scope**: Minimal required scopes
- **Audit Logging**: Track all Drive access

## Observability

### Metrics
- Changes processed per minute
- Files fetched per hour
- Export failures by type
- API quota usage
- Permission mapping errors

### Alerts
- OAuth token expiration approaching
- API quota threshold (80%)
- High error rate
- Channel expiration

## Benefits
- **Automatic Sync**: Drive content auto-indexed
- **Real-time**: Changes reflected quickly (5-min polling)
- **Permission Aware**: Respects Drive access controls
- **Format Support**: Handle native Google formats

## Dependencies
- Google Drive API v3
- OAuth2 client library
- Ingest Pipeline (#73)
- Semantic Containers (#69)

## Labels
phase:Next, status:To Do

---

## #76 — Storage Abstraction Layer (Adapter Pattern)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/76
- Opened: 2025-10-09 · Updated: 2025-10-09 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement a pluggable storage abstraction layer using the adapter pattern (proven by Foxel). This becomes the **foundation** for CBCP's placement tiers, enabling seamless multi-backend storage with hot/warm/cold tier management.

## Why This Matters (Critical Path)
- **Blocks**: CBCP Placement Tiers (#71) cannot work without this
- **Enables**: Semantic Containers (#69) to be storage-agnostic
- **Proven**: Foxel demonstrates this pattern works in production
- **Foundation**: Everything writes to storage through this layer

## Core Abstraction

```elixir
defmodule Cybernetic.Storage.Backend do
  @moduledoc """
  Behaviour for pluggable storage backends.
  Inspired by Foxel's adapter pattern.
  """
  
  @type blob_id :: String.t()
  @type metadata :: map()
  
  @callback put(blob_id, binary, metadata) :: {:ok, url} | {:error, term}
  @callback get(blob_id) :: {:ok, binary} | {:error, term}
  @callback delete(blob_id) :: :ok | {:error, term}
  @callback exists?(blob_id) :: boolean
  @callback generate_presigned_url(blob_id, ttl_seconds) :: {:ok, url} | {:error, term}
  @callback list_prefix(prefix) :: {:ok, [blob_id]} | {:error, term}
end
```

## Concrete Implementations

### 1. S3-Compatible Backend (Hot Tier - MVP)
```elixir
defmodule Cybernetic.Storage.S3Backend do
  @behaviour Cybernetic.Storage.Backend
  
  # ExAws for S3/R2/MinIO/Backblaze B2
  # Handles: put, get, delete, presigned URLs
  # Metrics: latency, cost per operation
end
```

### 2. Local Filesystem Backend (Dev/Test)
```elixir
defmodule Cybernetic.Storage.LocalBackend do
  @behaviour Cybernetic.Storage.Backend
  
  # File.write/read for local development
  # Simulates tiers via subdirectories
end
```

### 3. IPFS Backend (Optional - Stretch)
```elixir
defmodule Cybernetic.Storage.IPFSBackend do
  @behaviour Cybernetic.Storage.Backend
  
  # IPFS HTTP API for pinning
  # Returns CID as blob_id
  # Related to #34
end
```

## Storage Manager (Router)

```elixir
defmodule Cybernetic.Storage.Manager do
  @moduledoc """
  Routes storage operations to appropriate backend based on:
  - Tier (hot/warm/cold)
  - Container policy
  - CBCP placement decisions
  """
  
  def put(container_id, blob, tier \\ :hot) do
    backend = backend_for_tier(tier)
    blob_id = generate_blob_id(container_id)
    
    with {:ok, url} <- backend.put(blob_id, blob, metadata) do
      # Record in registry
      Registry.record_blob(container_id, blob_id, tier, backend)
      {:ok, %{blob_id: blob_id, url: url, tier: tier}}
    end
  end
  
  def get(container_id) do
    # Lookup tier from registry
    # Route to appropriate backend
    # Emit telemetry (cache hit/miss, latency)
  end
  
  def promote(container_id, new_tier) do
    # CBCP calls this to move between tiers
    # Copy from cold → hot, delete from cold
  end
  
  defp backend_for_tier(:hot), do: Cybernetic.Storage.S3Backend
  defp backend_for_tier(:warm), do: Cybernetic.Storage.S3Backend  # Different storage class
  defp backend_for_tier(:cold), do: Cybernetic.Storage.GlacierBackend
end
```

## Tier Configuration

```yaml
storage:
  backends:
    hot:
      adapter: s3
      bucket: "cybernetic-hot"
      region: "us-west-2"
      endpoint: null  # Use AWS
      storage_class: "STANDARD"
      
    warm:
      adapter: s3
      bucket: "cybernetic-warm"
      storage_class: "STANDARD_IA"
      
    cold:
      adapter: s3
      bucket: "cybernetic-cold"
      storage_class: "GLACIER_IR"
      
    ipfs:
      adapter: ipfs
      api_url: "http://localhost:5001"
      enabled: false
```

## Integration with CBCP

```
CBCP Placement Decision → Storage.Manager.promote(container_id, :hot)
                                    ↓
                          Backend copies blob to hot tier
                                    ↓
                          Registry updated with new tier
                                    ↓
                          Telemetry emitted to Goldrush
```

## Metadata Sidecars

Each blob has a sidecar for metadata:
- `{blob_id}.blob` - The actual content
- `{blob_id}.meta.json` - Metadata (policy, capabilities, embedding)

```json
{
  "container_id": "uuid",
  "tier": "hot",
  "backend": "s3",
  "created_at": "2025-10-05T00:00:00Z",
  "last_accessed": "2025-10-05T04:30:00Z",
  "access_count": 42,
  "size_bytes": 1024000,
  "content_type": "application/pdf",
  "embedding_cid": "Qm..."
}
```

## Registry (ETS/PostgreSQL)

Track which container lives where:
```sql
CREATE TABLE blob_registry (
  container_id UUID PRIMARY KEY,
  blob_id TEXT NOT NULL,
  tier TEXT NOT NULL,  -- hot, warm, cold
  backend TEXT NOT NULL,  -- s3, ipfs, local
  url TEXT,
  created_at TIMESTAMPTZ,
  last_accessed TIMESTAMPTZ,
  access_count INTEGER DEFAULT 0
);
```

## Benefits (Why This Is Critical)

1. **Enables CBCP** - Can't do tier placement without abstraction
2. **Cost Optimization** - Move cold data to cheap storage automatically
3. **Future-Proof** - Easy to add new backends (Cloudflare R2, Wasabi, etc.)
4. **Testing** - Use LocalBackend in tests, S3 in prod
5. **Proven Pattern** - Foxel validates this works at scale

## Implementation Order

### Phase 1 (MVP - Blocks CBCP)
- [ ] Storage.Backend behaviour
- [ ] S3Backend implementation
- [ ] LocalBackend for testing
- [ ] Storage.Manager router
- [ ] PostgreSQL registry table

### Phase 2 (CBCP Integration)
- [ ] Tier promotion/demotion logic
- [ ] CBCP feedback loop integration
- [ ] Telemetry for access patterns

### Phase 3 (Optional)
- [ ] IPFSBackend
- [ ] Multi-region support
- [ ] Replication policies

## Files
- `lib/cybernetic/storage/backend.ex`
- `lib/cybernetic/storage/s3_backend.ex`
- `lib/cybernetic/storage/local_backend.ex`
- `lib/cybernetic/storage/manager.ex`
- `lib/cybernetic/storage/registry.ex`
- `priv/repo/migrations/*_create_blob_registry.exs`

## Testing
- Unit tests per backend
- Integration tests with MinIO (S3-compatible)
- Tier promotion/demotion tests
- Concurrent access tests

## Labels
phase:Now, status:To Do, priority:critical

---

## #77 — Async Worker Pattern for Background Processing

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/77
- Opened: 2025-10-09 · Updated: 2025-10-09 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement an async worker pattern (proven by Foxel's "Task Processing Center") for CPU/IO-intensive operations that should never block the main request flow. Critical for embedding generation, indexing, and tier migrations.

## Why This Matters (Critical Path)
- **Proven**: Foxel demonstrates this pattern prevents blocking
- **Scalability**: Embedding generation can take seconds - can't block API
- **Reliability**: Failed jobs retry automatically
- **Observability**: Track job progress and failures

## The Problem Without Async Workers

```
User uploads file → Generate embedding (5s) → Index HNSW (2s) → Response
                          ↑ USER WAITS 7+ SECONDS ↑
```

## The Solution With Async Workers

```
User uploads file → Enqueue job → Immediate response (200ms)
                        ↓
                  Background Worker → Generate embedding → Index → Done
                                          ↑ USER DOESN'T WAIT ↑
```

## Architecture

### Job Queue (Oban - Battle-tested Elixir Library)

```elixir
# mix.exs
{:oban, "~> 2.18"}
```

Benefits:
- PostgreSQL-backed (no Redis needed)
- Automatic retries with backoff
- Cron-like scheduling
- Job uniqueness guarantees
- Built-in UI for monitoring

### Worker Definitions

#### 1. Embedding Generation Worker
```elixir
defmodule Cybernetic.Workers.EmbeddingWorker do
  use Oban.Worker, queue: :embeddings, max_attempts: 3
  
  @impl Oban.Worker
  def perform(%Job{args: %{"container_id" => id, "content" => text}}) do
    # 1. Check cache by CID
    # 2. Call req_llm batch embedding
    # 3. Validate and normalize
    # 4. Update container with embedding
    # 5. Enqueue IndexWorker
    
    with {:ok, embedding} <- ReqLLM.Embedding.generate(text),
         :ok <- Containers.update_embedding(id, embedding) do
      
      # Chain to indexing
      %{container_id: id, embedding: embedding}
      |> IndexWorker.new()
      |> Oban.insert()
      
      :ok
    end
  end
end
```

#### 2. HNSW Index Worker
```elixir
defmodule Cybernetic.Workers.IndexWorker do
  use Oban.Worker, queue: :indexing, max_attempts: 3
  
  @impl Oban.Worker
  def perform(%Job{args: %{"container_id" => id, "embedding" => vec}}) do
    # 1. Upsert to HNSW index
    # 2. Update container status = :indexed
    # 3. Emit telemetry
    
    HNSW.upsert(id, vec)
    Containers.mark_indexed(id)
    :ok
  end
end
```

#### 3. Tier Migration Worker
```elixir
defmodule Cybernetic.Workers.TierMigrationWorker do
  use Oban.Worker, queue: :storage, max_attempts: 5
  
  @impl Oban.Worker
  def perform(%Job{args: %{"container_id" => id, "from" => from_tier, "to" => to_tier}}) do
    # 1. Copy blob from source tier to dest tier
    # 2. Update registry
    # 3. Delete from source tier (if successful)
    # 4. Emit telemetry to CBCP
    
    Storage.Manager.migrate(id, from: from_tier, to: to_tier)
  end
end
```

#### 4. Periodic Cleanup Worker
```elixir
defmodule Cybernetic.Workers.CleanupWorker do
  use Oban.Worker, queue: :maintenance
  
  @impl Oban.Worker
  def perform(_job) do
    # Scheduled via cron: "0 2 * * *" (2am daily)
    # 1. Purge expired pre-signed URLs
    # 2. Clean old Nonce+Bloom filters
    # 3. Compact HNSW index
    
    :ok
  end
end
```

## Queue Configuration

```elixir
# config/config.exs
config :cybernetic, Oban,
  repo: Cybernetic.Repo,
  queues: [
    embeddings: 10,      # 10 concurrent embedding jobs
    indexing: 5,         # 5 concurrent index operations
    storage: 3,          # 3 concurrent tier migrations
    maintenance: 1       # 1 maintenance job at a time
  ],
  plugins: [
    # Automatic job pruning
    {Oban.Plugins.Pruner, max_age: 86400},
    
    # Cron scheduling
    {Oban.Plugins.Cron,
     crontab: [
       {"0 2 * * *", Cybernetic.Workers.CleanupWorker},
       {"*/5 * * * *", Cybernetic.Workers.TierReviewWorker}
     ]}
  ]
```

## Job Enqueueing Patterns

### Pattern 1: Single Job
```elixir
# From Ingest Pipeline
def after_content_normalized(container_id, content) do
  %{container_id: container_id, content: content}
  |> EmbeddingWorker.new()
  |> Oban.insert()
end
```

### Pattern 2: Batch Jobs
```elixir
# Bulk import
containers
|> Enum.map(fn c -> 
  EmbeddingWorker.new(%{container_id: c.id, content: c.text})
end)
|> Oban.insert_all()
```

### Pattern 3: Job Chaining
```elixir
# Embedding → Indexing → Notification
EmbeddingWorker (completes) → enqueues IndexWorker
                                      ↓
                              IndexWorker (completes) → enqueues NotificationWorker
```

### Pattern 4: Scheduled Jobs
```elixir
# CBCP tier review every 5 minutes (via cron plugin)
# No manual enqueueing needed
```

## Error Handling & Retries

### Automatic Retry with Backoff
```elixir
use Oban.Worker, 
  queue: :embeddings,
  max_attempts: 5,
  priority: 1  # 0-3, lower = higher priority
  
# Retries after: 15s, 2m, 10m, 30m, 2h
```

### Dead Letter Queue
Failed jobs after max_attempts → Oban stores with error details
- Monitor via Oban.Web UI
- Manual retry if needed
- Alert on high failure rate

## Monitoring & Observability

### Oban Web UI (Built-in)
```elixir
# lib/cybernetic_web/router.ex
import Oban.Web.Router

scope "/admin" do
  pipe_through :admin_auth
  oban_dashboard "/jobs"
end
```

Shows:
- Active jobs per queue
- Success/failure rates
- Job durations
- Retry history

### Telemetry Events
```elixir
# Oban emits telemetry automatically
:telemetry.attach_many(
  "oban-logger",
  [
    [:oban, :job, :start],
    [:oban, :job, :stop],
    [:oban, :job, :exception]
  ],
  &Cybernetic.Telemetry.handle_oban_event/4,
  []
)
```

Feed to Goldrush:
- Job queue depth
- Processing latency
- Failure rates
- Worker utilization

## Integration Points

### Ingest Pipeline (#73)
```
Content Normalized → Enqueue EmbeddingWorker → Continue immediately
                           ↓ (async)
                    Worker generates embedding
                           ↓
                    Enqueue IndexWorker
                           ↓ (async)
                    HNSW indexed, search ready
```

### CBCP (#71)
```
CBCP decides tier demotion → Enqueue TierMigrationWorker
                                    ↓ (async)
                             Worker migrates blob hot→cold
                                    ↓
                             Registry updated
```

### Embedding Layer (#63)
```
Batch embedding request → Enqueue N EmbeddingWorkers
                                ↓ (parallel processing)
                         10 workers process concurrently
```

## Benefits

1. **Never Block Users** - API responds instantly
2. **Automatic Retries** - Transient failures handled
3. **Horizontal Scaling** - Add more queue workers
4. **Observability** - Built-in job monitoring
5. **Proven** - Foxel validates pattern works

## Implementation Order

### Phase 1 (MVP)
- [ ] Add Oban dependency
- [ ] Create EmbeddingWorker
- [ ] Create IndexWorker
- [ ] Configure queues
- [ ] Basic monitoring

### Phase 2 (CBCP)
- [ ] TierMigrationWorker
- [ ] TierReviewWorker (cron)
- [ ] CleanupWorker (cron)

### Phase 3 (Optimization)
- [ ] Job prioritization
- [ ] Rate limiting per queue
- [ ] Advanced monitoring/alerting

## Files
- `lib/cybernetic/workers/embedding_worker.ex`
- `lib/cybernetic/workers/index_worker.ex`
- `lib/cybernetic/workers/tier_migration_worker.ex`
- `lib/cybernetic/workers/cleanup_worker.ex`
- `config/config.exs` (Oban config)

## Testing
- Mock Oban in tests (via testing mode)
- Perform worker jobs inline during tests
- Integration tests for job chaining
- Failure scenario tests

## Labels
phase:Now, status:To Do, priority:critical

---

## #78 — Production Deployment (Docker Compose)

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/78
- Opened: 2025-10-09 · Updated: 2025-10-09 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Create a production-ready Docker Compose deployment (proven by Foxel's simple setup). This is **critical** - without it, we can't ship. Focus on developer experience and operational simplicity.

## Why This Matters (Critical Gap)
- **No Deployment Story** - We have architecture but no way to run it
- **Proven Pattern** - Foxel shows Docker Compose works for production
- **Developer Experience** - Must be 3 commands to run entire stack
- **Blocks MVP** - Can't validate architecture without deployment

## The Goal: 3-Command Deployment

```bash
# 1. Setup data directories
mkdir -p data/{db,storage,logs}

# 2. Configure secrets
cp .env.example .env
# Edit .env with secret keys

# 3. Launch entire stack
docker compose up -d
```

## Complete Stack Architecture

```yaml
# compose.yaml
services:
  # Core Application
  app:
    build: .
    ports:
      - "4000:4000"
    depends_on:
      - db
      - rabbitmq
      - redis
    environment:
      DATABASE_URL: ${DATABASE_URL}
      AMQP_URL: ${AMQP_URL}
      SECRET_KEY_BASE: ${SECRET_KEY_BASE}
    volumes:
      - ./data/storage:/app/storage
      - ./data/logs:/app/logs
      
  # PostgreSQL (data + Oban jobs)
  db:
    image: pgvector/pgvector:pg17
    ports:
      - "5432:5432"
    environment:
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
      POSTGRES_DB: cybernetic_prod
    volumes:
      - ./data/db:/var/lib/postgresql/data
      
  # RabbitMQ (AMQP fabric)
  rabbitmq:
    image: rabbitmq:3-management-alpine
    ports:
      - "5672:5672"
      - "15672:15672"  # Management UI
    environment:
      RABBITMQ_DEFAULT_USER: ${RABBITMQ_USER}
      RABBITMQ_DEFAULT_PASS: ${RABBITMQ_PASS}
    volumes:
      - ./data/rabbitmq:/var/lib/rabbitmq
      
  # Redis (cache)
  redis:
    image: redis:7-alpine
    ports:
      - "6379:6379"
    volumes:
      - ./data/redis:/data
      
  # MinIO (S3-compatible storage for dev/testing)
  minio:
    image: minio/minio:latest
    command: server /data --console-address ":9001"
    ports:
      - "9000:9000"
      - "9001:9001"
    environment:
      MINIO_ROOT_USER: ${MINIO_ROOT_USER}
      MINIO_ROOT_PASSWORD: ${MINIO_ROOT_PASSWORD}
    volumes:
      - ./data/minio:/data
      
  # Nginx (reverse proxy)
  nginx:
    image: nginx:alpine
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./nginx.conf:/etc/nginx/nginx.conf:ro
      - ./data/letsencrypt:/etc/letsencrypt:ro
    depends_on:
      - app
```

## Environment Configuration

```bash
# .env.example
# Copy to .env and fill in secrets

# Application
SECRET_KEY_BASE=generate_with_mix_phx_gen_secret
PHX_HOST=localhost
PORT=4000

# Database
DATABASE_URL=ecto://postgres:secret@db/cybernetic_prod
POSTGRES_PASSWORD=generate_random_password

# RabbitMQ
AMQP_URL=amqp://user:pass@rabbitmq:5672
RABBITMQ_USER=cybernetic
RABBITMQ_PASS=generate_random_password

# Storage (MinIO for dev, S3 for prod)
STORAGE_BACKEND=s3
AWS_ACCESS_KEY_ID=${MINIO_ROOT_USER}
AWS_SECRET_ACCESS_KEY=${MINIO_ROOT_PASSWORD}
AWS_ENDPOINT=http://minio:9000
AWS_REGION=us-east-1
AWS_BUCKET=cybernetic-hot

# LLM Providers
OPENAI_API_KEY=your_key_here
ANTHROPIC_API_KEY=your_key_here

# Security
NONCE_SECRET=generate_random_secret
WASM_FUEL_LIMIT=10000000

# Observability
TELEMETRY_ENABLED=true
LOG_LEVEL=info
```

## Dockerfile (Multi-stage Build)

```dockerfile
# Build stage
FROM elixir:1.17.3-otp-26-alpine AS builder

WORKDIR /app

# Install build dependencies
RUN apk add --no-cache build-base git rust cargo

# Install Hex and Rebar
RUN mix local.hex --force && \
    mix local.rebar --force

# Copy dependency files
COPY mix.exs mix.lock ./
COPY config config

# Install dependencies
RUN mix deps.get --only prod
RUN mix deps.compile

# Copy source
COPY lib lib
COPY priv priv
COPY native native

# Compile Rust NIFs
RUN cd native/cybernetic_hnsw && cargo build --release

# Compile Elixir
ENV MIX_ENV=prod
RUN mix compile

# Build assets (if Phoenix)
COPY assets assets
RUN mix assets.deploy

# Create release
RUN mix release

# Runtime stage
FROM alpine:3.19

RUN apk add --no-cache \
    libstdc++ \
    openssl \
    ncurses-libs \
    libgcc

WORKDIR /app

# Copy release from builder
COPY --from=builder /app/_build/prod/rel/cybernetic ./

# Create non-root user
RUN addgroup -S cybernetic && \
    adduser -S cybernetic -G cybernetic && \
    chown -R cybernetic:cybernetic /app

USER cybernetic

# Expose Phoenix port
EXPOSE 4000

# Health check
HEALTHCHECK --interval=30s --timeout=3s --start-period=40s \
  CMD ["bin/cybernetic", "rpc", "1 + 1"]

# Run
CMD ["bin/cybernetic", "start"]
```

## Initialization Script

```bash
#\!/bin/bash
# setup.sh - First-time setup

set -e

echo "🚀 Cybernetic Setup"

# 1. Check Docker
if \! command -v docker &> /dev/null; then
    echo "❌ Docker not found. Install Docker first."
    exit 1
fi

# 2. Create directories
echo "📁 Creating data directories..."
mkdir -p data/{db,storage,logs,rabbitmq,redis,minio,letsencrypt}
chmod 755 data/*

# 3. Generate secrets
echo "🔐 Generating secrets..."
if [ \! -f .env ]; then
    cp .env.example .env
    
    # Generate SECRET_KEY_BASE
    SECRET_KEY_BASE=$(openssl rand -base64 64 | tr -d '\n')
    sed -i "s/SECRET_KEY_BASE=.*/SECRET_KEY_BASE=$SECRET_KEY_BASE/" .env
    
    # Generate passwords
    POSTGRES_PASSWORD=$(openssl rand -base64 32 | tr -d '\n')
    sed -i "s/POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=$POSTGRES_PASSWORD/" .env
    
    RABBITMQ_PASS=$(openssl rand -base64 32 | tr -d '\n')
    sed -i "s/RABBITMQ_PASS=.*/RABBITMQ_PASS=$RABBITMQ_PASS/" .env
    
    echo "✅ Generated .env file"
    echo "⚠️  Edit .env to add API keys before running\!"
else
    echo "✅ .env already exists"
fi

# 4. Pull images
echo "📥 Pulling Docker images..."
docker compose pull

# 5. Build app
echo "🔨 Building application..."
docker compose build

echo ""
echo "✅ Setup complete\!"
echo ""
echo "Next steps:"
echo "1. Edit .env and add your API keys"
echo "2. Run: docker compose up -d"
echo "3. Run migrations: docker compose exec app bin/cybernetic eval \"Cybernetic.Release.migrate\""
echo "4. Visit: http://localhost"
```

## Production Hardening

### 1. Secrets Management
- Use Docker secrets in production
- Never commit .env to git
- Rotate secrets regularly

### 2. SSL/TLS
```nginx
# nginx.conf with Let's Encrypt
server {
    listen 443 ssl http2;
    ssl_certificate /etc/letsencrypt/live/yourdomain/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/yourdomain/privkey.pem;
    
    location / {
        proxy_pass http://app:4000;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }
}
```

### 3. Resource Limits
```yaml
services:
  app:
    deploy:
      resources:
        limits:
          cpus: '2'
          memory: 4G
        reservations:
          cpus: '1'
          memory: 2G
```

### 4. Logging
```yaml
services:
  app:
    logging:
      driver: "json-file"
      options:
        max-size: "10m"
        max-file: "3"
```

### 5. Backups
```bash
# backup.sh
docker compose exec db pg_dump -U postgres cybernetic_prod > backup.sql
tar czf data-backup-$(date +%Y%m%d).tar.gz data/
```

## Health Checks & Monitoring

```yaml
services:
  app:
    healthcheck:
      test: ["CMD", "bin/cybernetic", "rpc", "1 + 1"]
      interval: 30s
      timeout: 3s
      retries: 3
      start_period: 40s
```

## Development vs Production

| Aspect | Development | Production |
|--------|-------------|------------|
| Storage | MinIO | AWS S3 |
| Database | PostgreSQL (local) | RDS/managed PostgreSQL |
| Secrets | .env file | Docker secrets / Vault |
| SSL | None | Let's Encrypt |
| Scaling | Single container | Docker Swarm / K8s |

## Operational Commands

```bash
# Start
docker compose up -d

# Stop
docker compose down

# View logs
docker compose logs -f app

# Run migrations
docker compose exec app bin/cybernetic eval "Cybernetic.Release.migrate"

# Connect to console
docker compose exec app bin/cybernetic remote

# Restart service
docker compose restart app

# Scale workers
docker compose up -d --scale app=3
```

## Benefits

1. **Simple** - 3 commands to full stack
2. **Proven** - Foxel validates pattern works
3. **Complete** - All services included
4. **Documented** - Clear setup instructions
5. **Production-Ready** - Hardening included

## Files to Create
- `compose.yaml`
- `Dockerfile`
- `.dockerignore`
- `nginx.conf`
- `.env.example`
- `setup.sh`
- `backup.sh`
- `docs/deployment.md`

## Testing
- Test on clean machine
- Verify all services start
- Check health endpoints
- Test migrations
- Validate backups/restores

## Labels
phase:Now, status:To Do, priority:critical

---

## #79 — PostgreSQL/Ecto Database Setup

- Link: https://github.com/jmanhype/cybernetic-amcp/issues/79
- Opened: 2025-10-09 · Updated: 2025-10-09 · Comments: 0
- Labels: enhancement, phase:Now, status:To Do

## Overview
Implement the PostgreSQL database layer with Ecto ORM - the **absolute foundation** that everything else depends on. Without this, we have no persistence for: blob registry, Oban jobs, semantic containers, capability manifests, or any stateful operations.

## Why This Is THE Most Critical Issue
- **Blocks Everything**: Storage (#76), Async Workers (#77), Containers (#69), HNSW (#41)
- **Zero Code Exists**: Not even in mix.exs
- **Can't Test**: No way to persist data
- **Can't Deploy**: Docker Compose needs a database
- **Currently Missing**: This wasn't even an issue until now\!

## Architecture Position

```
┌─────────────────────────────────────┐
│   PostgreSQL (Foundation Layer)    │
├─────────────────────────────────────┤
│ • Blob Registry (Storage)           │
│ • Oban Jobs (Workers)               │
│ • Semantic Containers (Content)     │
│ • Capability Manifests (Discovery)  │
│ • User/Auth (Security)              │
│ • Telemetry Logs (Observability)    │
└─────────────────────────────────────┘
```

## Database Schema Design

### 1. Blob Registry Table
Tracks where containers are stored across tiers.

```sql
CREATE TABLE blob_registry (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  container_id UUID NOT NULL UNIQUE,
  blob_id TEXT NOT NULL,
  tier TEXT NOT NULL CHECK (tier IN ('hot', 'warm', 'cold', 'ipfs', 'hb')),
  backend TEXT NOT NULL,
  url TEXT,
  size_bytes BIGINT NOT NULL,
  content_type TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_accessed_at TIMESTAMPTZ,
  access_count INTEGER DEFAULT 0,
  
  INDEX idx_tier (tier),
  INDEX idx_backend (backend),
  INDEX idx_last_accessed (last_accessed_at),
  INDEX idx_container_id (container_id)
);
```

### 2. Semantic Containers Table
Core container metadata and capabilities.

```sql
CREATE EXTENSION IF NOT EXISTS vector;  -- pgvector for embeddings

CREATE TABLE semantic_containers (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  content_cid TEXT NOT NULL UNIQUE,
  title TEXT,
  content_type TEXT,
  
  -- Embedding (pgvector)
  embedding vector(1536),  -- OpenAI text-embedding-3-small dimension
  embedding_model TEXT,
  
  -- Capabilities
  capabilities JSONB DEFAULT '[]'::jsonb,
  
  -- Policy
  policy JSONB NOT NULL DEFAULT '{"access": "private"}'::jsonb,
  
  -- Bucket settings
  bucket_settings JSONB DEFAULT '{}'::jsonb,
  
  -- Metadata
  metadata JSONB DEFAULT '{}'::jsonb,
  tags TEXT[] DEFAULT ARRAY[]::TEXT[],
  
  -- Status
  status TEXT DEFAULT 'pending' CHECK (status IN ('pending', 'processing', 'indexed', 'failed')),
  
  -- Timestamps
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  indexed_at TIMESTAMPTZ,
  
  INDEX idx_embedding (embedding) USING ivfflat (embedding vector_cosine_ops),
  INDEX idx_status (status),
  INDEX idx_tags (tags) USING GIN,
  INDEX idx_capabilities (capabilities) USING GIN,
  INDEX idx_created_at (created_at)
);
```

### 3. Capability Manifests Table
Service/tool capability definitions for discovery.

```sql
CREATE TABLE capability_manifests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  capability_id TEXT NOT NULL UNIQUE,
  version TEXT NOT NULL,
  
  -- Semantic representation
  embedding vector(1536),
  embedding_model TEXT,
  
  -- Capabilities list
  capabilities JSONB NOT NULL DEFAULT '[]'::jsonb,
  
  -- Constraints
  constraints JSONB DEFAULT '{}'::jsonb,  -- max_cost, latency_sla, etc.
  
  -- Security
  security JSONB DEFAULT '{}'::jsonb,
  
  -- Dependencies
  dependencies TEXT[] DEFAULT ARRAY[]::TEXT[],
  
  -- Health
  health_status TEXT DEFAULT 'unknown' CHECK (health_status IN ('healthy', 'degraded', 'down', 'unknown')),
  last_health_check TIMESTAMPTZ,
  
  -- Metadata
  metadata JSONB DEFAULT '{}'::jsonb,
  
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  
  INDEX idx_capability_embedding (embedding) USING ivfflat (embedding vector_cosine_ops),
  INDEX idx_health_status (health_status),
  INDEX idx_capabilities_gin (capabilities) USING GIN
);
```

### 4. Oban Jobs Tables
Automatically created by Oban, but we configure:

```sql
-- Created by Oban migration
-- oban_jobs table for job queue
-- oban_peers table for distributed coordination
```

### 5. Users & Auth Table
Basic user management and API keys.

```sql
CREATE TABLE users (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email TEXT NOT NULL UNIQUE,
  name TEXT,
  password_hash TEXT,
  
  -- API keys
  api_key TEXT UNIQUE,
  api_key_expires_at TIMESTAMPTZ,
  
  -- Roles (for RBAC)
  roles TEXT[] DEFAULT ARRAY['user']::TEXT[],
  
  -- Status
  status TEXT DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'deleted')),
  
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_login_at TIMESTAMPTZ,
  
  INDEX idx_email (email),
  INDEX idx_api_key (api_key),
  INDEX idx_status (status)
);
```

### 6. Telemetry Events Table (Optional)
Store important telemetry for CBCP analysis.

```sql
CREATE TABLE telemetry_events (
  id BIGSERIAL PRIMARY KEY,
  event_name TEXT NOT NULL,
  measurements JSONB NOT NULL,
  metadata JSONB DEFAULT '{}'::jsonb,
  timestamp TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  
  INDEX idx_event_name (event_name),
  INDEX idx_timestamp (timestamp)
);

-- Partition by month for performance
-- ALTER TABLE telemetry_events PARTITION BY RANGE (timestamp);
```

## Ecto Configuration

### mix.exs Dependencies
```elixir
defp deps do
  [
    # ... existing deps ...
    
    # Database
    {:ecto, "~> 3.12"},
    {:ecto_sql, "~> 3.12"},
    {:postgrex, "~> 0.19"},
    {:pgvector, "~> 0.2"},  # pgvector extension support
    
    # Async jobs
    {:oban, "~> 2.18"}
  ]
end
```

### Repo Definition
```elixir
# lib/cybernetic/repo.ex
defmodule Cybernetic.Repo do
  use Ecto.Repo,
    otp_app: :cybernetic,
    adapter: Ecto.Adapters.Postgres
    
  # Enable pgvector extension
  def init(_type, config) do
    {:ok, config}
  end
end
```

### Application Supervision
```elixir
# lib/cybernetic/application.ex
def start(_type, _args) do
  children = [
    # Database repo (FIRST\!)
    Cybernetic.Repo,
    
    # Oban (depends on Repo)
    {Oban, Application.fetch_env\!(:cybernetic, Oban)},
    
    # ... rest of supervision tree ...
  ]
  
  Supervisor.start_link(children, strategy: :one_for_one)
end
```

### Config Files
```elixir
# config/config.exs
config :cybernetic, Cybernetic.Repo,
  migration_timestamps: [type: :utc_datetime_usec],
  pool_size: 10

# config/dev.exs
config :cybernetic, Cybernetic.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "cybernetic_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

# config/test.exs
config :cybernetic, Cybernetic.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  database: "cybernetic_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: 10

# config/runtime.exs
config :cybernetic, Cybernetic.Repo,
  url: database_url,
  pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
  ssl: System.get_env("DATABASE_SSL") == "true"
```

## Schema Modules

### BlobRegistry Schema
```elixir
# lib/cybernetic/storage/blob_registry.ex
defmodule Cybernetic.Storage.BlobRegistry do
  use Ecto.Schema
  import Ecto.Changeset
  
  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  
  schema "blob_registry" do
    field :container_id, :binary_id
    field :blob_id, :string
    field :tier, :string
    field :backend, :string
    field :url, :string
    field :size_bytes, :integer
    field :content_type, :string
    field :last_accessed_at, :utc_datetime
    field :access_count, :integer, default: 0
    
    timestamps(type: :utc_datetime)
  end
  
  def changeset(registry, attrs) do
    registry
    |> cast(attrs, [:container_id, :blob_id, :tier, :backend, :url, :size_bytes, :content_type])
    |> validate_required([:container_id, :blob_id, :tier, :backend, :size_bytes])
    |> validate_inclusion(:tier, ["hot", "warm", "cold", "ipfs", "hb"])
    |> unique_constraint(:container_id)
  end
end
```

### SemanticContainer Schema
```elixir
# lib/cybernetic/containers/semantic_container.ex
defmodule Cybernetic.Containers.SemanticContainer do
  use Ecto.Schema
  import Ecto.Changeset
  
  @primary_key {:id, :binary_id, autogenerate: true}
  
  schema "semantic_containers" do
    field :content_cid, :string
    field :title, :string
    field :content_type, :string
    field :embedding, Pgvector.Ecto.Vector
    field :embedding_model, :string
    field :capabilities, {:array, :map}, default: []
    field :policy, :map, default: %{"access" => "private"}
    field :bucket_settings, :map, default: %{}
    field :metadata, :map, default: %{}
    field :tags, {:array, :string}, default: []
    field :status, :string, default: "pending"
    field :indexed_at, :utc_datetime
    
    timestamps(type: :utc_datetime)
  end
end
```

## Migrations Setup

```bash
# Create migration directory
mix ecto.gen.migration create_blob_registry
mix ecto.gen.migration create_semantic_containers
mix ecto.gen.migration create_capability_manifests
mix ecto.gen.migration create_users
mix ecto.gen.migration install_oban
mix ecto.gen.migration enable_pgvector
```

## pgvector Extension Setup

```elixir
# priv/repo/migrations/TIMESTAMP_enable_pgvector.exs
defmodule Cybernetic.Repo.Migrations.EnablePgvector do
  use Ecto.Migration
  
  def up do
    execute "CREATE EXTENSION IF NOT EXISTS vector"
  end
  
  def down do
    execute "DROP EXTENSION IF EXISTS vector"
  end
end
```

## Testing Setup

```elixir
# test/support/data_case.ex
defmodule Cybernetic.DataCase do
  use ExUnit.CaseTemplate
  
  using do
    quote do
      alias Cybernetic.Repo
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Cybernetic.DataCase
    end
  end
  
  setup tags do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner\!(Cybernetic.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    :ok
  end
end
```

## Integration Points

| Component | Uses Database For |
|-----------|------------------|
| **Storage (#76)** | Blob registry, tier tracking |
| **Async Workers (#77)** | Oban jobs table |
| **Containers (#69)** | semantic_containers table |
| **HNSW (#41)** | Vector embeddings (pgvector) |
| **CBCP (#71)** | Telemetry events, metrics |
| **Auth** | Users, API keys |
| **MCP Router (#66)** | Capability manifests |

## Development Workflow

```bash
# Setup database
mix ecto.create
mix ecto.migrate

# Reset database
mix ecto.reset

# Generate migration
mix ecto.gen.migration add_field_to_table

# Check migration status
mix ecto.migrations

# Rollback
mix ecto.rollback
```

## Benefits

1. **Unblocks Everything** - All other features can now persist data
2. **Production Ready** - PostgreSQL is battle-tested
3. **Vector Search** - pgvector enables semantic search natively
4. **Async Jobs** - Oban requires PostgreSQL
5. **Migrations** - Schema evolution is managed

## Implementation Order

1. [ ] Add Ecto/PostgreSQL dependencies to mix.exs
2. [ ] Create Repo module
3. [ ] Add Repo to supervision tree
4. [ ] Configure environments (dev/test/prod)
5. [ ] Enable pgvector extension migration
6. [ ] Create blob_registry migration + schema
7. [ ] Create semantic_containers migration + schema
8. [ ] Create capability_manifests migration + schema
9. [ ] Create users migration + schema
10. [ ] Add Oban migrations
11. [ ] Create DataCase for testing
12. [ ] Update Docker Compose with PostgreSQL service

## Files to Create
- `lib/cybernetic/repo.ex`
- `lib/cybernetic/storage/blob_registry.ex`
- `lib/cybernetic/containers/semantic_container.ex`
- `lib/cybernetic/capability/manifest.ex`
- `priv/repo/migrations/*`
- `test/support/data_case.ex`
- Update `mix.exs`, `config/*.exs`

## Testing Requirements
- Repo connection tests
- Migration rollback/forward tests
- Schema validation tests
- pgvector query tests
- Oban integration tests

## Labels
phase:Now, status:To Do, priority:critical, foundation

---
