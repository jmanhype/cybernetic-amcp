# REFUTATION BRIEF — Q-29 Design (breaker call-timeout mismatch), cybernetic-amcp

You are the adversarial reviewer in a weaponized-curiosity (WC) refutation pass.
Your mandate is to REFUTE the design document below, not to praise it. It was
written by a Claude-family agent; you are a different model family, seated
precisely so you do not share its blind spots. Assume the design is wrong until
the code excerpts prove it right.

The design concerns an Elixir/OTP system. The claims turn on OTP semantics
(GenServer.call timeouts, exit propagation, links, trap_exit), HTTPoison/hackney
timeout semantics, and arithmetic. The full design text and the relevant code
excerpts (verbatim from the repository at commit 2a5e070) follow.

## Your specific attack orders

1. **Re-derive the worst-case arithmetic independently.** The design claims one
   provider attempt can run ~194 s (3 attempts × (30 s timeout + 30 s
   recv_timeout) + ≤14 s backoff) and a receive-hang-only case of ~104 s,
   against a 5 s breaker-call cap — a ~21–39× mismatch. Check every term
   against the provider code excerpt: Does hackney's `timeout` and
   `recv_timeout` really stack additively per attempt? Which error paths
   actually retry, and which return immediately? Does the backoff sleep occur
   on every retry path or only some? Is the 429 Retry-After path inside or
   outside the claimed bound? Is 194 s an honest worst case, an overstatement,
   or an understatement?

2. **Attack the mechanical-fate account (design §3).** The design claims: the
   wrapped fun executes inside the breaker process; at 5 s the caller's
   GenServer.call raises a timeout exit inside the Service's handle_call, so
   the Service terminates; because the breakers were start_link'ed from the
   Service's init/1 and do not trap exits, all four breakers die with it; no
   result is ever recorded; the supervisor restart zeroes all breaker state.
   Attack every link in this chain. Does the orphaned attempt really die with
   its breaker? Is the state-loss claim complete and correct? Is the §3.1
   mailbox-stall / get_state-degradation claim real in this topology (the
   Service is a single GenServer — can it ever call get_state while an attempt
   is in flight? who else calls get_state?). Check the get_state call site in
   service.ex: it wraps the call in try/rescue — does rescue actually catch a
   GenServer.call timeout exit in Elixir, and if not, what does that do to the
   design's claim?

3. **Attack the recommendation: Option B over Option C (design §5–6).** Option B
   keeps synchronous execution inside the breaker process with a derived
   ~200 s budget passed explicitly. Option C decouples execution into a
   supervised task. The design picks B mainly because C "re-opens the Q-27
   seam" (the breaker's catch-:throw contract). Is that reasoning sound or is
   it sunk-cost conservatism? Does B actually fix the defect or merely move
   the kill line (consider: the Service's own 30 s public timeout, D3; what
   happens to a caller of analyze_episode/1 under B in the worst case)? Does B
   leave any process-kill path alive?

4. **Attack the decision list (design §7, D1–D5)** and the test plan (§8) and
   build bars (§9). Are the decisions the right questions? Is the 6 s delay-stub
   reproduction sound? What would the tests fail to prove?

5. **Hunt for what the design missed entirely** — any timeout, kill path, or
   interaction in the excerpts that the design does not mention.

## Output format (required)

- A verdict table: for EACH major claim of the design (number them C1, C2, …
  and quote/paraphrase each claim), one of **SURVIVES**, **WEAKENED**, or
  **REFUTED**, with a reason citing the code excerpt or the arithmetic.
  SURVIVES means you attacked it and it held. WEAKENED means the core holds
  but a term, mechanism, or scope is wrong or overstated. REFUTED means the
  claim is false as stated.
- A separate short section: "Arithmetic re-derivation" with your own numbers.
- A separate short section: "Option B vs Option C" with your verdict.
- A final section: "Gates for v2" — a numbered list of conditions a revised
  design (v2) must satisfy before a build is approved.
- Be specific and cite line numbers from the excerpts. Do not be polite. Do
  not pad. If a claim is right, say it survived and move on.

---

# THE DESIGN UNDER REVIEW (Q29-DESIGN.md, full text)

# Q-29 Design — Breaker call-timeout mismatch (slow-failure half of Q-27)

