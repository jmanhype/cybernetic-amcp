package main

import (
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"reflect"
	"strings"
	"sync"

	gjwt "github.com/golang-jwt/jwt/v5"

	"vaos-kernel/internal/audit"
	kjwt "vaos-kernel/internal/jwt"
	"vaos-kernel/internal/nhi"
	"vaos-kernel/internal/signing"
	"vaos-kernel/pkg/models"
)

// legacyAPI is the pre-agentic-JWT HTTP surface: 60-second
// HS256 intent tokens (internal/jwt), their verification, and
// the agent registry those tokens require.
//
// Authority model: there is exactly one HTTP credential in this
// kernel, VAOS_API_SECRET. Whoever holds it can already list
// agents, issue intent tokens for any registered agent, and
// confirm audit entries, so it is operator authority in fact;
// agent registration behind the same secret grants no new
// class of power, and inventing a second admin secret would
// not separate any real holder. What is NOT inherited is the
// legacy dev mode: when VAOS_API_SECRET is unset the older
// routes serve unauthenticated, but verification and
// registration fail closed with 503. Registration also cannot
// replace an existing agent: identical attributes are
// idempotent, different attributes conflict, so a caller can
// never rewrite a bootstrap or peer identity.
type legacyAPI struct {
	registry *nhi.Registry
	issuer   *kjwt.Issuer
	ledger   audit.Recorder
	signer   *signing.Signer
	onSigned func(entryID, sig string)

	// registerMu serializes registration so the audit entry
	// for a new agent is recorded before the agent exists,
	// and a failed audit leaves no unaudited identity behind.
	registerMu sync.Mutex
}

const legacyMaxBodyBytes = 32 * 1024

func writeJSONErrorCode(w http.ResponseWriter, status int, code, message string) {
	writeJSON(w, status, map[string]string{"error": message, "code": code})
}

// requireConfiguredBearer is requireBearer without the dev-mode
// escape: an unset secret refuses every request.
func requireConfiguredBearer(secret string, next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if secret == "" {
			writeJSONErrorCode(w, http.StatusServiceUnavailable,
				"api_secret_not_configured", "VAOS_API_SECRET is not configured")
			return
		}
		auth := r.Header.Get("Authorization")
		token := strings.TrimPrefix(auth, "Bearer ")
		if !strings.HasPrefix(auth, "Bearer ") ||
			subtle.ConstantTimeCompare([]byte(token), []byte(secret)) != 1 {
			writeJSONErrorCode(w, http.StatusUnauthorized, "unauthorized", "unauthorized")
			return
		}
		next(w, r)
	}
}

// mountLegacy wires the legacy token/agent routes. requireAuth
// is the kernel's original middleware (dev-tolerant) and keeps
// guarding the pre-existing routes unchanged; the new routes
// use requireConfiguredBearer.
func mountLegacy(mux *http.ServeMux, api *legacyAPI, apiSecret string,
	requireAuth func(http.HandlerFunc) http.HandlerFunc) {
	mux.HandleFunc("/api/token", requireAuth(api.handleToken))
	mux.HandleFunc("/api/token/verify", requireConfiguredBearer(apiSecret, api.handleVerifyToken))
	mux.HandleFunc("/api/agents", func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			requireAuth(api.handleListAgents)(w, r)
		case http.MethodPost:
			requireConfiguredBearer(apiSecret, api.handleRegisterAgent)(w, r)
		default:
			writeJSONErrorCode(w, http.StatusMethodNotAllowed, "method_not_allowed", "method not allowed")
		}
	})
}

// decodeStrictJSON reads one JSON object, bounded, refusing
// unknown fields and trailing data. New routes only; the
// pre-existing routes keep their tolerant decoding.
func decodeStrictJSON(w http.ResponseWriter, r *http.Request, dst interface{}) bool {
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, legacyMaxBodyBytes))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(dst); err != nil {
		writeJSONErrorCode(w, http.StatusBadRequest, "invalid_json", "invalid JSON body")
		return false
	}
	if err := decoder.Decode(&struct{}{}); !errors.Is(err, io.EOF) {
		writeJSONErrorCode(w, http.StatusBadRequest, "invalid_json", "invalid JSON body")
		return false
	}
	return true
}

func (a *legacyAPI) signAudit(entry models.AuditEntry) string {
	if a.signer == nil {
		return ""
	}
	sig := a.signer.Sign([]byte(entry.Attestation))
	if a.onSigned != nil {
		a.onSigned(entry.ID, sig)
	}
	return sig
}

