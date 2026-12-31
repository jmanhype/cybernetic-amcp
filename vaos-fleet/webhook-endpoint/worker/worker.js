// VAOS Fleet doorbell — Cloudflare Workers port of the Go endpoint.
//
// This is a behavior port of ../internal/webhook (Go, stdlib only).
// The Go code is the reference; README.md in this directory lists
// every place the port's surface differs and why. The contract is
// the parent README: this endpoint validates, gates, deduplicates
// and hands off. It never admits work, and it can only ever emit
// the terminal-at-the-doorbell dispositions (ignored_filtered,
// duplicate, unavailable) — never a fleet assessment outcome.
//
// Storage is one Workers KV namespace (binding DOORBELL_KV):
//   dedupe:delivery:<id>     transport dedupe (replay)
//   dedupe:trigger:<id>      transport dedupe (handed-off Trigger)
//   handoff:<seq>:<delivery> one handoff record (the exact outbox
//                            line bytes, without the trailing \n)
//   meta:head                last allocated handoff seq (string)
//   stop:mirror              {"stopped":bool,"reason":str,...}
//
// KV has no conditional writes and no cross-isolate mutex, so the
// Go handler's mutex-serialised check-then-record becomes
// check-then-record within one invocation, best effort across
// isolates. That is exactly the posture the parent README assigns
// to multi-instance hosting: transport dedupe is not a second
// SeenSet — losing it costs duplicate handoffs, never double work,
// and the fleet's claim fold is the authority. Handoff keys carry
// the delivery id as a suffix so a seq-allocation race can never
// overwrite a stored record: two records may share a seq, never a
// key.
//
// Losslessness does NOT come from the key order: KV is eventually
// consistent, so a listing can miss a just-written record and a
// seq can be allocated from a stale head. It comes from the
// drain discipline: a handoff record stays in KV until the fleet
// poller acknowledges it (POST /ack) after appending it durably
// to the local outbox. A record the puller has not seen yet is
// still there on the next pull; a record whose ack was lost is
// pulled again and arrives as a duplicate the fleet claim
// settles. What the races can cost is ordering exactness and
// duplicates — never a record.
//
// Port-only surface (the Go binary's outbox is a local file; the
// hosted doorbell needs a way for the fleet to fetch it):
//   GET  /pull?after=<key>   bearer-auth; undrained records
//                            after the key, in key order,
//                            verbatim (within-drain paging)
//   POST /ack                bearer-auth; deletes the named
//                            handoff records (the drain ack)
//   POST /stop               bearer-auth; writes the stop mirror
//   GET  /stop               bearer-auth; reads the stop mirror
// The pull credential is a Worker secret set by the deployment
// leg; it is never logged and never appears in any record.
//
// Stop mirror, first boot: unlike the Go FileStop (a missing file
// means "no stop mirrored", with the fleet re-check behind it),
// the KV mirror is REQUIRED here. Absent or malformed mirror state
// is unknown state, and unknown state fails closed: /webhook
// answers 503 stop_state_unknown and hands off nothing until the
// fleet poller has pushed the fleet's stop state at least once.
// The fleet's own audit-derived stop check at intake remains the
// authority either way; the mirror only makes the doorbell stop
// handing off promptly, and it can never lift a fleet stop.

export const SCHEMA = "vaos-fleet.webhook-handoff.v1";
export const OBSERVE = "observe";

const ALLOWED_ACTIONS = {
  issues: { opened: true, edited: true, reopened: true },
  pull_request: {
    opened: true,
    edited: true,
    reopened: true,
    review_requested: true,
  },
};

export const DISPOSITION = {
  ignoredFiltered: "ignored_filtered",
  duplicate: "duplicate",
  unavailable: "unavailable",
};

export const REASON = {
  globalStop: "global_stop",
  selfOriginated: "self_originated",
  senderNotOwner: "sender_not_owner",
  botSender: "bot_sender",
  senderless: "senderless",
  repoNotInFleet: "repo_not_in_fleet",
  outOfScopeEvent: "out_of_scope_event",
  outOfScopeAction: "out_of_scope_action",
  staleTimestamp: "stale_timestamp",
  replayDelivery: "replay_delivery",
  triggerRecorded: "trigger_recorded",
  stopStateUnknown: "stop_state_unknown",
  dedupeUnavailable: "dedupe_unavailable",
  sinkUnavailable: "sink_unavailable",
};