Census at main `2a5e070`. Queue item Q-29 (`amcp-q661`), found by the
Q-27 WC pass as finding M2 and executed there on the pristine tree.
ANALYSIS ONLY — this document changes no code. All file:line citations
verified against `2a5e070` via `git show`/`git grep` (the shared clone's
checkout sits on a side branch; nothing was switched).

## 0. The defect in one paragraph

`AdaptiveCircuitBreaker.call/3` defaults its `GenServer.call` timeout
to **5,000 ms** (`adaptive_circuit_breaker.ex:80-81`). Its only caller
in `lib/` — the S4 Service's provider-attempt loop — passes **no
explicit timeout** (`service.ex:319`), so every provider attempt is
capped at 5 s from the caller's side. The provider stack being wrapped
allows a single attempt to run for **~3 minutes** (§2). Any provider
that is slow rather than fast-failing therefore kills the caller at
5 s with a `{:timeout}` exit — inside the Service's own `handle_call`,
so the Service terminates — and because the breakers are `start_link`ed
from the Service's `init/1` (`service.ex:186-187`), the exit takes
**all four provider breakers down with it**, zeroing their accumulated
state. Q-27 fixed fast failures; this is the slow-failure half, and
the Q-27 test suite already knows it: the Service network-error test's
moduledoc states that an unscrubbed run "dies on the 5 s breaker call
timeout, which is Q-29's defect, not this one's."

## 1. Census — the timeout stack (four nested budgets, mutually incoherent)

| Layer | Value | Where |
|---|---|---|
| Breaker call (GenServer.call to the breaker) | **5,000 ms** (default, never overridden) | `adaptive_circuit_breaker.ex:80-81`; sole lib caller `service.ex:319` passes no timeout |
| Service public API call (`analyze_episode/1`, `route_episode/1`) | **30,000 ms** | `service.ex:13` (`@default_timeout`), used at :53 and :64 |
| One HTTPoison attempt | timeout 30,000 + recv_timeout 30,000 | `providers/anthropic.ex:363-364`; identical in `openai.ex:238-239`, `together.ex:246-247` |
| One provider's `analyze_episode` (with retries) | **up to ~194 s** (§2) | retry loop `anthropic.ex:376` (`make_request_with_retry(..., 3)`), same shape in openai/together |

Caller census re-verified at `2a5e070`: `git grep AdaptiveCircuitBreaker.call`
over `lib/` returns exactly one hit (`service.ex:319`). All other hits
are in `test/`. `Service.analyze_episode/1` itself has **zero callers
in `lib/`** (Q-27 caller census; unchanged) — the incoherence is
internal to the Service/breaker/provider stack, not imposed by an
outer caller with a budget of its own.

Two adjacent numbers that are NOT this defect: the breaker's own
`timeout_ms: 30_000` at `service.ex:185` is the Q-16 recovery-backoff
base, unrelated to the call timeout; `Ollama` uses 5 s/60 s HTTPoison
timeouts (`ollama.ex:104`, :242-243) but travels the same Service →
breaker path, so it inherits the same 5 s cap.

## 2. Census — the true worst-case attempt duration

Per provider (Anthropic/OpenAI/Together share the shape):

- `make_request_with_retry(..., 3)`: 3 attempts (retries_left 3→2→1,
  then the 0 clause returns `:max_retries_exceeded`).
- Per attempt worst case: connect/send `timeout` 30 s + `recv_timeout`
  30 s = **60 s** (a server that accepts, stalls, then dribbles).
  A pure receive-hang is 30 s per attempt.
- Retry sleeps between attempts: `exponential_backoff(4 - retries_left)`
  = 2 s, 4 s, 8 s (`anthropic.ex:441-447`, base 1 s capped 30 s) —
  ≤ 14 s total. The 429 path sleeps the server's `Retry-After`
  (default 1 s, **uncapped** if the server names a large value —
  noted as a risk in D5, not folded into the headline number).

