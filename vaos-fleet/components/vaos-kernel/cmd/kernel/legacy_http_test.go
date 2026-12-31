package main

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"
	"time"

	gjwt "github.com/golang-jwt/jwt/v5"

	"vaos-kernel/internal/audit"
	kjwt "vaos-kernel/internal/jwt"
	"vaos-kernel/internal/nhi"
	"vaos-kernel/internal/signing"
	"vaos-kernel/pkg/models"
)

// Test-only fakes. No real secret appears anywhere in this file.
const legacyTestSecret = "legacy-http-test-bearer"

var legacyTestSigningKey = []byte("legacy-http-test-signing-key")

type legacyTestEnv struct {
	server   *httptest.Server
	client   *http.Client
	registry *nhi.Registry
	ledger   *audit.Ledger
	signer   *signing.Signer
}

func newLegacyTestEnv(t *testing.T, apiSecret string) *legacyTestEnv {
	t.Helper()
	registry := nhi.NewRegistry()
	if err := registry.RegisterAgent(models.Agent{
		ID: "bootstrap-agent", Name: "Bootstrap Agent",
		State: models.AgentStateIdle, ReputationScore: 1,
	}); err != nil {
		t.Fatal(err)
	}
	issuer, err := kjwt.NewIssuer(legacyTestSigningKey, registry)
	if err != nil {
		t.Fatal(err)
	}
	ledger := audit.NewLedger(io.Discard)
	signer, err := signing.NewSigner(filepath.Join(t.TempDir(), "signing.key"))
	if err != nil {
		t.Fatal(err)
	}
	// Mirror main.go's original dev-tolerant middleware so the
	// mounted wiring under test is the wiring that ships.
	requireAuth := func(next http.HandlerFunc) http.HandlerFunc {
		return func(w http.ResponseWriter, r *http.Request) {
			if apiSecret != "" {
				auth := r.Header.Get("Authorization")
				token := strings.TrimPrefix(auth, "Bearer ")
				if !strings.HasPrefix(auth, "Bearer ") ||
					subtle.ConstantTimeCompare([]byte(token), []byte(apiSecret)) != 1 {
					http.Error(w, "unauthorized", http.StatusUnauthorized)
					return
				}
			}
			next(w, r)
		}
	}
	mux := http.NewServeMux()
	mountLegacy(mux, &legacyAPI{
		registry: registry, issuer: issuer, ledger: ledger, signer: signer,
	}, apiSecret, requireAuth)
	server := httptest.NewServer(mux)
	t.Cleanup(server.Close)
	return &legacyTestEnv{
		server: server,
		// Proxy:nil — loopback must never leave the machine,
		// whatever proxy environment the test process inherits.
		client:   &http.Client{Transport: &http.Transport{Proxy: nil}},
		registry: registry, ledger: ledger, signer: signer,
	}
}

// do sends a real HTTP request; bearer "" sends no Authorization.
func (e *legacyTestEnv) do(t *testing.T, method, path, bearer string, body interface{}) (int, map[string]interface{}, string) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		raw, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reader = bytes.NewReader(raw)
	}
	req, err := http.NewRequest(method, e.server.URL+path, reader)
	if err != nil {
		t.Fatal(err)
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	resp, err := e.client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	decoded := map[string]interface{}{}
	_ = json.Unmarshal(raw, &decoded)
	return resp.StatusCode, decoded, string(raw)
}

func (e *legacyTestEnv) registerFleet(t *testing.T) {
	t.Helper()
	status, _, raw := e.do(t, http.MethodPost, "/api/agents", legacyTestSecret, map[string]interface{}{
		"agent_id": "vaos-fleet", "name": "VAOS Fleet",
		"roles":        []map[string]interface{}{{"name": "fleet", "description": "trust loop"}},
		"capabilities": []map[string]interface{}{{"name": "sdlc", "description": "bounded work"}},
		"metadata":     map[string]string{"system": "fleet"},
	})
	if status != http.StatusCreated {
		t.Fatalf("register: %d %s", status, raw)
	}
}

func (e *legacyTestEnv) issueToken(t *testing.T, agentID, intentHash string) map[string]interface{} {
	t.Helper()
	status, body, raw := e.do(t, http.MethodPost, "/api/token", legacyTestSecret, map[string]string{
		"agent_id": agentID, "intent_hash": intentHash, "action_type": "test",
	})
	if status != http.StatusOK {
		t.Fatalf("token: %d %s", status, raw)
	}
	return body
}

