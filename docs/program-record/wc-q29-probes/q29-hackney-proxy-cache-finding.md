# Q-29 build finding: hackney caches the proxy env in its application env (2026-12-02)

**Symptom.** The new Gate 6 delay-stub tests (§11.2 slow success, §11.3 caller
patience) passed when `service_slow_provider_test.exs` ran alone, but failed
whenever `test/integration/s4_multi_provider_test.exs` shared the suite VM:
the Anthropic attempt hung the full breaker deadline (20 s) and recorded
`:attempt_timeout`; the stub never saw a connection (accept count 0). §11.4 /
§11.5 still "passed" because a hung attempt cut at the deadline satisfies
their assertions identically — only the success-path tests exposed it.

**Mechanism (read from the vendored deps, not inferred).**
`hackney:get_proxy_env/1` (deps/hackney/src/hackney.erl:811-828) reads the
OS proxy env **once** and caches the result in the hackney **application
env** (`application:set_env(hackney, http_proxy, ...)`; same for
`https_proxy`, and `get_no_proxy_env/0` caches the parsed `no_proxy` list).
Application env set this way **survives `Application.stop(:hackney)` +
restart** inside the same VM (verified: a restart probe did not clear it).

So in a shared suite VM, whichever module makes the first hackney request
pins the proxy for every later request:

- Q-29 file alone: the first request happens after the per-test OS-env
  scrub → hackney caches `false` → loopback goes direct → stub works.
- Combo / full suite: `s4_multi_provider` (no scrub) requests first with
  the egress-proxy env present → hackney caches the proxy URL → the later
  OS-env scrub is never re-read → loopback requests are sent to the egress
  proxy, which black-holes 127.0.0.1 targets until timeout. Raw
  `:gen_tcp.connect` to the stub still succeeds (verified in-run), and
  postgrex loopback is unaffected (not hackney).

Q-27's closed-port network tests never exposed this: a proxied request to
a closed loopback port errors too, so their assertions hold either way.

**Fix (test-side only, in the new file).** `scrub_proxy_env!/0` in
`test/cybernetic/vsm/system4/service_slow_provider_test.exs` now also
snapshots, deletes, and on exit restores the hackney app-env keys
`:http_proxy`, `:https_proxy`, `:no_proxy`, alongside the OS-env scrub.
No lib code, no Q-27 file, no assertion changed.

**Verification.** Combo that reproduced the failure (slow-provider +
s4_multi_provider, seed 713935): before fix 17 tests / 2 failures; after
fix 17 tests / 0 failures. Full targeted battery after fix: 41 tests,
0 failures.

**Watch-out for sibling builds (Q-09/Q-19/Q-25/Q-26/Q-28).** Any new test
that makes hackney requests to loopback (stubs, closed ports with
shape-sensitive assertions) in a shared suite VM needs the same app-env
clearing, or its results will depend on which module requested first.