**Worst case for one provider attempt: 3 × 60 s + 14 s ≈ 194 s
(~3.2 min); receive-hang-only case ≈ 104 s.** Against the 5 s breaker
call cap, the mismatch factor is **~21–39×**. The full chain is worse:
`attempt_providers` walks up to 4 providers (`service.ex` provider
rules, :16-22), so a chain of worst-case attempts is ~13 minutes —
while the Service's own public call already gives up at 30 s (§1).
Three of the four budgets cannot simultaneously be honoured; today
the smallest silently wins by killing processes.

## 3. Census — what mechanically happens at the 5 s timeout

1. The wrapped fun executes **inside the breaker process**
   (`handle_call({:call, fun})` → `execute_and_handle_result/2`,
   `adaptive_circuit_breaker.ex:270ff`). For the attempt's whole
   duration the breaker is blocked in that callback: its mailbox
   queues, and `get_state/1` calls (used by the Service's own
   provider-ordering at `service.ex:~296`) stall behind it — they
   carry GenServer.call's own 5 s default and are rescued by the
   Service into a fake `%{state: :closed, health_score: 1.0}`, so
   ordering silently degrades during any long attempt.
2. At 5 s the **caller's** `GenServer.call` raises
   `{:timeout, {GenServer, :call, _}}` in the caller. The caller is
   the Service, mid-`handle_call({:analyze, …})` → the Service
   terminates with that exit.
3. The breakers were `start_link`ed from the Service's `init/1`
   (`service.ex:186-187`) and do not trap exits → the Service's exit
   signal kills all four breakers, including the one mid-attempt.
   The attempt dies with its breaker; **no result is ever recorded**
   (success/failure accounting runs only on the reply path), and the
   late HTTPoison response, if any, lands in a dead process's mailbox.
4. The supervisor restarts the Service; `init/1` re-creates the
   breakers with zeroed failure counts, health 1.0, state `:closed`.
   Net effect of one slow provider: Service restart + total loss of
   breaker memory — the exact opposite of the breaker's purpose.
   (Absent the link, OTP semantics would let the breaker finish the
   attempt, record the result, and discard the reply to the dead
   caller. The link forecloses that; WC executed the linked outcome
   on the pristine tree for Q-27's M2.)

## 4. Boundary with Q-28 (stated, not scoped in)

The Router path (`router.ex`) does **not** use `Breaker.call` at all —
`git grep` finds no `AdaptiveCircuitBreaker` reference and no
`GenServer.call` in `router.ex`; it calls
`module.analyze_episode(episode, provider_opts)` directly
(`router.ex:184`) in its caller's process. Q-29's fix therefore does
nothing for the Router path, and the Router's own timeout exposure
(whatever its callers impose) belongs to Q-28's census, not this one.

## 5. Options

**Option A — Raise the timeouts in place.** Service passes an
explicit breaker-call timeout sized to one attempt (~200 s), and
`analyze_episode/1`'s own call timeout rises to a chain budget.
Files: `service.ex` only (~6 lines + a module attribute). Latency
posture: callers block for minutes on a bad chain; the breaker
process stays blocked for each whole attempt (mailbox stall, §3.1,
unchanged); the numbers are still three hand-synced constants that
can drift apart again.

**Option B — One budget, derived and passed explicitly (RECOMMENDED).**
A single named per-attempt budget in config
(e.g. `:cybernetic, System4.Service, attempt_timeout_ms`, default
derived in code from the provider constants: attempts × (timeout +
recv_timeout) + backoff ≈ 200 s), which the Service passes to
`Breaker.call/3` explicitly; the Service's public-call timeout
becomes a named chain budget (attempt budget × max chain length,
config-overridable) instead of the bare 30 s. `call/3`'s 5 s default
stays for API compatibility but gains a moduledoc warning that
wrapping long work requires an explicit timeout. Files:
`service.ex`, `adaptive_circuit_breaker.ex` (docs only), config in
`config/config.exs` (~25 lines total). Latency posture: same
blocking shape as A (callers wait minutes in the worst case — that
is what a synchronous analyze means), but the budgets are coherent,
named, and tunable in one place; breaker mailbox stall during an
attempt remains (accepted, stated — it is Option C's territory).

**Option C — Decouple execution from the breaker process.** The
breaker spawns the wrapped fun in a supervised task, replies to the
caller when the task completes, and records the result from the
task's outcome; the breaker's mailbox never blocks, `get_state`
stays live during attempts, and the caller's timeout becomes a pure
policy choice (a caller that times out no longer kills anything;
the task can be left to complete and record, or be killed on caller
death — a stated sub-choice). Files: `adaptive_circuit_breaker.ex`
(substantial rework of `execute_and_handle_result/2` + task
supervision), `service.ex` (timeout pass-through), new tests.
Price: the largest of the three, and it re-opens the Q-27 seam —
the task must capture raise/exit/throw and report them
shape-identically, or Q-27's contract regresses. Latency posture:
the only option where a slow provider costs nothing but its own
attempt.

**Option D — Align provider timeouts down to fit 5 s. REJECTED.**
Real LLM calls routinely exceed 5 s; this would make every real
provider call fail by construction.

## 6. Recommendation

**Option B.** The defect is budget incoherence, and B fixes exactly
that with one named, derived, config-visible budget and explicit
pass-through — small, testable, and it leaves Q-27's seam untouched.
Option C is the better architecture and is priced honestly above;
if Jay wants the breaker responsive during attempts (and the
orphaned-attempt question answered structurally rather than by
budget), C is the pick — but it should be chosen knowingly, as it
re-opens a seam that was expensive to close. A is B with the drift
risk left in.

## 7. Decisions for Jay

- **D1 — Fix shape:** Option B (recommended) vs Option C
  (decoupled execution) vs Option A (constants in place).
- **D2 — Attempt budget:** default ≈200 s derived from the provider
  constants (recommended) vs a flat configured value (simpler,
  drifts when provider constants change).
- **D3 — The Service's outer 30 s:** raise to a named chain budget
  in the same build (recommended — otherwise the defect survives
  one level up: the API caller exits at 30 s while the Service
  works on) vs leave and queue separately.
- **D4 — `call/3`'s 5 s default:** keep + document (recommended;
  the only lib caller will pass explicitly) vs change the default
  itself (breaks the API's least-surprise for any future caller in
  the other direction).
- **D5 — 429 `Retry-After`:** accept the uncapped server-named
  sleep as inside the attempt budget's risk (recommended for this
  build; the budget is a caller-side cap, the sleep is provider-side
  behaviour) vs cap it at the remaining budget (extra plumbing in
  three provider modules).

