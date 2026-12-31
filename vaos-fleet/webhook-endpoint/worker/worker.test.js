// Tests for the Cloudflare Workers port of the VAOS Fleet doorbell.
//
// These mirror the Go suite (../internal/webhook/handler_test.go and
// store_test.go) case for case, plus the port-only surfaces (KV
// store/sink/stop, the authenticated pull endpoint, the stop-mirror
// write path, first-boot fail-closed). Run: node --test
//
// Obviously fake secrets only. No network: the Worker's fetch is
// called in-process against a fake KV.

import { test } from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";

import {
  createApp,
  createHandler,
  KvDedupeStore,
  KvSink,
  KvStopChecker,
  DISPOSITION,
  REASON,
} from "./worker.js";

// ------------------------------------------------------------------
// Fake KV (string values, lexicographic list) with failure injection
// ------------------------------------------------------------------

class FakeKV {
  constructor() {
    this.map = new Map();
    this.failGet = null; // optional fn(key) -> bool
    this.failPut = null; // optional fn(key) -> bool
    this.failDelete = null; // optional fn(key) -> bool
    this.pageCap = null; // optional: cap list page size (KV caps at 1000)
  }
  async get(key) {
    if (this.failGet && this.failGet(key)) throw new Error("kv get boom");
    return this.map.has(key) ? this.map.get(key) : null;
  }
  async put(key, value) {
    if (this.failPut && this.failPut(key)) throw new Error("kv put boom");
    this.map.set(key, value);
  }
  async delete(key) {
    if (this.failDelete && this.failDelete(key)) throw new Error("kv delete boom");
    this.map.delete(key);
  }
  // Real KV list semantics: at most `limit` keys per call (and
  // never more than the namespace cap), a cursor for the next
  // page, list_complete false until the last page.
  async list({ prefix = "", limit = 1000, cursor } = {}) {
    const cap = this.pageCap ? Math.min(limit, this.pageCap) : limit;
    const all = [...this.map.keys()].filter((k) => k.startsWith(prefix)).sort();
    const start = cursor ? all.findIndex((k) => k > cursor) : 0;
    const from = start === -1 ? all.length : start;
    const page = all.slice(from, from + cap);
    const complete = from + page.length >= all.length;
    return {
      keys: page.map((name) => ({ name })),
      list_complete: complete,
      cursor: complete ? "" : page[page.length - 1],
    };
  }
  handoffs() {
    return [...this.map.entries()]
      .filter(([k]) => k.startsWith("handoff:"))
      .sort(([a], [b]) => (a < b ? -1 : 1))
      .map(([, v]) => JSON.parse(v));
  }
}

// ------------------------------------------------------------------
// Fixtures (mirroring handler_test.go)
// ------------------------------------------------------------------

const TEST_SECRET = "fake-test-secret-not-a-real-credential";
const TEST_PULL_TOKEN = "fake-pull-token-not-a-real-credential";
const TEST_NOW = new Date("2026-12-09T21:30:00Z");
const TEST_UPDATED = "2026-12-09T21:29:00Z";

function fixture(event, action) {
  const m = {
    action,
    repository: { id: 42, full_name: "owner-login/repo-a" },
    installation: {
      id: 7,
      account: { login: "owner-login", type: "User" },
    },
    sender: { login: "owner-login", type: "User" },
  };
  const object = {
    number: 12,
    title: "t",
    body: "b",
    updated_at: TEST_UPDATED,
  };
  if (event === "pull_request") m.pull_request = object;
  else m.issue = object;
  return m;
}

function sign(bodyText) {
  return (
    "sha256=" +
    createHmac("sha256", TEST_SECRET).update(bodyText).digest("hex")
  );
}