const DEFAULT_WINDOW_MS = 15 * 60 * 1000;
const DEFAULT_MAX_BODY = 5 << 20;
const PULL_PAGE = 100;

// ------------------------------------------------------------------
// Small helpers
// ------------------------------------------------------------------

function hexToBytes(hex) {
  if (hex.length % 2 !== 0 || /[^0-9a-fA-F]/.test(hex)) return null;
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  }
  return out;
}

// Constant-time equality over bytes (lengths compared first, as in
// crypto/hmac.Equal via subtle.ConstantTimeCompare semantics).
export function timingSafeEqual(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

const textEncoder = new TextEncoder();

// HMAC-SHA256 signature check, mirroring VerifySignature in Go:
// header "sha256=<hex>", constant-time compare.
export async function verifySignature(secret, bodyBytes, header) {
  if (typeof header !== "string" || !header.startsWith("sha256=")) {
    return false;
  }
  const got = hexToBytes(header.slice("sha256=".length));
  if (got === null) return false;
  const key = await crypto.subtle.importKey(
    "raw",
    textEncoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = new Uint8Array(
    await crypto.subtle.sign("HMAC", key, bodyBytes),
  );
  return timingSafeEqual(got, mac);
}

const RFC3339_RE =
  /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;

// Strict RFC3339 parse (Go time.Parse(RFC3339) rejects what
// Date.parse would wave through). Returns epoch ms or null.
export function parseRFC3339(s) {
  const m = RFC3339_RE.exec(s);
  if (!m) return null;
  const [, y, mo, d, h, mi, se] = m;
  const year = +y, month = +mo, day = +d;
  if (month < 1 || month > 12 || +h > 23 || +mi > 59 || +se > 59) {
    return null;
  }
  const leap = year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0);
  const daysInMonth = [
    31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31,
  ][month - 1];
  if (day < 1 || day > daysInMonth) return null;
  const ms = Date.parse(s);
  return Number.isNaN(ms) ? null : ms;
}

// Go time.Time JSON form: RFC3339 with nanosecond fraction, trailing
// zeros trimmed, no fraction at all for whole seconds.
export function formatGoTime(date) {
  const iso = date.toISOString(); // always .mmmZ
  const frac = iso.slice(20, 24); // ".mmm"
  if (frac === ".000") return iso.slice(0, 20) + "Z";
  const trimmed = frac.replace(/0+$/, "");
  return iso.slice(0, 20) + trimmed + "Z";
}

// ------------------------------------------------------------------
// KV-backed DedupeStore / Sink / StopChecker (the Go interfaces)
// ------------------------------------------------------------------

export class KvDedupeStore {
  constructor(kv) {
    this.kv = kv;
  }
  async seenDelivery(deliveryID) {
    return (await this.kv.get("dedupe:delivery:" + deliveryID)) !== null;
  }
  async seenTrigger(triggerID) {
    return (await this.kv.get("dedupe:trigger:" + triggerID)) !== null;
  }
  async record(deliveryID, triggerID, atISO) {
    if (deliveryID !== "") {
      await this.kv.put("dedupe:delivery:" + deliveryID, atISO);
    }
    if (triggerID !== "") {
      await this.kv.put("dedupe:trigger:" + triggerID, atISO);
    }
  }
}

export class KvSink {
  constructor(kv) {
    this.kv = kv;
  }
  // Stores the record string under a freshly allocated seq key.
  // The delivery-id suffix makes the key unique even if two
  // invocations allocate the same seq concurrently.
  async deliver(handoff, recordString) {
    const headRaw = await this.kv.get("meta:head");
    const head = headRaw === null ? 0 : Number.parseInt(headRaw, 10);
    if (!Number.isInteger(head) || head < 0) {
      throw new Error("handoff head counter malformed");
    }
    const seq = head + 1;
    const key =
      "handoff:" + String(seq).padStart(12, "0") + ":" + handoff.delivery_id;
    await this.kv.put(key, recordString);
    await this.kv.put("meta:head", String(seq));
    return key;
  }
}

export class KvStopChecker {
  constructor(kv) {
    this.kv = kv;
  }
  // Absent or malformed mirror = unknown state = error (the
  // handler fails closed on it). See the header note.
  async stopped() {
    const raw = await this.kv.get("stop:mirror");
    if (raw === null) throw new Error("stop mirror unset");
    let state;
    try {
      state = JSON.parse(raw);
    } catch {
      throw new Error("stop mirror malformed");
    }
    if (state === null || typeof state.stopped !== "boolean") {
      throw new Error("stop mirror malformed");
    }
    return state.stopped;
  }
}

// ------------------------------------------------------------------
// The handler core (a direct port of handler.go)
// ------------------------------------------------------------------

export function createHandler(cfg) {
  // Mirrors NewHandler's fail-closed validation.
  if (!cfg || !cfg.secret) throw new Error("webhook secret is required");
  if (!cfg.owner) {
    throw new Error("owner login is required (sole originating sender)");
  }
  if (!cfg.repos || cfg.repos.length === 0) {
    throw new Error("repo allowlist is required (empty is not 'all')");
  }
  if (!cfg.store || !cfg.sink || !cfg.stop) {
    throw new Error("dedupe store, sink and stop checker are required");
  }
  const windowMs = cfg.timestampWindowMs > 0 ? cfg.timestampWindowMs : DEFAULT_WINDOW_MS;
  const maxBody = cfg.maxBodyBytes > 0 ? cfg.maxBodyBytes : DEFAULT_MAX_BODY;
  const audit = cfg.audit || (() => {});
  const nowFn = cfg.now || (() => new Date());
  const repos = new Set(cfg.repos);

  function base(nowISO, deliveryID, event, p) {
    const out = {
      schema: SCHEMA,
      event_type: event,
      action: typeof p.action === "string" ? p.action : "",
      transport: "github_app_webhook",
      delivery_id: deliveryID,
      received_at: nowISO,
      candidacy: false,
      endpoint_disposition: null,
      filter_reason: null,
      accept_mode: OBSERVE,
      effective_mode: OBSERVE,
      fleet_assessment_required: false,
      sender: null,
      sender_type: null,
      installation: { id: 0 },
    };
    if (p.repository && typeof p.repository === "object") {
      if (typeof p.repository.full_name === "string" && p.repository.full_name !== "") {
        out.repo = p.repository.full_name;
      }
      if (typeof p.repository.id === "number" && p.repository.id !== 0) {
        out.repository_id = p.repository.id;
      }
    }
    if (p.sender && typeof p.sender.login === "string" && p.sender.login !== "") {
      out.sender = p.sender.login;
      out.sender_type = typeof p.sender.type === "string" ? p.sender.type : "";
    }
    if (p.installation && typeof p.installation === "object") {
      if (typeof p.installation.id === "number") out.installation.id = p.installation.id;
      const acct = p.installation.account;
      if (acct && typeof acct === "object") {
        if (typeof acct.login === "string" && acct.login !== "") out.installation.account = acct.login;
        if (typeof acct.type === "string" && acct.type !== "") out.installation.account_type = acct.type;
      }
    }
    return out;
  }

  // Serialises a handoff exactly as Go's encoding/json marshals the
  // Handoff struct: struct field order, the same omitempty rules.
  // (Go additionally HTML-escapes strings inside the payload and
  // compacts github_event; the fleet decodes JSON, so the values —
  // and the identity derived from them — are identical either way.
  // github_event here is spliced in as the exact received bytes.)
  function marshalHandoff(out, rawBodyText) {
    const o = {};
    o.schema = out.schema;
    if (out.trigger_id) o.trigger_id = out.trigger_id;
    o.event_type = out.event_type;
    if (out.action) o.action = out.action;
    if (out.repo) o.repo = out.repo;
    if (out.repository_id) o.repository_id = out.repository_id;
    if (out.number) o.number = out.number;
    if (out.version) o.version = out.version;
    if (out.item_id) o.item_id = out.item_id;
    o.sender = out.sender;
    o.sender_type = out.sender_type;
    o.transport = out.transport;
    const inst = { id: out.installation.id };
    if (out.installation.account) inst.account = out.installation.account;
    if (out.installation.account_type) inst.account_type = out.installation.account_type;
    o.installation = inst;
    o.delivery_id = out.delivery_id;
    o.received_at = out.received_at;
    o.candidacy = out.candidacy;
    o.endpoint_disposition = out.endpoint_disposition;
    o.filter_reason = out.filter_reason;
    o.accept_mode = out.accept_mode;
    o.effective_mode = out.effective_mode;
    o.fleet_assessment_required = out.fleet_assessment_required;
    const json = JSON.stringify(o);
    if (rawBodyText !== null && rawBodyText !== undefined) {
      return json.slice(0, -1) + ',"github_event":' + rawBodyText + "}";
    }
    return json;
  }

  function auditLine(nowISO, type, out, reason) {
    let r = reason || "";
    if (r === "" && out && out.filter_reason) r = out.filter_reason;
    const line = { time: nowISO, type };
    if (out && out.delivery_id) line.delivery_id = out.delivery_id;
    if (out && out.event_type) line.event_type = out.event_type;
    if (out && out.action) line.action = out.action;
    if (out && out.trigger_id) line.trigger_id = out.trigger_id;
    if (out && out.repo) line.repo = out.repo;
    line.sender = out && out.sender !== undefined ? out.sender : null;
    line.endpoint_disposition =
      out && out.endpoint_disposition !== undefined
        ? out.endpoint_disposition
        : null;
    if (r !== "") line.filter_reason = r;
    line.candidacy = out ? out.candidacy : false;
    audit(JSON.stringify(line));
  }

  function responseBody(out) {
    // Go marshals response maps with sorted keys.
    return (
      JSON.stringify({
        accept_mode: out.accept_mode,
        candidacy: out.candidacy,
        endpoint_disposition: out.endpoint_disposition,
        filter_reason: out.filter_reason,
        status: "ok",
        trigger_id: out.trigger_id || "",
      }) + "\n"
    );
  }

  function jsonResponse(status, bodyText) {
    return new Response(bodyText, {
      status,
      headers: { "Content-Type": "application/json" },
    });
  }

  function errorResponse(status, message) {
    return jsonResponse(status, JSON.stringify({ error: message }) + "\n");
  }

  async function unavailable(nowISO, out, reason) {
    out.endpoint_disposition = DISPOSITION.unavailable;
    out.filter_reason = reason;
    auditLine(nowISO, "webhook_disposition", out, reason);
    return jsonResponse(503, responseBody(out));
  }

  async function deliver(nowISO, out, record, rawBodyText) {
    const recordString = marshalHandoff(
      out,
      out.candidacy ? rawBodyText : null,
    );
    try {
      await cfg.sink.deliver(out, recordString);
    } catch {
      return unavailable(nowISO, out, REASON.sinkUnavailable);
    }
    if (record) {
      try {
        await cfg.store.record(out.delivery_id, out.trigger_id || "", nowISO);
      } catch {
        // Handed off but not deduped: ask for a retry and let the
        // fleet SeenSet absorb the duplicate candidate.
        return unavailable(nowISO, out, REASON.dedupeUnavailable);
      }
    }
    auditLine(nowISO, "webhook_disposition", out, "");
    return jsonResponse(200, responseBody(out));
  }

  async function terminal(nowISO, out, disposition, reason, record, rawBodyText) {
    out.endpoint_disposition = disposition;
    out.filter_reason = reason;
    return deliver(nowISO, out, record, rawBodyText);
  }

  function senderLock(p) {
    const s = p.sender;
    if (!s || typeof s.login !== "string" || s.login === "") {
      return REASON.senderless;
    }
    if (s.login === "github-actions[bot]" && s.type === "Bot") {
      return REASON.selfOriginated;
    }
    if (s.type === "Bot" || s.login.endsWith("[bot]")) {
      return REASON.botSender;
    }
    if (s.login !== cfg.owner) return REASON.senderNotOwner;
    return "";
  }

  // Go's json.Unmarshal into the typed payload struct refuses
  // wrong-typed fields; mirror that before any field is trusted.
  function payloadTypeError(p) {
    const isObj = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
    if (!isObj(p)) return true;
    if (p.action !== undefined && typeof p.action !== "string") return true;
    // Go's int64 fields accept null (a no-op) and integers, and
    // refuse everything else, including non-integer numbers.
    const isInt = (v) =>
      v === undefined || v === null || (typeof v === "number" && Number.isInteger(v));
    for (const k of ["issue", "pull_request"]) {
      if (p[k] !== undefined && p[k] !== null) {
        if (!isObj(p[k])) return true;
        if (!isInt(p[k].number)) return true;
        if (p[k].updated_at !== undefined && typeof p[k].updated_at !== "string") return true;
      }
    }
    if (p.repository !== undefined && p.repository !== null) {
      if (!isObj(p.repository)) return true;
      if (!isInt(p.repository.id)) return true;
      if (p.repository.full_name !== undefined && typeof p.repository.full_name !== "string") return true;
    }
    if (p.installation !== undefined && p.installation !== null) {
      if (!isObj(p.installation)) return true;
      if (!isInt(p.installation.id)) return true;
      const a = p.installation.account;
      if (a !== undefined && a !== null) {
        if (!isObj(a)) return true;
        if (a.login !== undefined && typeof a.login !== "string") return true;
        if (a.type !== undefined && typeof a.type !== "string") return true;
      }
    }
    if (p.sender !== undefined && p.sender !== null) {
      if (!isObj(p.sender)) return true;
      if (!isInt(p.sender.id)) return true;
      if (p.sender.login !== undefined && typeof p.sender.login !== "string") return true;
      if (p.sender.type !== undefined && typeof p.sender.type !== "string") return true;
    }
    return false;
  }

  async function webhook(request) {
    const nowDate = nowFn();
    const nowISO = formatGoTime(nowDate);
    const nowMs = nowDate.getTime();
    const deliveryID = request.headers.get("X-GitHub-Delivery") || "";
    const event = request.headers.get("X-GitHub-Event") || "";

    const buf = new Uint8Array(await request.arrayBuffer());
    if (buf.byteLength > maxBody) {
      auditLine(nowISO, "webhook_rejected", { delivery_id: deliveryID, event_type: event }, "body_too_large_or_unreadable");
      return errorResponse(413, "body too large or unreadable");
    }
    if (!(await verifySignature(cfg.secret, buf, request.headers.get("X-Hub-Signature-256")))) {
      auditLine(nowISO, "webhook_rejected", { delivery_id: deliveryID, event_type: event }, "bad_signature");
      return errorResponse(401, "bad signature");
    }
    if (deliveryID === "") {
      auditLine(nowISO, "webhook_rejected", { event_type: event }, "missing_delivery_id");
      return errorResponse(400, "missing X-GitHub-Delivery");
    }
    const bodyText = new TextDecoder().decode(buf);
    let p;
    try {
      p = JSON.parse(bodyText);
    } catch {
      auditLine(nowISO, "webhook_rejected", { delivery_id: deliveryID, event_type: event }, "malformed_json");
      return errorResponse(400, "malformed JSON");
    }
    // Port-only refusal (worker README, difference 2): the
    // handoff record splices this body into a one-line JSONL
    // record. Go compacts a json.RawMessage, so its line can
    // never contain a raw newline; a body carrying literal
    // CR/LF whitespace between tokens would break the port's
    // line format, so it is refused as malformed instead of
    // being re-serialized (which would diverge from Go's
    // compaction for exotic number/key forms). GitHub sends
    // compact single-line JSON; this refuses nothing GitHub
    // sends.
    if (bodyText.includes("\n") || bodyText.includes("\r")) {
      auditLine(nowISO, "webhook_rejected", { delivery_id: deliveryID, event_type: event }, "malformed_json");
      return errorResponse(400, "malformed JSON");
    }
    if (payloadTypeError(p)) {
      auditLine(nowISO, "webhook_rejected", { delivery_id: deliveryID, event_type: event }, "malformed_json");
      return errorResponse(400, "malformed JSON");
    }
    if (event === "ping") {
      auditLine(nowISO, "webhook_ping", base(nowISO, deliveryID, event, p), "");
      return jsonResponse(200, JSON.stringify({ status: "pong" }) + "\n");
    }

    const out = base(nowISO, deliveryID, event, p);

    const actions = ALLOWED_ACTIONS[event];
    if (!actions) {
      return terminal(nowISO, out, DISPOSITION.ignoredFiltered, REASON.outOfScopeEvent, true, bodyText);
    }
    if (!actions[out.action]) {
      return terminal(nowISO, out, DISPOSITION.ignoredFiltered, REASON.outOfScopeAction, true, bodyText);
    }

    const isPR = event === "pull_request";
    const source = isPR ? p.pull_request : p.issue;
    const itemPrefix = isPR ? "pr" : "issue";
    if (
      !source ||
      typeof source.number !== "number" ||
      source.number <= 0 ||
      !out.repo ||
      typeof source.updated_at !== "string" ||
      source.updated_at === ""
    ) {
      auditLine(nowISO, "webhook_rejected", out, "malformed_event");
      return errorResponse(400, "malformed event");
    }
    const updatedMs = parseRFC3339(source.updated_at);
    if (updatedMs === null) {
      auditLine(nowISO, "webhook_rejected", out, "malformed_event");
      return errorResponse(400, "malformed updated_at");
    }
    out.number = source.number;
    out.version = source.updated_at;
    out.item_id = itemPrefix + "-" + source.number;
    out.trigger_id =
      "fleet:v1:" + out.repo + ":" + event + ":" + source.number + ":" + source.updated_at;

    const d = nowMs - updatedMs;
    if (d > windowMs || d < -windowMs) {
      return terminal(nowISO, out, DISPOSITION.ignoredFiltered, REASON.staleTimestamp, true, bodyText);
    }
    let seen;
    try {
      seen = await cfg.store.seenDelivery(deliveryID);
    } catch {
      return unavailable(nowISO, out, REASON.dedupeUnavailable);
    }
    if (seen) {
      return terminal(nowISO, out, DISPOSITION.duplicate, REASON.replayDelivery, false, bodyText);
    }
    let stopped;
    try {
      stopped = await cfg.stop.stopped();
    } catch {
      return unavailable(nowISO, out, REASON.stopStateUnknown); // fail closed
    }
    if (stopped) {
      return terminal(nowISO, out, DISPOSITION.ignoredFiltered, REASON.globalStop, true, bodyText);
    }
    const lockReason = senderLock(p);
    if (lockReason !== "") {
      return terminal(nowISO, out, DISPOSITION.ignoredFiltered, lockReason, true, bodyText);
    }
    if (!repos.has(out.repo)) {
      return terminal(nowISO, out, DISPOSITION.ignoredFiltered, REASON.repoNotInFleet, true, bodyText);
    }
    try {
      seen = await cfg.store.seenTrigger(out.trigger_id);
    } catch {
      return unavailable(nowISO, out, REASON.dedupeUnavailable);
    }
    if (seen) {
      return terminal(nowISO, out, DISPOSITION.duplicate, REASON.triggerRecorded, true, bodyText);
    }

    out.candidacy = true;
    out.fleet_assessment_required = true;
    return deliver(nowISO, out, true, bodyText);
  }

  function health() {
    return jsonResponse(
      200,
      JSON.stringify({
        accept_mode: OBSERVE,
        schema: SCHEMA,
        service: "vaos-fleet-webhook",
        status: "ok",
      }) + "\n",
    );
  }

  return { webhook, health, marshalHandoff };
}

// ------------------------------------------------------------------
// The Worker app: routes + the port-only pull/stop surface
// ------------------------------------------------------------------

export function createApp(env, opts = {}) {
  const kv = env.DOORBELL_KV;
  const secret = env.VAOS_GITHUB_WEBHOOK_SECRET || "";
  const owner = env.VAOS_FLEET_OWNER || "";
  const repos = (env.VAOS_FLEET_REPOS || "")
    .split(",")
    .map((r) => r.trim())
    .filter((r) => r !== "");
  const pullToken = env.VAOS_PULL_TOKEN || "";
  const nowFn = opts.now || (() => new Date());
  const audit = opts.audit || ((line) => console.log(line));

  let handler = null;
  let handlerError = null;
  try {
    if (!kv) throw new Error("DOORBELL_KV binding is required");
    handler = createHandler({
      secret,
      owner,
      repos,
      store: new KvDedupeStore(kv),
      sink: new KvSink(kv),
      stop: new KvStopChecker(kv),
      timestampWindowMs: Number(env.VAOS_TIMESTAMP_WINDOW_MS || 0),
      maxBodyBytes: Number(env.VAOS_MAX_BODY_BYTES || 0),
      audit,
      now: nowFn,
    });
  } catch (e) {
    handlerError = e;
  }

  function authorized(request) {
    if (!pullToken) return "unconfigured";
    const header = request.headers.get("Authorization") || "";
    if (!header.startsWith("Bearer ")) return "denied";
    const got = textEncoder.encode(header.slice("Bearer ".length));
    const want = textEncoder.encode(pullToken);
    return timingSafeEqual(got, want) ? "ok" : "denied";
  }

  async function pull(request, url) {
    const auth = authorized(request);
    if (auth === "unconfigured") {
      return new Response(JSON.stringify({ error: "pull not configured" }) + "\n", {
        status: 503, headers: { "Content-Type": "application/json" },
      });
    }
    if (auth !== "ok") {
      return new Response(JSON.stringify({ error: "unauthorized" }) + "\n", {
        status: 401, headers: { "Content-Type": "application/json" },
      });
    }
    const after = url.searchParams.get("after") || "";
    // KV list returns at most 1,000 keys per call and pages via
    // a cursor; walk it until the listing completes or a full
    // page of keys past `after` is collected (bounded calls).
    const keys = [];
    let listCursor;
    for (let calls = 0; calls < 20 && keys.length <= PULL_PAGE; calls++) {
      const listed = await kv.list({ prefix: "handoff:", limit: 1000, cursor: listCursor });
      for (const k of listed.keys) {
        if (k.name > after) keys.push(k.name);
      }
      if (listed.list_complete) break;
      listCursor = listed.cursor;
      if (!listCursor) break;
    }
    keys.sort();
    const page = keys.slice(0, PULL_PAGE);
    const records = [];
    for (const key of page) {
      const value = await kv.get(key);
      if (value === null) continue; // expired between list and get
      records.push({ key, record: value });
    }
    const body = {
      head_key: records.length > 0 ? records[records.length - 1].key : after,
      more: keys.length > page.length,
      records,
    };
    return new Response(JSON.stringify(body) + "\n", {
      status: 200, headers: { "Content-Type": "application/json" },
    });
  }

  // POST /ack {keys: [...]} — the drain acknowledgement. The
  // poller calls this only after the named records are durably
  // appended to the fleet outbox; the Worker deletes them, so
  // the pull surface is a drain, not a high-water cursor: a
  // record leaves KV only after the fleet has it on disk, and
  // anything not acked is offered again on the next pull. A
  // failed ack deletes nothing the caller did not name and is
  // retryable — the cost of a lost ack is duplicate records,
  // which the fleet's claim discipline settles.
  async function ack(request) {
    const auth = authorized(request);
    if (auth === "unconfigured") {
      return new Response(JSON.stringify({ error: "pull not configured" }) + "\n", {
        status: 503, headers: { "Content-Type": "application/json" },
      });
    }
    if (auth !== "ok") {
      return new Response(JSON.stringify({ error: "unauthorized" }) + "\n", {
        status: 401, headers: { "Content-Type": "application/json" },
      });
    }
    let body;
    try {
      body = JSON.parse(await request.text());
    } catch {
      return new Response(JSON.stringify({ error: "malformed JSON" }) + "\n", {
        status: 400, headers: { "Content-Type": "application/json" },
      });
    }
    if (
      body === null ||
      !Array.isArray(body.keys) ||
      body.keys.some((k) => typeof k !== "string")
    ) {
      return new Response(JSON.stringify({ error: "keys (string array) is required" }) + "\n", {
        status: 400, headers: { "Content-Type": "application/json" },
      });
    }
    let deleted = 0;
    try {
      for (const key of body.keys) {
        if (!key.startsWith("handoff:")) continue; // never delete outside the drain
        await kv.delete(key);
        deleted++;
      }
    } catch {
      return new Response(JSON.stringify({ error: "ack failed" }) + "\n", {
        status: 503, headers: { "Content-Type": "application/json" },
      });
    }
    return new Response(JSON.stringify({ deleted, status: "ok" }) + "\n", {
      status: 200, headers: { "Content-Type": "application/json" },
    });
  }

  async function stopWrite(request) {
    const auth = authorized(request);
    if (auth === "unconfigured") {
      return new Response(JSON.stringify({ error: "pull not configured" }) + "\n", {
        status: 503, headers: { "Content-Type": "application/json" },
      });
    }
    if (auth !== "ok") {
      return new Response(JSON.stringify({ error: "unauthorized" }) + "\n", {
        status: 401, headers: { "Content-Type": "application/json" },
      });
    }
    let body;
    try {
      body = JSON.parse(await request.text());
    } catch {
      return new Response(JSON.stringify({ error: "malformed JSON" }) + "\n", {
        status: 400, headers: { "Content-Type": "application/json" },
      });
    }
    if (body === null || typeof body.stopped !== "boolean") {
      return new Response(JSON.stringify({ error: "stopped (boolean) is required" }) + "\n", {
        status: 400, headers: { "Content-Type": "application/json" },
      });
    }
    const mirror = {
      reason: typeof body.reason === "string" ? body.reason : "",
      stopped: body.stopped,
      updated_at: formatGoTime(nowFn()),
    };
    await kv.put(
      "stop:mirror",
      JSON.stringify({
        reason: mirror.reason,
        stopped: mirror.stopped,
        updated_at: mirror.updated_at,
      }),
    );
    return new Response(
      JSON.stringify({ status: "ok", stopped: mirror.stopped }) + "\n",
      { status: 200, headers: { "Content-Type": "application/json" } },
    );
  }

  async function stopRead(request) {
    const auth = authorized(request);
    if (auth === "unconfigured") {
      return new Response(JSON.stringify({ error: "pull not configured" }) + "\n", {
        status: 503, headers: { "Content-Type": "application/json" },
      });
    }
    if (auth !== "ok") {
      return new Response(JSON.stringify({ error: "unauthorized" }) + "\n", {
        status: 401, headers: { "Content-Type": "application/json" },
      });
    }
    const raw = await kv.get("stop:mirror");
    if (raw === null) {
      return new Response(JSON.stringify({ error: "stop mirror unset" }) + "\n", {
        status: 404, headers: { "Content-Type": "application/json" },
      });
    }
    return new Response(raw + "\n", {
      status: 200, headers: { "Content-Type": "application/json" },
    });
  }

  async function fetch(request) {
    const url = new URL(request.url);
    // Fail closed on bad config, as the Go binary refuses to start:
    // the Worker has no boot, so it refuses every request instead.
    if (handlerError) {
      return new Response(
        JSON.stringify({ error: "endpoint misconfigured" }) + "\n",
        { status: 503, headers: { "Content-Type": "application/json" } },
      );
    }
    if (request.method === "POST" && url.pathname === "/webhook") {
      return handler.webhook(request);
    }
    if (request.method === "GET" && url.pathname === "/healthz") {
      return handler.health();
    }
    if (request.method === "GET" && url.pathname === "/pull") {
      return pull(request, url);
    }
    if (request.method === "POST" && url.pathname === "/ack") {
      return ack(request);
    }
    if (request.method === "POST" && url.pathname === "/stop") {
      return stopWrite(request);
    }
    if (request.method === "GET" && url.pathname === "/stop") {
      return stopRead(request);
    }
    return new Response(JSON.stringify({ error: "not found" }) + "\n", {
      status: 404, headers: { "Content-Type": "application/json" },
    });
  }

  return { fetch };
}

export default {
  async fetch(request, env) {
    const app = createApp(env);
    return app.fetch(request);
  },
};