func TestLegacyRegistrationAndTokenAuditReference(t *testing.T) {
	env := newLegacyTestEnv(t, legacyTestSecret)
	env.registerFleet(t)

	issued := env.issueToken(t, "vaos-fleet", "fingerprint-1")
	for _, field := range []string{"token", "token_id", "agent_id", "expires_at", "audit_id", "audit_attestation", "audit_signature"} {
		if issued[field] == nil || issued[field] == "" {
			t.Fatalf("token response missing %s: %v", field, issued)
		}
	}
	if issued["ttl_seconds"] != float64(60) {
		t.Fatalf("ttl_seconds = %v", issued["ttl_seconds"])
	}
	// The audit reference is the real ledger entry, signed.
	found := false
	for _, entry := range env.ledger.Entries() {
		if entry.ID == issued["audit_id"] && entry.Action == "token_issued" &&
			entry.Attestation == issued["audit_attestation"] {
			found = true
		}
	}
	if !found {
		t.Fatal("audit_id does not name a token_issued ledger entry")
	}
	if !env.signer.Verify([]byte(issued["audit_attestation"].(string)), issued["audit_signature"].(string)) {
		t.Fatal("audit_signature does not verify over audit_attestation")
	}
	// No audit entry anywhere carries the token.
	for _, entry := range env.ledger.Entries() {
		raw, _ := json.Marshal(entry)
		if strings.Contains(string(raw), issued["token"].(string)) {
			t.Fatal("token leaked into audit ledger")
		}
	}
}

func TestLegacyVerifyValidToken(t *testing.T) {
	env := newLegacyTestEnv(t, legacyTestSecret)
	env.registerFleet(t)
	issued := env.issueToken(t, "vaos-fleet", "fingerprint-1")
	token := issued["token"].(string)

	status, body, raw := env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret, map[string]string{
		"agent_id": "vaos-fleet", "token": token, "intent_hash": "fingerprint-1",
	})
	if status != http.StatusOK || body["verified"] != true {
		t.Fatalf("verify: %d %s", status, raw)
	}
	if body["agent_id"] != "vaos-fleet" || body["token_id"] != issued["token_id"] ||
		body["intent_hash"] != "fingerprint-1" || body["ttl_seconds"] != float64(60) ||
		body["audit_id"] == nil || body["issued_at"] == nil || body["expires_at"] == nil {
		t.Fatalf("verify body: %s", raw)
	}
	if strings.Contains(raw, token) {
		t.Fatal("verify response echoed the token")
	}
}

func TestLegacyVerifyRefusals(t *testing.T) {
	env := newLegacyTestEnv(t, legacyTestSecret)
	env.registerFleet(t)
	issued := env.issueToken(t, "vaos-fleet", "fingerprint-1")
	token := issued["token"].(string)

	verify := func(agentID, tok, hash string) (int, map[string]interface{}, string) {
		return env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret, map[string]string{
			"agent_id": agentID, "token": tok, "intent_hash": hash,
		})
	}

	// Wrong fingerprint.
	if status, body, raw := verify("vaos-fleet", token, "other-fingerprint"); status != http.StatusForbidden || body["code"] != "fingerprint_mismatch" {
		t.Fatalf("wrong fingerprint: %d %s", status, raw)
	}
	// Unknown / unregistered agent.
	if status, body, raw := verify("never-registered", token, "fingerprint-1"); status != http.StatusNotFound || body["code"] != "agent_not_found" {
		t.Fatalf("unknown agent: %d %s", status, raw)
	}
	// Registered agent, but not the one the token was issued to.
	if status, body, raw := verify("bootstrap-agent", token, "fingerprint-1"); status != http.StatusForbidden || body["code"] != "agent_mismatch" {
		t.Fatalf("agent mismatch: %d %s", status, raw)
	}
	// Tampered signature: flip the first signature character.
	parts := strings.Split(token, ".")
	flipped := "A"
	if strings.HasPrefix(parts[2], "A") {
		flipped = "B"
	}
	tampered := parts[0] + "." + parts[1] + "." + flipped + parts[2][1:]
	status, body, raw := verify("vaos-fleet", tampered, "fingerprint-1")
	if status != http.StatusUnauthorized || body["code"] != "invalid_signature" {
		t.Fatalf("tampered: %d %s", status, raw)
	}
	if strings.Contains(raw, tampered) || strings.Contains(raw, token) {
		t.Fatal("refusal echoed the token")
	}
	// Garbage token.
	if status, body, _ := verify("vaos-fleet", "not-a-jwt", "fingerprint-1"); status != http.StatusUnauthorized || body["code"] != "invalid_token" {
		t.Fatalf("garbage: %d %v", status, body)
	}
	// Revoked token.
	if err := env.registry.RevokeToken(issued["token_id"].(string), time.Now().UTC()); err != nil {
		t.Fatal(err)
	}
	if status, body, raw := verify("vaos-fleet", token, "fingerprint-1"); status != http.StatusUnauthorized || body["code"] != "token_revoked" {
		t.Fatalf("revoked: %d %s", status, raw)
	}
	// Missing fields and unknown fields fail closed.
	if status, body, _ := env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret,
		map[string]string{"agent_id": "vaos-fleet"}); status != http.StatusBadRequest || body["code"] != "invalid_request" {
		t.Fatalf("missing fields: %d %v", status, body)
	}
	if status, body, _ := env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret,
		map[string]string{"agent_id": "vaos-fleet", "token": token, "intent_hash": "fingerprint-1", "admin": "true"}); status != http.StatusBadRequest || body["code"] != "invalid_json" {
		t.Fatalf("unknown field: %d %v", status, body)
	}
}