function setup({ stop } = {}) {
  const kv = new FakeKV();
  const audit = [];
  const store = new KvDedupeStore(kv);
  const sink = new KvSink(kv);
  const stopChecker =
    stop !== undefined
      ? stop
      : {
          stopped: async () => false,
        };
  const handler = createHandler({
    secret: TEST_SECRET,
    owner: "owner-login",
    repos: ["owner-login/repo-a"],
    store,
    sink,
    stop: stopChecker,
    audit: (line) => audit.push(line),
    now: () => TEST_NOW,
  });
  return { kv, audit, handler, store, sink };
}

function setupApp() {
  const kv = new FakeKV();
  const audit = [];
  const env = {
    DOORBELL_KV: kv,
    VAOS_GITHUB_WEBHOOK_SECRET: TEST_SECRET,
    VAOS_FLEET_OWNER: "jmanhype",
    VAOS_FLEET_REPOS: "jmanhype/recastroom-studio",
    VAOS_PULL_TOKEN: TEST_PULL_TOKEN,
  };
  const app = createApp(env, { audit: (l) => audit.push(l), now: () => TEST_NOW });
  return { kv, audit, app, env };
}

async function send(handler, event, delivery, bodyText, signature) {
  const headers = {
    "X-GitHub-Event": event,
    "X-GitHub-Delivery": delivery,
  };
  if (signature !== "") headers["X-Hub-Signature-256"] = signature;
  const req = new Request("https://doorbell.example/webhook", {
    method: "POST",
    headers,
    body: bodyText,
  });
  return handler.webhook(req);
}

async function sendFixture(handler, event, delivery, m) {
  const bodyText = JSON.stringify(m);
  return send(handler, event, delivery, bodyText, sign(bodyText));
}

function lastHandoff(kv) {
  const hs = kv.handoffs();
  assert.ok(hs.length > 0, "no handoff recorded");
  return hs[hs.length - 1];
}

function wantFiltered(kv, disposition, reason) {
  const got = lastHandoff(kv);
  assert.equal(got.candidacy, false, "filtered trigger became candidacy");
  assert.equal(got.fleet_assessment_required, false);
  assert.equal(got.github_event, undefined, "filtered record carried a payload");
  assert.equal(got.endpoint_disposition, disposition);
  assert.equal(got.filter_reason, reason);
}

// ------------------------------------------------------------------
// Ported Go handler cases
// ------------------------------------------------------------------

test("valid issue is an observe candidate with fleet identity", async () => {
  const { kv, audit, handler } = setup();
  const res = await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  assert.equal(res.status, 200);
  const got = lastHandoff(kv);
  const wantID = "fleet:v1:owner-login/repo-a:issues:12:" + TEST_UPDATED;
  assert.equal(got.trigger_id, wantID);
  assert.equal(got.item_id, "issue-12");
  assert.equal(got.version, TEST_UPDATED);
  assert.equal(got.candidacy, true);
  assert.equal(got.fleet_assessment_required, true);
  assert.equal(got.endpoint_disposition, null);
  assert.equal(got.accept_mode, "observe");
  assert.equal(got.effective_mode, "observe");
  assert.equal(got.transport, "github_app_webhook");
  assert.equal(got.installation.id, 7);
  assert.equal(got.installation.account, "owner-login");
  assert.equal(got.repository_id, 42);
  assert.ok(got.github_event, "candidate must carry the payload");
  assert.ok(audit.join("\n").includes(wantID), "audit line missing");
  assert.ok(!audit.join("\n").includes(TEST_SECRET), "secret leaked into audit");
});

test("valid pull_request review_requested is a candidate", async () => {
  const { kv, handler } = setup();
  const res = await sendFixture(handler, "pull_request", "d-1", fixture("pull_request", "review_requested"));
  assert.equal(res.status, 200);
  const got = lastHandoff(kv);
  assert.equal(got.trigger_id, "fleet:v1:owner-login/repo-a:pull_request:12:" + TEST_UPDATED);
  assert.equal(got.item_id, "pr-12");
  assert.equal(got.candidacy, true);
});