func (a *legacyAPI) handleListAgents(w http.ResponseWriter, r *http.Request) {
	agents := a.registry.ListAll()
	writeJSON(w, http.StatusOK, map[string]interface{}{"agents": agents})
}

// handleToken is the pre-existing POST /api/token, unchanged
// except that the issuance audit entry it always recorded is
// now returned (audit_id / audit_attestation / audit_signature)
// instead of discarded.
func (a *legacyAPI) handleToken(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		writeJSONErrorCode(w, http.StatusMethodNotAllowed, "method_not_allowed", "method not allowed")
		return
	}
	var req struct {
		AgentID    string `json:"agent_id"`
		IntentHash string `json:"intent_hash"`
		ActionType string `json:"action_type"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSONErrorCode(w, http.StatusBadRequest, "invalid_json", "invalid JSON body")
		return
	}
	if req.AgentID == "" || req.IntentHash == "" {
		writeJSONErrorCode(w, http.StatusBadRequest, "invalid_request", "agent_id and intent_hash are required")
		return
	}
	if _, err := a.registry.GetAgent(req.AgentID); err != nil {
		writeJSONErrorCode(w, http.StatusNotFound, "agent_not_found", "agent not found")
		return
	}
	token, record, err := a.issuer.Issue(req.AgentID, req.IntentHash)
	if err != nil {
		_, _ = a.ledger.Record(models.AuditEntry{
			AgentID:           req.AgentID,
			Component:         "kernel.http",
			Action:            "token_request_failed",
			Status:            "error",
			IntentFingerprint: req.IntentHash,
			Details:           map[string]string{"error": err.Error()},
		})
		writeJSONErrorCode(w, http.StatusInternalServerError, "token_issue_failed", err.Error())
		return
	}

	// Record successful token issuance to audit ledger
	entry, err := a.ledger.Record(models.AuditEntry{
		AgentID:           req.AgentID,
		Component:         "kernel.http",
		Action:            "token_issued",
		Status:            "success",
		IntentFingerprint: req.IntentHash,
		Details: map[string]string{
			"token_id":    record.TokenID,
			"action_type": req.ActionType,
			"ttl":         "60s",
		},
	})
	if err != nil {
		writeJSONErrorCode(w, http.StatusInternalServerError, "audit_record_failed", "record token audit: "+err.Error())
		return
	}

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"token":             token,
		"token_id":          record.TokenID,
		"agent_id":          record.AgentID,
		"expires_at":        record.ExpiresAt,
		"ttl_seconds":       60,
		"audit_id":          entry.ID,
		"audit_attestation": entry.Attestation,
		"audit_signature":   a.signAudit(entry),
	})
}

// handleVerifyToken exposes Issuer.Verify/2 exactly as it is:
// HS256-only signature, lifetime of exactly 60 seconds,
// registry token record and fingerprint bindings, revoked
// tokens refused. Verify also marks the token used; like the
// in-process verifier, this route does not refuse a second
// verification inside the 60 seconds (recorded, not silently
// changed here). The token itself is never echoed, logged, or
// written to the audit ledger — only its id, on success.
func (a *legacyAPI) handleVerifyToken(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeJSONErrorCode(w, http.StatusMethodNotAllowed, "method_not_allowed", "method not allowed")
		return
	}
	var req struct {
		AgentID    string `json:"agent_id"`
		Token      string `json:"token"`
		IntentHash string `json:"intent_hash"`
	}
	if !decodeStrictJSON(w, r, &req) {
		return
	}
	if req.AgentID == "" || req.Token == "" || req.IntentHash == "" ||
		len(req.AgentID) > 128 || len(req.Token) > 8192 || len(req.IntentHash) > 512 {
		writeJSONErrorCode(w, http.StatusBadRequest, "invalid_request",
			"agent_id, token, and intent_hash are required")
		return
	}

	refuse := func(status int, code, message string) {
		// Best-effort failure audit: the refusal stands
		// either way, so a ledger failure cannot weaken it.
		_, _ = a.ledger.Record(models.AuditEntry{
			AgentID:           req.AgentID,
			Component:         "kernel.http",
			Action:            "token_verification_failed",
			Status:            "error",
			IntentFingerprint: req.IntentHash,
			Details:           map[string]string{"code": code},
		})
		writeJSONErrorCode(w, status, code, message)
	}

	if _, err := a.registry.GetAgent(req.AgentID); err != nil {
		refuse(http.StatusNotFound, "agent_not_found", "agent not found")
		return
	}
	claims, err := a.issuer.Verify(req.Token, req.IntentHash)
	if err != nil {
		status, code, message := classifyVerifyError(err)
		refuse(status, code, message)
		return
	}
	if claims.AgentID != req.AgentID {
		refuse(http.StatusForbidden, "agent_mismatch", "token was not issued to agent_id")
		return
	}

	entry, err := a.ledger.Record(models.AuditEntry{
		AgentID:           req.AgentID,
		Component:         "kernel.http",
		Action:            "token_verified",
		Status:            "success",
		IntentFingerprint: req.IntentHash,
		Details:           map[string]string{"token_id": claims.ID},
	})
	if err != nil {
		// An unaudited verification is not reported as one.
		writeJSONErrorCode(w, http.StatusInternalServerError, "audit_record_failed", "record verification audit failed")
		return
	}

	writeJSON(w, http.StatusOK, map[string]interface{}{
		"verified":          true,
		"agent_id":          claims.AgentID,
		"token_id":          claims.ID,
		"intent_hash":       claims.IntentFingerprint,
		"issued_at":         claims.IssuedAt.Time,
		"expires_at":        claims.ExpiresAt.Time,
		"ttl_seconds":       60,
		"audit_id":          entry.ID,
		"audit_attestation": entry.Attestation,
		"audit_signature":   a.signAudit(entry),
	})
}

// classifyVerifyError maps Issuer.Verify's errors to stable
// wire codes without returning parser internals or the token.
// The plain-string cases are internal/jwt's own messages.
func classifyVerifyError(err error) (int, string, string) {
	switch {
	case errors.Is(err, gjwt.ErrTokenExpired):
		return http.StatusUnauthorized, "token_expired", "token expired"
	case errors.Is(err, gjwt.ErrTokenNotValidYet):
		return http.StatusUnauthorized, "token_not_yet_valid", "token not yet valid"
	case errors.Is(err, gjwt.ErrTokenSignatureInvalid):
		return http.StatusUnauthorized, "invalid_signature", "invalid token signature"
	case strings.Contains(err.Error(), "fingerprint mismatch"):
		return http.StatusForbidden, "fingerprint_mismatch", "intent fingerprint mismatch"
	case strings.Contains(err.Error(), "token revoked"):
		return http.StatusUnauthorized, "token_revoked", "token revoked"
	case strings.Contains(err.Error(), "ttl must be exactly 60 seconds"):
		return http.StatusUnauthorized, "invalid_ttl", "token ttl must be exactly 60 seconds"
	default:
		// Malformed, wrong algorithm, missing claims, or a
		// token id the registry never issued.
		return http.StatusUnauthorized, "invalid_token", "invalid token"
	}
}

type registerAgentRequest struct {
	AgentID      string              `json:"agent_id"`
	Name         string              `json:"name"`
	Persona      string              `json:"persona"`
	Roles        []models.Role       `json:"roles"`
	Capabilities []models.Capability `json:"capabilities"`
	Metadata     map[string]string   `json:"metadata"`
}

func validAgentID(id string) bool {
	if id == "" || len(id) > 128 {
		return false
	}
	for _, c := range id {
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9':
		case c == '.' || c == '_' || c == ':' || c == '-':
		default:
			return false
		}
	}
	return true
}

func validCapabilities(caps []models.Capability, max int) bool {
	if len(caps) > max {
		return false
	}
	for _, c := range caps {
		if strings.TrimSpace(c.Name) == "" || len(c.Name) > 128 || len(c.Description) > 512 {
			return false
		}
	}
	return true
}

func (req *registerAgentRequest) valid() bool {
	if !validAgentID(req.AgentID) || strings.TrimSpace(req.Name) == "" ||
		len(req.Name) > 256 || len(req.Persona) > 1024 ||
		len(req.Roles) > 32 || len(req.Metadata) > 32 ||
		!validCapabilities(req.Capabilities, 64) {
		return false
	}
	for _, role := range req.Roles {
		if strings.TrimSpace(role.Name) == "" || len(role.Name) > 128 ||
			len(role.Description) > 512 || !validCapabilities(role.Capabilities, 64) {
			return false
		}
	}
	for k, v := range req.Metadata {
		if k == "" || len(k) > 64 || len(v) > 512 {
			return false
		}
	}
	return true
}

// normalizedAgent is the registrable identity: kernel-assigned
// state and reputation are not caller input, and nil/empty
// collections compare equal so idempotency does not depend on
// JSON spelling. Slice order is part of the attributes.
func normalizedAgent(agent models.Agent) models.Agent {
	if agent.Roles == nil {
		agent.Roles = []models.Role{}
	}
	for i := range agent.Roles {
		if agent.Roles[i].Capabilities == nil {
			agent.Roles[i].Capabilities = []models.Capability{}
		}
	}
	if agent.Capabilities == nil {
		agent.Capabilities = []models.Capability{}
	}
	if agent.Metadata == nil {
		agent.Metadata = map[string]string{}
	}
	return agent
}

func sameRegistrableAttrs(a, b models.Agent) bool {
	a, b = normalizedAgent(a), normalizedAgent(b)
	return a.ID == b.ID && a.Name == b.Name && a.Persona == b.Persona &&
		reflect.DeepEqual(a.Roles, b.Roles) &&
		reflect.DeepEqual(a.Capabilities, b.Capabilities) &&
		reflect.DeepEqual(a.Metadata, b.Metadata)
}

func agentResponse(agent models.Agent) map[string]interface{} {
	agent = normalizedAgent(agent)
	return map[string]interface{}{
		"agent_id":         agent.ID,
		"name":             agent.Name,
		"persona":          agent.Persona,
		"state":            agent.State.String(),
		"roles":            agent.Roles,
		"capabilities":     agent.Capabilities,
		"reputation_score": agent.ReputationScore,
		"metadata":         agent.Metadata,
	}
}

// handleRegisterAgent is POST /api/agents. Roles and
// capabilities in the legacy registry are descriptive — no
// code path authorizes on them — and are stored as declared;
// state (IDLE) and reputation (0) are kernel-assigned and
// refused as input via strict decoding. The registry is the
// kernel's in-memory one, so registrations do not survive a
// kernel restart; idempotent re-registration is the recovery.
func (a *legacyAPI) handleRegisterAgent(w http.ResponseWriter, r *http.Request) {
	var req registerAgentRequest
	if !decodeStrictJSON(w, r, &req) {
		return
	}
	if !req.valid() {
		writeJSONErrorCode(w, http.StatusBadRequest, "invalid_request",
			"agent_id ([A-Za-z0-9._:-], max 128) and name are required; attribute limits apply")
		return
	}
	desired := normalizedAgent(models.Agent{
		ID:           req.AgentID,
		Name:         req.Name,
		Persona:      req.Persona,
		State:        models.AgentStateIdle,
		Roles:        req.Roles,
		Capabilities: req.Capabilities,
		Metadata:     req.Metadata,
	})

	a.registerMu.Lock()
	defer a.registerMu.Unlock()

	if existing, err := a.registry.GetAgent(desired.ID); err == nil {
		if sameRegistrableAttrs(existing, desired) {
			writeJSON(w, http.StatusOK, map[string]interface{}{
				"registered": true,
				"created":    false,
				"agent_id":   existing.ID,
				"agent":      agentResponse(existing),
			})
			return
		}
		_, _ = a.ledger.Record(models.AuditEntry{
			AgentID:   desired.ID,
			Component: "kernel.http",
			Action:    "agent_registration_conflict",
			Status:    "error",
		})
		writeJSONErrorCode(w, http.StatusConflict, "agent_conflict",
			"agent_id is already registered with different attributes")
		return
	}

	entry, err := a.ledger.Record(models.AuditEntry{
		AgentID:   desired.ID,
		Component: "kernel.http",
		Action:    "agent_registered",
		Status:    "success",
		Details:   map[string]string{"name": desired.Name},
	})
	if err != nil {
		writeJSONErrorCode(w, http.StatusInternalServerError, "audit_record_failed", "record registration audit failed")
		return
	}
	if err := a.registry.RegisterAgent(desired); err != nil {
		writeJSONErrorCode(w, http.StatusInternalServerError, "registration_failed", "agent registration failed")
		return
	}

	writeJSON(w, http.StatusCreated, map[string]interface{}{
		"registered":        true,
		"created":           true,
		"agent_id":          desired.ID,
		"agent":             agentResponse(desired),
		"audit_id":          entry.ID,
		"audit_attestation": entry.Attestation,
		"audit_signature":   a.signAudit(entry),
	})
}
