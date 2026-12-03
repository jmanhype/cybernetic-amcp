# Slate Line 9 — Design: Telegram Webhook Secret Constant-Time Compare (Q-39 / `amcp-6be0`)

**Status:** DESIGN (read-only census). No code changed. All claims verified via `git show` / `git grep` at main `65b5c2d` from `~/workspace/amcp-merge` (checkout never switched).
**Source:** `CLOSING-SLATE.md` line 9, ruled QUEUE by Jay 2026-12-02 ("as recommended"); closing audit charge **C24**, open since the closing audit, never previously queued.
**Size:** tiny — one private function, one small helper, one new test file.

---

## 1. Census at `65b5c2d`

**The defect.** `verify_webhook_secret/1` (private) in `lib/cybernetic/edge/gateway/controllers/telegram_controller.ex:61-72`:

```elixir
defp verify_webhook_secret(conn) do
  env = Application.get_env(:cybernetic, :environment, :prod)
  expected_secret = get_webhook_secret()

  cond do
    env in [:dev, :test] and (is_nil(expected_secret) or expected_secret == <placeholder literal>) ->
      :ok

    is_binary(expected_secret) and expected_secret != "" ->
      case Plug.Conn.get_req_header(conn, "x-telegram-bot-api-secret-token") do
        [^expected_secret] -> :ok          # ← plain pattern match: byte-wise, early-exit
        _ -> {:error, :invalid_secret}
      end

    true ->
      {:error, :invalid_secret}
  end
end
```

The `[^expected_secret]` pin match is an ordinary binary equality: it returns on the first differing byte, so response timing leaks how much of a guessed prefix is correct. This is the only authentication on the route.

**Caller and route.** Sole caller is `webhook/2` (same file, line 40), first step of its `with` chain, ahead of update parsing and rate limiting. Route: `POST /telegram/webhook` (`lib/cybernetic/edge/gateway/router.ex:57-59`), in a scope with **no auth pipeline** (router comment: "no auth required") — the secret check is the entire gate on a live webhook path.

**Where the expected secret comes from** (source named; no value reproduced anywhere in this doc):

- `verify_webhook_secret/1` calls the controller's private `get_webhook_secret/0` (lines 324-327), which delegates to `Cybernetic.Config.telegram_webhook_secret/0` (`lib/cybernetic/config.ex:199-205`).
- That reads config key `[:cybernetic, :telegram, :webhook_secret]`, resolving a `{:system, env_var}` tuple via `System.get_env/1`.
- `config/runtime.exs:224` sets it as `{:system, "TELEGRAM_WEBHOOK_SECRET"}` — i.e. the expected secret is the `TELEGRAM_WEBHOOK_SECRET` environment variable at runtime. Nothing hard-coded on the live path.

**Behaviour today (the contract the fix must preserve exactly):**

| Case | Result |
|---|---|
| env `:dev`/`:test` and secret unset or equal to the placeholder literal | `:ok` (bypass) |
| Secret configured (non-empty binary), header present exactly once and equal | `:ok` |
| Secret configured, header missing, duplicated, or not equal | `{:error, :invalid_secret}` |
| `:prod` (default env) with no secret configured | `{:error, :invalid_secret}` (fail-closed) |

**Failure response today:** `webhook/2` maps `{:error, :invalid_secret}` to HTTP **401** with JSON body `%{error: "invalid_secret"}` and a `Logger.warning("Invalid Telegram webhook secret")`. Unchanged by this item.

**Existing constant-time idiom in the codebase.** `git grep` at `65b5c2d` for `secure_compare` / `hash_equals` / `Plug.Crypto` across `*.ex`/`*.exs` returns exactly one hit:

- `lib/cybernetic/security/crypto.ex:34` — `Cybernetic.Security.Crypto.verify_signature/3` ends with `:crypto.hash_equals(expected, signature)`, comparing two fixed-size SHA-256 HMAC digests.

There is **no** `Plug.Crypto.secure_compare` usage anywhere in the tree. The house idiom is therefore `:crypto.hash_equals/2`, used digest-vs-digest.

## 2. Fix options

Both candidate primitives are constant-time **only for equal-length inputs**; on a length mismatch each returns `false` without a full comparison, so raw use leaks the secret's *length* through timing (not its content). The options differ in how they handle that nuance:

1. **`Plug.Crypto.secure_compare/2` inline in the controller.** One-line change, no helper. But: not the existing idiom (zero uses in tree), and used on the raw strings it carries the length-leak nuance in full.
2. **`:crypto.hash_equals/2` inline on the raw strings.** Matches the one existing call site's primitive, but that call site compares *fixed-size digests*; on variable-length raw secrets it has the same length nuance as option 1.
3. **Hash-then-compare via the existing module (RECOMMENDED).** Add `secure_compare/2` to `Cybernetic.Security.Crypto` that SHA-256-hashes both binaries and compares the digests with `:crypto.hash_equals/2`. Both inputs to the primitive are then always exactly 32 bytes: the comparison is constant-time with no length term at all, and the shape is identical to `verify_signature/3`'s digest-vs-digest use in the same module. Cost over option 2: one 6-line helper.

**Recommendation: option 3.** It follows the codebase's only established idiom, eliminates the length leak rather than inheriting it, and puts a reusable primitive where the next secret comparison will look for it.

**Shape of the change** (controller, verification branch only):

```elixir
is_binary(expected_secret) and expected_secret != "" ->
  case Plug.Conn.get_req_header(conn, "x-telegram-bot-api-secret-token") do
    [presented] -> if Cybernetic.Security.Crypto.secure_compare(presented, expected_secret), do: :ok, else: {:error, :invalid_secret}
    _ -> {:error, :invalid_secret}
  end
```

Exactly-one-header semantics are preserved: missing or duplicated headers still fail closed, as today.

## 3. Decisions

- **D1 — Primitive.** Adopt option 3 (hash-then-`:crypto.hash_equals/2`, helper in `Cybernetic.Security.Crypto`). Alternatives: option 1 or 2 inline. *Design recommendation: option 3.*
- **D2 — Dev/test bypass is out of scope.** The `env in [:dev, :test]` + nil/placeholder-secret bypass (census table, row 1) is pre-existing behaviour, not part of charge C24. This build does not touch it; if it is ever to change, it is a separate item. *Recommendation: leave as-is.*
- **D3 — No behaviour change beyond timing.** Status codes, response body, log line, fail-closed default in `:prod`, and the exactly-one-header rule all stay byte-identical. No config change, no secret rotation, no route change.

## 4. Build bars

1. **Targeted tests — new file** `test/cybernetic/edge/gateway/telegram_controller_test.exs` (no TelegramController test exists today; model the harness on `events_controller_test.exs`). Tests configure a known test-only secret via the `:cybernetic, :telegram` app config and restore it after; with a non-placeholder secret set, the verification branch applies even under the `:test` environment. Required cases:
   - correct secret header → request passes verification (200 path);
   - wrong secret header → **401** `%{error: "invalid_secret"}`;
   - missing header → **401**;
   - duplicated header → **401** (pins the exactly-one-header rule).
   Timing-shape tests are **not** required: the bar is functional equivalence plus use of the constant-time primitive.
2. **Full-suite accounting** against `failures-baseline-23.txt` (23 names): no new failures, and no baseline name added or removed — this path carries no baseline names.
3. **BOOT_OK** on the merged tree, per program standard.
4. **Scope guard:** diff touches only `telegram_controller.ex` (verification branch), `lib/cybernetic/security/crypto.ex` (the helper), and the new test file. Anything more is scope creep and stops the build.