test("routed actions", async () => {
  for (const [event, action] of [
    ["issues", "edited"],
    ["issues", "reopened"],
    ["pull_request", "opened"],
    ["pull_request", "edited"],
    ["pull_request", "reopened"],
  ]) {
    const { kv, handler } = setup();
    const res = await sendFixture(handler, event, "d-1", fixture(event, action));
    assert.equal(res.status, 200, `${event}/${action}`);
    assert.equal(lastHandoff(kv).candidacy, true, `${event}/${action} not a candidate`);
  }
});

test("bad and missing signature", async () => {
  const { kv, handler } = setup();
  const bodyText = JSON.stringify(fixture("issues", "opened"));
  let res = await send(handler, "issues", "d-1", bodyText, "sha256=" + "0".repeat(64));
  assert.equal(res.status, 401);
  res = await send(handler, "issues", "d-2", bodyText, "");
  assert.equal(res.status, 401);
  res = await send(handler, "issues", "d-3", bodyText + " ", sign(bodyText));
  assert.equal(res.status, 401);
  assert.equal(kv.handoffs().length, 0, "unsigned delivery reached the sink");
});

test("replay same delivery and duplicate trigger", async () => {
  const { kv, handler } = setup();
  await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  wantFiltered(kv, DISPOSITION.duplicate, REASON.replayDelivery);
  await sendFixture(handler, "issues", "d-2", fixture("issues", "opened"));
  wantFiltered(kv, DISPOSITION.duplicate, REASON.triggerRecorded);
  const candidates = kv.handoffs().filter((h) => h.candidacy).length;
  assert.equal(candidates, 1);
});

test("new version is a new candidate", async () => {
  const { kv, handler } = setup();
  await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  const m = fixture("issues", "edited");
  m.issue.updated_at = "2026-12-09T21:29:30Z";
  await sendFixture(handler, "issues", "d-2", m);
  assert.equal(lastHandoff(kv).candidacy, true);
});

test("sender lock", async () => {
  const cases = [
    ["non-owner", { login: "someone-else", type: "User" }, REASON.senderNotOwner],
    ["bot", { login: "dependabot[bot]", type: "Bot" }, REASON.botSender],
    ["app bot", { login: "some-app[bot]", type: "User" }, REASON.botSender],
    ["self", { login: "github-actions[bot]", type: "Bot" }, REASON.selfOriginated],
    ["senderless", null, REASON.senderless],
  ];
  for (const [name, sender, reason] of cases) {
    const { kv, handler } = setup();
    const m = fixture("issues", "opened");
    if (sender === null) delete m.sender;
    else m.sender = sender;
    const res = await sendFixture(handler, "issues", "d-1", m);
    assert.equal(res.status, 200, `${name}: filtered decision should be 200`);
    wantFiltered(kv, DISPOSITION.ignoredFiltered, reason);
  }
});

test("unsupported event and action", async () => {
  const { kv, handler } = setup();
  await sendFixture(handler, "push", "d-1", fixture("issues", "opened"));
  wantFiltered(kv, DISPOSITION.ignoredFiltered, REASON.outOfScopeEvent);
  await sendFixture(handler, "issues", "d-2", fixture("issues", "closed"));
  wantFiltered(kv, DISPOSITION.ignoredFiltered, REASON.outOfScopeAction);
  await sendFixture(handler, "issues", "d-3", fixture("issues", "review_requested"));
  wantFiltered(kv, DISPOSITION.ignoredFiltered, REASON.outOfScopeAction);
});

test("malformed JSON and malformed event", async () => {
  const { kv, handler } = setup();
  const bad = "{not json";
  let res = await send(handler, "issues", "d-1", bad, sign(bad));
  assert.equal(res.status, 400);
  const m = fixture("issues", "opened");
  delete m.issue.updated_at;
  res = await sendFixture(handler, "issues", "d-2", m);
  assert.equal(res.status, 400, "missing updated_at must be refused, not synthesised");
  assert.equal(kv.handoffs().length, 0, "malformed delivery reached the sink");
});

