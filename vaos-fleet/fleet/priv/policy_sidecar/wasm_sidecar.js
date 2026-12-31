// Real-WASM policy sidecar (Node/V8 WebAssembly) — NOT Wasmtime.
// Disposable per decision: reads ONE JSON envelope line on stdin,
// re-verifies the module SHA-256 pin, rejects any module with imports
// (no fs/network/clock authority is ever provided), instantiates with
// an empty import object, writes request fields into the module's
// exported memory, calls exported decide(auth, tenant, check, roles),
// prints ONE JSON verdict line, exits. Any error is a deny verdict.
// A looping module never returns; the caller deadline SIGKILLs this
// process (tested host-side).
"use strict";
const crypto = require("crypto");

const MAX_STDIN = 2 * 1024 * 1024;
const TENANT_AT = 0, CHECK_AT = 256, ROLES_AT = 512;
const TENANT_MAX = 255, CHECK_MAX = 255, ROLES_MAX = 511;

function emit(verdict, reasons, policyHash) {
  process.stdout.write(JSON.stringify({
    verdict, reasons, policy_hash: policyHash || null, stub: false,
  }) + "\n", () => process.exit(0));
}

let buf = "";
let overflow = false;
process.stdin.setEncoding("utf8");
let done = false;
process.stdin.on("data", (chunk) => {
  buf += chunk;
  if (buf.length > MAX_STDIN) overflow = true;
  if (!done && (overflow || buf.includes("\n"))) { done = true; main(); }
});
process.stdin.on("end", () => { if (!done) { done = true; main(); } });
function main() {
  let expected = null;
  try {
    if (overflow) return emit("deny", ["sidecar: envelope too large"], null);
    const env = JSON.parse(buf.trim().split("\n")[0]);
    expected = typeof env.expected_hash === "string" ? env.expected_hash : null;
    const req = env.request;
    if (!req || typeof req !== "object" || typeof env.module_b64 !== "string" || !expected) {
      return emit("deny", ["sidecar: malformed envelope"], expected);
    }
    const bytes = Buffer.from(env.module_b64, "base64");
    const hash = crypto.createHash("sha256").update(bytes).digest("hex");
    if (hash !== expected) return emit("deny", ["sidecar: hash_mismatch"], expected);

    const mod = new WebAssembly.Module(bytes);
    if (WebAssembly.Module.imports(mod).length !== 0) {
      return emit("deny", ["sidecar: module imports forbidden"], expected);
    }
    const instance = new WebAssembly.Instance(mod, {});
    const { memory, decide } = instance.exports;
    if (!(memory instanceof WebAssembly.Memory) || typeof decide !== "function") {
      return emit("deny", ["sidecar: missing memory/decide exports"], expected);
    }
    if (memory.buffer.byteLength > 65536) {
      return emit("deny", ["sidecar: memory exceeds one page"], expected);
    }

    const subject = (req.subject && typeof req.subject === "object") ? req.subject : {};
    const auth = subject.authenticated === true ? 1 : 0;
    const tenant = typeof req.tenant === "string" ? req.tenant : "";
    const check = typeof req.check === "string" ? req.check : "";
    const rawRoles = Array.isArray(subject.roles) ? subject.roles : [];
    // Newline/control/non-ASCII in a held role breaks the newline-joined
    // ABI (substring forgery) or downcase parity: deny outright.
    if (rawRoles.some((r) => typeof r !== "string" || !/^[\x21-\x7E]+$/.test(r))) {
      return emit("deny", ["sidecar: invalid role"], expected);
    }
    const roles = rawRoles.map((r) => r.toLowerCase());
    const rolesBlob = "\n" + roles.join("\n") + (roles.length ? "\n" : "");

    const enc = new TextEncoder();
    const t = enc.encode(tenant), c = enc.encode(check), r = enc.encode(rolesBlob);
    if (t.length > TENANT_MAX || c.length > CHECK_MAX || r.length > ROLES_MAX) {
      return emit("deny", ["sidecar: request field too large"], expected);
    }
    const mem = new Uint8Array(memory.buffer);
    mem.set(t, TENANT_AT); mem.set(c, CHECK_AT); mem.set(r, ROLES_AT);

    const result = decide(auth, TENANT_AT, t.length, CHECK_AT, c.length, ROLES_AT, r.length);
    if (memory.buffer.byteLength > 65536) {
      return emit("deny", ["sidecar: memory grew past one page"], expected);
    }
    if (result === 1) return emit("allow", ["wasm decide: allow"], expected);
    if (result === 0) return emit("deny", ["wasm decide: deny"], expected);
    return emit("deny", ["sidecar: bad decide result"], expected);
  } catch (e) {
    return emit("deny", ["sidecar: " + String(e && e.message || e).slice(0, 200)], expected);
  }
}