func TestLegacyVerifyExpiredAndWrongTTL(t *testing.T) {
	env := newLegacyTestEnv(t, legacyTestSecret)
	env.registerFleet(t)

	// Crafted with the test signing key so the real verifier —
	// not a clock seam — produces the refusal. The issuer's
	// clock is deliberately not injectable from outside.
	craft := func(iat time.Time, ttl time.Duration, id string) string {
		claims := kjwt.Claims{
			AgentID: "vaos-fleet", IntentFingerprint: "fingerprint-1",
			RegisteredClaims: gjwt.RegisteredClaims{
				ID: id, Subject: "vaos-fleet",
				IssuedAt:  gjwt.NewNumericDate(iat),
				NotBefore: gjwt.NewNumericDate(iat),
				ExpiresAt: gjwt.NewNumericDate(iat.Add(ttl)),
			},
		}
		signed, err := gjwt.NewWithClaims(gjwt.SigningMethodHS256, claims).SignedString(legacyTestSigningKey)
		if err != nil {
			t.Fatal(err)
		}
		return signed
	}
	now := time.Now().UTC().Truncate(time.Second)

	expired := craft(now.Add(-2*time.Minute), 60*time.Second, "expired-1")
	status, body, raw := env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret, map[string]string{
		"agent_id": "vaos-fleet", "token": expired, "intent_hash": "fingerprint-1",
	})
	if status != http.StatusUnauthorized || body["code"] != "token_expired" {
		t.Fatalf("expired: %d %s", status, raw)
	}

	// A live token with anything but exactly 60 seconds.
	long := craft(now, 5*time.Minute, "long-1")
	status, body, raw = env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret, map[string]string{
		"agent_id": "vaos-fleet", "token": long, "intent_hash": "fingerprint-1",
	})
	if status != http.StatusUnauthorized || body["code"] != "invalid_ttl" {
		t.Fatalf("wrong ttl: %d %s", status, raw)
	}

	// Correctly signed and shaped, but never issued by the registry.
	unissued := craft(now, 60*time.Second, "never-issued-1")
	status, body, raw = env.do(t, http.MethodPost, "/api/token/verify", legacyTestSecret, map[string]string{
		"agent_id": "vaos-fleet", "token": unissued, "intent_hash": "fingerprint-1",
	})
	if status != http.StatusUnauthorized || body["code"] != "invalid_token" {
		t.Fatalf("unissued: %d %s", status, raw)
	}
}