test("stale timestamp window", async () => {
  const { kv, handler } = setup();
  const m = fixture("issues", "opened");
  m.issue.updated_at = "2026-12-09T20:00:00Z"; // 90m old, window 15m
  await sendFixture(handler, "issues", "d-1", m);
  wantFiltered(kv, DISPOSITION.ignoredFiltered, REASON.staleTimestamp);
});

test("global stop and unknown stop fail closed", async () => {
  const stopped = setup({ stop: { stopped: async () => true } });
  await sendFixture(stopped.handler, "issues", "d-1", fixture("issues", "opened"));
  wantFiltered(stopped.kv, DISPOSITION.ignoredFiltered, REASON.globalStop);

  const unknown = setup({
    stop: {
      stopped: async () => {
        throw new Error("boom");
      },
    },
  });
  const res = await sendFixture(unknown.handler, "issues", "d-1", fixture("issues", "opened"));
  assert.equal(res.status, 503, "unknown stop state must fail closed with 503");
  assert.equal(unknown.kv.handoffs().length, 0, "unknown stop state produced a handoff");
});

test("repo not in fleet", async () => {
  const { kv, handler } = setup();
  const m = fixture("issues", "opened");
  m.repository.full_name = "owner-login/other";
  await sendFixture(handler, "issues", "d-1", m);
  wantFiltered(kv, DISPOSITION.ignoredFiltered, REASON.repoNotInFleet);
});

test("sink failure is unavailable and retryable", async () => {
  const { kv, handler } = setup();
  kv.failPut = (key) => key.startsWith("handoff:");
  let res = await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  assert.equal(res.status, 503);
  kv.failPut = null; // GitHub retry of the same delivery must succeed
  res = await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  assert.equal(res.status, 200);
  assert.equal(lastHandoff(kv).candidacy, true, "retry after unavailable was consumed by dedupe");
});

test("dedupe record failure after sink is unavailable", async () => {
  const { kv, handler } = setup();
  kv.failPut = (key) => key.startsWith("dedupe:");
  const res = await sendFixture(handler, "issues", "d-1", fixture("issues", "opened"));
  assert.equal(res.status, 503);
  const body = await res.json();
  assert.equal(body.filter_reason, REASON.dedupeUnavailable);
});

test("ping and health", async () => {
  const { kv, handler } = setup();
  const body = '{"zen":"x","hook_id":1}';
  const res = await send(handler, "ping", "d-1", body, sign(body));
  assert.equal(res.status, 200);
  assert.equal(kv.handoffs().length, 0);
  const health = handler.health();
  assert.equal(health.status, 200);
  const text = await health.text();
  assert.ok(text.includes('"observe"'), "health must report observe");
});

test("config fails closed", async () => {
  const kv = new FakeKV();
  const baseCfg = {
    secret: TEST_SECRET,
    owner: "o",
    repos: ["o/r"],
    store: new KvDedupeStore(kv),
    sink: new KvSink(kv),
    stop: new KvStopChecker(kv),
  };
  assert.throws(() => createHandler({ ...baseCfg, secret: "" }), /secret is required/);
  assert.throws(() => createHandler({ ...baseCfg, owner: "" }), /owner login is required/);
  assert.throws(() => createHandler({ ...baseCfg, repos: [] }), /allowlist is required/);
  // App level: a misconfigured Worker refuses every request (the Go
  // binary refuses to start; the Worker has no boot).
  const app = createApp({ DOORBELL_KV: kv }, { now: () => TEST_NOW });
  const res = await app.fetch(
    new Request("https://doorbell.example/healthz", { method: "GET" }),
  );
  assert.equal(res.status, 503);
});

// ------------------------------------------------------------------
// KV store / sink / stop analogues of the Go store tests
// ------------------------------------------------------------------

test("KV dedupe store records and reports seen", async () => {
  const kv = new FakeKV();
  const store = new KvDedupeStore(kv);
  const trig = "fleet:v1:o/r:issues:1:2026-12-09T21:29:00Z";
  await store.record("d-1", trig, "2026-12-09T21:30:00Z");
  assert.equal(await store.seenDelivery("d-1"), true);
  assert.equal(await store.seenTrigger(trig), true);
  assert.equal(await store.seenDelivery("d-2"), false);
});

