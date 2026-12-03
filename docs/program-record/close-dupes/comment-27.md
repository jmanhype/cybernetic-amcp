## Nonce+Bloom Implementation Details from Roadmap

### Core Implementation (MVP)

This issue is a critical component of the **Envelope Hardening** initiative and needs the following implementation:

### Technical Specifications
- **Nonce Generation**: 
  - Cryptographically secure random nonces per message
  - Minimum 128-bit entropy
  - Include in all aMCP envelopes (#26)

- **Bloom Filter Configuration**:
  - False positive rate: 0.01% (configurable)
  - Auto-scaling based on message volume
  - Time-windowed filters (e.g., 15-minute windows)
  - Rotate filters to prevent unbounded growth

### Implementation Strategy
```elixir
defmodule Cybernetic.Security.ReplayProtection do
  @bloom_window_ms 15 * 60 * 1000  # 15 minutes
  @target_fp_rate 0.0001            # 0.01% false positive
  
  def check_and_record(nonce) do
    # 1. Check current and previous bloom window
    # 2. If not seen, add to current bloom
    # 3. Return :ok | {:error, :replay_detected}
  end
  
  def rotate_windows() do
    # Called periodically to rotate bloom filters
    # Maintains current + previous window for overlap
  end
end
```

### Application Points
- **All new AMQP topics** under `cap.*` namespace
- **MCP invocations** via Unified Router (#66)
- **Planner collaboration rooms** (#64)
- **S4 episode processing**

### Integration with Envelope
- Nonce field mandatory in aMCP Envelope v1 (#26)
- Validation occurs at edge before processing
- Telemetry events for replay attempts

### Performance Considerations
- Bloom filters in ETS for fast lookups
- Optional Redis backing for distributed deployments
- Benchmark target: <1ms overhead per check

### Observability
- Metrics for:
  - Replay attempts detected
  - Bloom filter saturation
  - Rotation frequency
  - False positive estimates

### Related Components
- Part of Security & Policy layer (Section G)
- Protects against replay attacks across all transports
- Essential for idempotent message processing