func TestLegacyRegistrationIdempotencyAndConflict(t *testing.T) {
	env := newLegacyTestEnv(t, legacyTestSecret)
	payload := map[string]interface{}{
		"agent_id": "vaos-fleet", "name": "VAOS Fleet",
		"metadata": map[string]string{"system": "fleet"},
	}
	status, body, raw := env.do(t, http.MethodPost, "/api/agents", legacyTestSecret, payload)
	if status != http.StatusCreated || body["created"] != true || body["audit_id"] == nil {
		t.Fatalf("create: %d %s", status, raw)
	}
	agent := body["agent"].(map[string]interface{})
	if agent["state"] != "IDLE" || agent["reputation_score"] != float64(0) {
		t.Fatalf("kernel-assigned fields: %s", raw)
	}

	// Same attributes again: idempotent 200, not created.
	status, body, raw = env.do(t, http.MethodPost, "/api/agents", legacyTestSecret, payload)
	if status != http.StatusOK || body["created"] != false || body["registered"] != true {
		t.Fatalf("idempotent: %d %s", status, raw)
	}
	// Empty collections spelled out still compare equal.
	status, body, _ = env.do(t, http.MethodPost, "/api/agents", legacyTestSecret, map[string]interface{}{
		"agent_id": "vaos-fleet", "name": "VAOS Fleet", "roles": []interface{}{},
		"capabilities": []interface{}{}, "metadata": map[string]string{"system": "fleet"},
	})
	if status != http.StatusOK || body["created"] != false {
		t.Fatalf("idempotent empty collections: %d %v", status, body)
	}

	// Different attributes: conflict, original untouched.
	status, body, raw = env.do(t, http.MethodPost, "/api/agents", legacyTestSecret, map[string]interface{}{
		"agent_id": "vaos-fleet", "name": "Impostor",
	})
	if status != http.StatusConflict || body["code"] != "agent_conflict" {
		t.Fatalf("conflict: %d %s", status, raw)
	}
	if stored, _ := env.registry.GetAgent("vaos-fleet"); stored.Name != "VAOS Fleet" {
		t.Fatalf("conflict rewrote agent: %+v", stored)
	}
	// Bootstrap identities get the same protection.
	if status, body, _ := env.do(t, http.MethodPost, "/api/agents", legacyTestSecret, map[string]interface{}{
		"agent_id": "bootstrap-agent", "name": "Impostor",
	}); status != http.StatusConflict || body["code"] != "agent_conflict" {
		t.Fatalf("bootstrap conflict: %d %v", status, body)
	}

	// Invalid id, missing name, and caller-set reputation refuse.
	for name, bad := range map[string]map[string]interface{}{
		"bad id":       {"agent_id": "has space", "name": "X"},
		"missing name": {"agent_id": "x-1"},
		"reputation":   {"agent_id": "x-2", "name": "X", "reputation_score": 1},
		"state":        {"agent_id": "x-3", "name": "X", "state": 2},
	} {
		if status, _, _ := env.do(t, http.MethodPost, "/api/agents", legacyTestSecret, bad); status != http.StatusBadRequest {
			t.Fatalf("%s: %d", name, status)
		}
	}
	// Token for a never-registered agent still 404s.
	if status, body, _ := env.do(t, http.MethodPost, "/api/token", legacyTestSecret, map[string]string{
		"agent_id": "never-registered", "intent_hash": "fingerprint-1",
	}); status != http.StatusNotFound || body["code"] != "agent_not_found" {
		t.Fatalf("token unknown agent: %d %v", status, body)
	}
}

func TestLegacyNewRoutesRequireConfiguredBearer(t *testing.T) {
	env := newLegacyTestEnv(t, legacyTestSecret)
	env.registerFleet(t)
	issued := env.issueToken(t, "vaos-fleet", "fingerprint-1")
	verifyBody := map[string]string{
		"agent_id": "vaos-fleet", "token": issued["token"].(string), "intent_hash": "fingerprint-1",
	}
	registerBody := map[string]interface{}{"agent_id": "other", "name": "Other"}

	for _, bearer := range []string{"", "wrong-bearer"} {
		if status, body, _ := env.do(t, http.MethodPost, "/api/token/verify", bearer, verifyBody); status != http.StatusUnauthorized || body["code"] != "unauthorized" {
			t.Fatalf("verify bearer %q: %d %v", bearer, status, body)
		}
		if status, body, _ := env.do(t, http.MethodPost, "/api/agents", bearer, registerBody); status != http.StatusUnauthorized || body["code"] != "unauthorized" {
			t.Fatalf("register bearer %q: %d %v", bearer, status, body)
		}
	}
	if _, err := env.registry.GetAgent("other"); err == nil {
		t.Fatal("unauthenticated registration landed")
	}

	// Unset secret: the new routes fail closed even though the
	// legacy dev mode still serves the pre-existing ones.
	dev := newLegacyTestEnv(t, "")
	if status, body, _ := dev.do(t, http.MethodPost, "/api/token/verify", "", verifyBody); status != http.StatusServiceUnavailable || body["code"] != "api_secret_not_configured" {
		t.Fatalf("dev verify: %d %v", status, body)
	}
	if status, body, _ := dev.do(t, http.MethodPost, "/api/agents", "", registerBody); status != http.StatusServiceUnavailable || body["code"] != "api_secret_not_configured" {
		t.Fatalf("dev register: %d %v", status, body)
	}
	if status, _, _ := dev.do(t, http.MethodGet, "/api/agents", "", nil); status != http.StatusOK {
		t.Fatalf("dev list (pre-existing behavior): %d", status)
	}

	// Method discipline.
	if status, body, _ := env.do(t, http.MethodGet, "/api/token/verify", legacyTestSecret, nil); status != http.StatusMethodNotAllowed || body["code"] != "method_not_allowed" {
		t.Fatalf("verify GET: %d %v", status, body)
	}
	if status, _, _ := env.do(t, http.MethodDelete, "/api/agents", legacyTestSecret, nil); status != http.StatusMethodNotAllowed {
		t.Fatalf("agents DELETE: %d", status)
	}
	if status, _, _ := env.do(t, http.MethodGet, "/api/agents", legacyTestSecret, nil); status != http.StatusOK {
		t.Fatalf("agents GET: %d", status)
	}
}