test("KV stop mirror: absent and malformed fail closed", async () => {
  const kv = new FakeKV();
  const stop = new KvStopChecker(kv);
  await assert.rejects(() => stop.stopped(), /unset/);
  await kv.put("stop:mirror", "{}");
  await assert.rejects(() => stop.stopped(), /malformed/);
  await kv.put("stop:mirror", '{"stopped":true,"reason":"owner stop"}');
  assert.equal(await stop.stopped(), true);
  await kv.put("stop:mirror", '{"stopped":false}');
  assert.equal(await stop.stopped(), false);
});

// ------------------------------------------------------------------
// Port-only surface: pull + stop write + first-boot behaviour
// ------------------------------------------------------------------

test("first boot: webhook fails closed until the stop mirror is pushed", async () => {
  const { kv, app } = setupApp();
  const m = fixture("issues", "opened");
  m.repository.full_name = "jmanhype/recastroom-studio";
  m.sender = { login: "jmanhype", type: "User" };
  m.installation.account = { login: "jmanhype", type: "User" };
  const bodyText = JSON.stringify(m);
  const req = new Request("https://doorbell.example/webhook", {
    method: "POST",
    headers: {
      "X-GitHub-Event": "issues",
      "X-GitHub-Delivery": "d-1",
      "X-Hub-Signature-256": sign(bodyText),
    },
    body: bodyText,
  });
  const res = await app.fetch(req);
  assert.equal(res.status, 503, "absent mirror must fail closed");
  const body = await res.json();
  assert.equal(body.filter_reason, REASON.stopStateUnknown);
  assert.equal(kv.handoffs().length, 0);
});

test("stop write requires auth, then the webhook honors the mirror", async () => {
  const { app } = setupApp();
  // No token -> 401.
  let res = await app.fetch(
    new Request("https://doorbell.example/stop", {
      method: "POST",
      body: JSON.stringify({ stopped: true }),
    }),
  );
  assert.equal(res.status, 401);
  // Wrong token -> 401.
  res = await app.fetch(
    new Request("https://doorbell.example/stop", {
      method: "POST",
      headers: { Authorization: "Bearer wrong" },
      body: JSON.stringify({ stopped: true }),
    }),
  );
  assert.equal(res.status, 401);
  // Malformed body with the right token -> 400.
  res = await app.fetch(
    new Request("https://doorbell.example/stop", {
      method: "POST",
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
      body: JSON.stringify({ stopped: "yes" }),
    }),
  );
  assert.equal(res.status, 400);
  // Push stopped=true.
  res = await app.fetch(
    new Request("https://doorbell.example/stop", {
      method: "POST",
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
      body: JSON.stringify({ stopped: true, reason: "test stop" }),
    }),
  );
  assert.equal(res.status, 200);
  // Now a valid owner delivery is filtered global_stop.
  const m = fixture("issues", "opened");
  m.repository.full_name = "jmanhype/recastroom-studio";
  m.sender = { login: "jmanhype", type: "User" };
  m.installation.account = { login: "jmanhype", type: "User" };
  const bodyText = JSON.stringify(m);
  res = await app.fetch(
    new Request("https://doorbell.example/webhook", {
      method: "POST",
      headers: {
        "X-GitHub-Event": "issues",
        "X-GitHub-Delivery": "d-1",
        "X-Hub-Signature-256": sign(bodyText),
      },
      body: bodyText,
    }),
  );
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.filter_reason, REASON.globalStop);
  // Lift the stop; a new version of the item flows as candidate.
  // (The global_stop handoff recorded the first version in
  // transport dedupe — record=true in the Go handler too — so the
  // redrive must be a new version, exactly as in the Go suite.)
  res = await app.fetch(
    new Request("https://doorbell.example/stop", {
      method: "POST",
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
      body: JSON.stringify({ stopped: false }),
    }),
  );
  assert.equal(res.status, 200);
  const m2 = fixture("issues", "edited");
  m2.issue.updated_at = "2026-12-09T21:29:30Z";
  m2.repository.full_name = "jmanhype/recastroom-studio";
  m2.sender = { login: "jmanhype", type: "User" };
  m2.installation.account = { login: "jmanhype", type: "User" };
  const body2 = JSON.stringify(m2);
  res = await app.fetch(
    new Request("https://doorbell.example/webhook", {
      method: "POST",
      headers: {
        "X-GitHub-Event": "issues",
        "X-GitHub-Delivery": "d-2",
        "X-Hub-Signature-256": sign(body2),
      },
      body: body2,
    }),
  );
  assert.equal(res.status, 200);
  assert.equal((await res.json()).candidacy, true);
});