## 8. Test plan (deterministic, seconds not minutes)

The numbers scale through the seams that already exist: provider
`base_url` config (the Q-27 network-error test's route) plus, under
B, the attempt budget from config; under A/C, the passed timeout.

1. **Slow-provider stub:** a `:gen_tcp` listener in the test that
   accepts, sleeps a configured delay (single-digit seconds), then
   closes/responds — pointed at by one provider's `base_url`, proxy
   env scrubbed per the G2 condition the Q-27 test established.
2. **Reproduction-red on pristine `2a5e070`:** stub delay 6 s >
   5 s breaker cap → `analyze_episode/1` caller receives the
   `{:timeout}` exit, the Service is dead, the breakers are dead
   (assert all three, mirroring WC's M2 execution).
3. **Green under the fix:** same 6 s stub with an aligned budget
   (test-configured small: e.g. budget 10 s, or under C the default
   policy) → the call returns a value, every process lives, and the
   attempt's outcome is recorded on the breaker (failure_count or
   success_count moves — the §3.3 "never recorded" gap closed).
4. **Chain case:** first provider slow-fails, second answers fast →
   fallback still advances (Q-27 behaviour preserved under the new
   budget).
5. Suite accounting vs the current 23-name baseline; BOOT_OK soak.

## 9. Build bars (for the future build)

- Reproduction-red (§8.2) executed on pristine `2a5e070` before any
  lib change, under the G2 scrubbed-env condition.
- Both Q-27 acceptance tests pass unedited; Q-27 throw/exit/raise
  semantics byte-identical in behaviour (the resilience test files
  green without modification).
- The §8.3 recording assertion passes: a slow attempt's outcome is
  on the breaker's counters afterwards.
- No timeout anywhere in the changed path remains an unnamed
  literal (grep bar on the touched files).

## 10. Must-NOT list

- **No `:infinity` as a silent default** — an unbounded GenServer.call
  converts a slow provider into a permanently wedged caller and a
  permanently blocked breaker mailbox, with no signal anywhere; if
  any layer is ever set unbounded it must be a named, deliberate
  config choice, not a default.
- No change to Q-27's throw/exit/raise semantics or reply shapes.
- No Router-path changes (Q-28's territory, §4).
- No masked success: a chain that exhausts still returns
  `{:error, "No providers available"}`.
- No provider-timeout reductions to fit the breaker (Option D's
  rejected direction).

---

# CODE EXCERPTS (verbatim, commit 2a5e070)

## adaptive_circuit_breaker.ex — call/3 (lines 80-83 of the file)

```elixir
  def call(name, fun, timeout \\ 5000) when is_function(fun, 0) do
    GenServer.call(via_name(name), {:call, fun}, timeout)
  end

  def get_state(name) do
    GenServer.call(via_name(name), :get_state)
  end
```

Neither AdaptiveCircuitBreaker nor Service contains any `Process.flag(:trap_exit, …)`
call (grep-verified over both files).

## adaptive_circuit_breaker.ex — handle_call clauses (lines 120-170)

  """
  def reset(name) do
    GenServer.cast(via_name(name), :reset)
  end

  # GenServer callbacks

  def handle_call({:call, fun}, _from, state) do
    case state.state do
      :closed ->
        execute_and_handle_result(fun, state)

      :open ->
        if should_attempt_recovery?(state) do
          case state.transition_ref do
            nil ->
              # Atomically claim transition by setting UUID and transitioning
              transition_id = UUID.uuid4()
              new_state = %{state | transition_ref: transition_id}
              new_state = transition_to_half_open(new_state)

              # Execute function and handle result
              try do
                execute_and_handle_result(fun, new_state)
              rescue
                error ->
                  # Clear transition ref on error
                  cleared_state = %{new_state | transition_ref: nil}
                  {:reply, {:error, error}, cleared_state}
              end

            _existing_transition_id ->
              # Another request is already transitioning
              emit_circuit_breaker_telemetry(state, :rejected)
              {:reply, {:error, :circuit_breaker_open}, state}
          end
        else
          emit_circuit_breaker_telemetry(state, :rejected)
          {:reply, {:error, :circuit_breaker_open}, state}
        end

      :half_open ->
        # No need to check transition_ref in half_open
        execute_and_handle_result(fun, state)
    end
  end

  def handle_call(:get_state, _from, state) do
    stats = %{
      name: state.name,
      state: state.state,

## adaptive_circuit_breaker.ex — execute_and_handle_result/2 (from line ~285)

```elixir
  defp execute_and_handle_result(fun, state) do
    start_time = System.monotonic_time(:microsecond)

    try do
      result = fun.()
      duration = System.monotonic_time(:microsecond) - start_time
      new_state = handle_success(state)
      # ... half_open transition_ref clearing ...
      emit_circuit_breaker_telemetry(final_state, :success, %{duration_us: duration})
      {:reply, {:ok, result}, final_state}
    rescue
      error ->
        new_state = handle_failure(state, error)
        emit_circuit_breaker_telemetry(new_state, :failure, %{...})
        {:reply, {:error, error}, new_state}
    catch
      :exit, reason ->
        new_state = handle_failure(state, reason)
        {:reply, {:error, {:exit, reason}}, new_state}

      # Q-27: the wrapped fun may signal failure by throwing (the S4
      # Service throws the provider's `{:error, _}` return to route it
      # around the success wrapper). Before this clause existed, a
      # throw matched neither rescue nor catch :exit, escaped
      # handle_call, and OTP killed the breaker with
      # bad_return_value. A thrown `{:error, reason}` is the caller's
      # error signal: record the failure and reply it verbatim.
      :throw, {:error, reason} -> ... (records failure, replies {:error, reason})
    end
  end
```

## service.ex — public API + init + ordering + attempt loop

```elixir
  @default_timeout 30_000

  @provider_rules %{
    reasoning: [:anthropic, :openai],
    code_generation: [:anthropic, :openai, :together],
    general: [:anthropic, :openai, :together, :ollama],
    fast: [:anthropic, :openai, :together, :ollama],
    quality: [:anthropic, :openai]
  }

  def route_episode(episode_map) when is_map(episode_map) do
    GenServer.call(__MODULE__, {:route_episode, episode_map}, @default_timeout)
  catch
    :exit, {:noproc, _} -> {:error, :service_unavailable}
  end

  def analyze_episode(%Episode{} = episode, opts \\ []) do
    GenServer.call(__MODULE__, {:analyze, episode, opts}, @default_timeout)
  catch
    :exit, {:noproc, _} -> # (same honest-unavailable catch)
  end

  # init/1 calls init_circuit_breakers(providers):
  defp init_circuit_breakers(providers) do
    for {provider, _module} <- providers do
      circuit_breaker_name = :"s4_provider_#{provider}"

      {:ok, _pid} =
        AdaptiveCircuitBreaker.start_link(
          name: circuit_breaker_name,
          failure_threshold: 3,
          success_threshold: 2,
          timeout_ms: 30_000
        )
    end
    :ok
  end

  # provider ordering inside handle_call (do_analyze path), ~line 296:
  candidates
  |> Enum.sort_by(fn p ->
    circuit_breaker_name = :"s4_provider_#{p}"

    breaker_state =
      try do
        AdaptiveCircuitBreaker.get_state(circuit_breaker_name)
      rescue
        _ -> %{state: :closed, health_score: 1.0}
      end

    case breaker_state.state do
      :closed -> {0, 1.0 - breaker_state.health_score}
      :half_open -> {1, 1.0 - breaker_state.health_score}
      :open -> {2, 1.0 - breaker_state.health_score}
    end
  end)

  # the attempt loop, line ~319:
  defp attempt_providers(episode, [provider | rest], budget, state) do
    module = Map.get(state.providers, provider)
    circuit_breaker_name = :"s4_provider_#{provider}"

    case AdaptiveCircuitBreaker.call(circuit_breaker_name, fn ->
           Memory.store(episode.id, :system, "Routing to #{provider}", %{provider: provider})

           case module.analyze_episode(episode, budget: budget) do
             {:ok, result} -> Map.put(result, :provider, provider)
             error -> throw(error)
           end
         end) do
      {:ok, result} -> {:ok, result}
      {:error, :circuit_breaker_open} -> attempt_providers(episode, rest, budget, state)
      {:error, reason} -> attempt_providers(episode, rest, budget, state)
    end
  end
```

## providers/anthropic.ex — request + retry stack (lines ~353-450)

```elixir
  defp make_anthropic_request(payload) do
    options = [timeout: 30_000, recv_timeout: 30_000]

    with {:ok, json} <- Jason.encode(payload),
         {:ok, response} <- make_request_with_retry(url, json, headers, options, 3) do
      {:ok, response}
    end
  end

  defp make_request_with_retry(url, json, headers, options, retries_left) when retries_left > 0 do
    case HTTPoison.post(url, json, headers, options) do
      {:ok, %{status_code: 200, body: body}} -> # decode, return
      {:ok, %{status_code: 429} = response} ->
        :timer.sleep(get_retry_delay(response))
        make_request_with_retry(url, json, headers, options, retries_left - 1)

      {:ok, %{status_code: status}} when status >= 500 ->
        :timer.sleep(exponential_backoff(4 - retries_left))
        make_request_with_retry(url, json, headers, options, retries_left - 1)

      {:ok, %{status_code: status, body: body}} ->
        {:error, {:http_error, status, parse_error_body(body)}}

      {:error, %HTTPoison.Error{reason: :timeout}} ->
        make_request_with_retry(url, json, headers, options, retries_left - 1)

      {:error, %HTTPoison.Error{reason: reason}} ->
        {:error, {:network_error, reason}}
    end
  end

  defp make_request_with_retry(_url, _json, _headers, _options, 0), do: {:error, :max_retries_exceeded}

  defp get_retry_delay(response) do
    # "retry-after" header: seconds * 1000; default 1000 when absent/unparseable.
    # No upper cap on the server-named value.
  end

  defp exponential_backoff(attempt) do
    base_delay = 1000
    max_delay = 30_000
    delay = base_delay * :math.pow(2, attempt)
    min(delay, max_delay) |> round()
  end
```

OpenAI and Together providers share this shape (same 30_000/30_000 options,
same retry structure). Ollama uses timeout 5_000 / recv_timeout 60_000 but
travels the same Service → breaker path.
