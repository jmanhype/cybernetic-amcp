## Enhanced Specifications from Roadmap

### Envelope Hardening Requirements (MVP)

The aMCP Envelope v1 needs the following security and reliability features:

### Core Components
- **Idempotent IDs**: Deterministic ID generation for at-least-once delivery guarantees
- **Signed Headers** (optional): Support for cryptographic signatures on envelope headers
- **Correlation IDs**: End-to-end tracing across planner, router, executor, and MCP calls

### Security Features (from Section G)
- **Nonce+Bloom Replay Defense**: 
  - Integrate with issue #27 for replay protection
  - Apply to all new topics
  - Maintain bloom filters for efficient duplicate detection
  
- **RBAC Metadata**: 
  - Preserve access policies from EMQX/Hermes/MAGG
  - Include authorization context in envelope
  - Support local re-check before cross-transport calls

### Envelope Structure
```elixir
%{
  id: "deterministic-uuid",          # Idempotent ID
  nonce: "random-nonce",             # Replay protection
  correlation_id: "trace-uuid",      # Distributed tracing
  timestamp: "iso8601",              # Message timestamp
  ttl: 30000,                        # Time-to-live in ms
  headers: %{
    signature: "optional-sig",       # Optional cryptographic signature
    rbac: %{...},                    # RBAC context
    constraints: %{...}              # Execution constraints
  },
  payload: %{...}                    # Actual message content
}
```

### Integration with Other Components
- Used by Unified MCP Router (#66) for cross-transport messaging
- Protects Planner & Collaboration (#64) AMQP topics
- Ensures idempotency in Execution Framework (#65)

### Related Work
- Builds on existing Nonce+Bloom implementation
- Extends current AMQP infrastructure
- Compatible with MQTT bridge (stretch goal)