test("pull requires auth and returns records verbatim in order", async () => {
  const { kv, app } = setupApp();
  // Seed two handoffs through the real sink.
  const sink = new KvSink(kv);
  await sink.deliver({ delivery_id: "d-1" }, '{"n":1}');
  await sink.deliver({ delivery_id: "d-2" }, '{"n":2}');
  // Unauthenticated -> 401.
  let res = await app.fetch(new Request("https://doorbell.example/pull"));
  assert.equal(res.status, 401);
  // Authenticated, from the start.
  res = await app.fetch(
    new Request("https://doorbell.example/pull", {
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
    }),
  );
  assert.equal(res.status, 200);
  let body = await res.json();
  assert.equal(body.records.length, 2);
  assert.equal(body.records[0].record, '{"n":1}');
  assert.equal(body.records[1].record, '{"n":2}');
  assert.equal(body.more, false);
  assert.equal(body.head_key, body.records[1].key);
  // Cursor: after the first key, only the second comes back.
  res = await app.fetch(
    new Request(
      "https://doorbell.example/pull?after=" +
        encodeURIComponent(body.records[0].key),
      { headers: { Authorization: "Bearer " + TEST_PULL_TOKEN } },
    ),
  );
  body = await res.json();
  assert.equal(body.records.length, 1);
  assert.equal(body.records[0].record, '{"n":2}');
});

test("candidate record carries the exact received payload bytes", async () => {
  const { kv, app } = setupApp();
  // Push stop=false so the doorbell will hand off.
  await app.fetch(
    new Request("https://doorbell.example/stop", {
      method: "POST",
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
      body: JSON.stringify({ stopped: false }),
    }),
  );
  // Hand-craft a body with unusual spacing: the stored record must
  // embed these exact bytes as github_event, not a reserialisation.
  const bodyText =
    '{ "action" : "opened",  "issue": {"number": 12, "updated_at": "' +
    TEST_UPDATED +
    '"}, "repository": {"id": 42, "full_name": "jmanhype/recastroom-studio"},' +
    ' "installation": {"id": 7, "account": {"login": "jmanhype", "type": "User"}},' +
    ' "sender": {"login": "jmanhype", "type": "User"} }';
  const res = await app.fetch(
    new Request("https://doorbell.example/webhook", {
      method: "POST",
      headers: {
        "X-GitHub-Event": "issues",
        "X-GitHub-Delivery": "d-1",
        "X-Hub-Signature-256": sign(bodyText),
      },
      body: bodyText,
    }),
  );
  assert.equal(res.status, 200);
  const stored = [...kv.map.entries()].find(([k]) => k.startsWith("handoff:"));
  assert.ok(stored, "handoff stored");
  assert.ok(
    stored[1].includes('"github_event":' + bodyText),
    "github_event is not the verbatim received body",
  );
  const parsed = JSON.parse(stored[1]);
  assert.equal(
    parsed.trigger_id,
    "fleet:v1:jmanhype/recastroom-studio:issues:12:" + TEST_UPDATED,
  );
});

// ------------------------------------------------------------------
// Delta-round tests (seat HOLD bases, 2026-12-21)
// ------------------------------------------------------------------

test("pull walks KV list pages past the per-call cap", async () => {
  const { kv, app } = setupApp();
  kv.pageCap = 2; // KV caps a list call at 1,000 keys; simulate at 2
  const sink = new KvSink(kv);
  for (let i = 1; i <= 5; i++) {
    await sink.deliver({ delivery_id: "d-" + i }, '{"n":' + i + "}");
  }
  const res = await app.fetch(
    new Request("https://doorbell.example/pull", {
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
    }),
  );
  assert.equal(res.status, 200);
  const body = await res.json();
  assert.equal(body.records.length, 5);
  assert.deepEqual(
    body.records.map((r) => r.record),
    ['{"n":1}', '{"n":2}', '{"n":3}', '{"n":4}', '{"n":5}'],
  );
  assert.equal(body.more, false);
});

test("ack drains named records only, under auth", async () => {
  const { kv, app } = setupApp();
  const sink = new KvSink(kv);
  await sink.deliver({ delivery_id: "d-1" }, '{"n":1}');
  await sink.deliver({ delivery_id: "d-2" }, '{"n":2}');
  await kv.put("stop:mirror", '{"stopped":false}');
  const pullRes = await app.fetch(
    new Request("https://doorbell.example/pull", {
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
    }),
  );
  const pulled = await pullRes.json();
  const firstKey = pulled.records[0].key;

  // Unauthenticated ack -> 401, nothing deleted.
  let res = await app.fetch(
    new Request("https://doorbell.example/ack", {
      method: "POST",
      body: JSON.stringify({ keys: [firstKey] }),
    }),
  );
  assert.equal(res.status, 401);
  assert.ok(kv.map.has(firstKey));

  // Authenticated ack of the first record + an attempt to name a
  // non-handoff key: only the handoff record is deleted.
  res = await app.fetch(
    new Request("https://doorbell.example/ack", {
      method: "POST",
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
      body: JSON.stringify({ keys: [firstKey, "stop:mirror"] }),
    }),
  );
  assert.equal(res.status, 200);
  const ackBody = await res.json();
  assert.equal(ackBody.deleted, 1);
  assert.ok(!kv.map.has(firstKey));
  assert.ok(kv.map.has("stop:mirror"), "ack deleted outside the drain");

  // The next pull offers only the un-acked record.
  const res2 = await app.fetch(
    new Request("https://doorbell.example/pull", {
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
    }),
  );
  const body2 = await res2.json();
  assert.equal(body2.records.length, 1);
  assert.equal(body2.records[0].record, '{"n":2}');

  // Malformed ack body -> 400.
  res = await app.fetch(
    new Request("https://doorbell.example/ack", {
      method: "POST",
      headers: { Authorization: "Bearer " + TEST_PULL_TOKEN },
      body: JSON.stringify({ keys: "nope" }),
    }),
  );
  assert.equal(res.status, 400);
});

test("body with literal newline whitespace is refused, not spliced", async () => {
  const { kv, handler } = setup();
  // Valid JSON with a literal newline between tokens: Go would
  // compact it; the port refuses it so a handoff line can never
  // contain a raw newline (worker README, difference 2).
  const m = fixture("issues", "opened");
  const bodyText = JSON.stringify(m, null, 1);
  assert.ok(bodyText.includes("\n"));
  const res = await send(handler, "issues", "d-1", bodyText, sign(bodyText));
  assert.equal(res.status, 400);
  assert.equal(kv.handoffs().length, 0);
});

test("non-integer issue number is malformed, as Go's int64 unmarshal", async () => {
  const { kv, handler } = setup();
  const m = fixture("issues", "opened");
  m.issue.number = 12.5;
  const bodyText = JSON.stringify(m);
  const res = await send(handler, "issues", "d-1", bodyText, sign(bodyText));
  assert.equal(res.status, 400);
  assert.equal(kv.handoffs().length, 0);
});
