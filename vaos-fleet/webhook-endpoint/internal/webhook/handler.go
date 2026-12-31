package webhook

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
)

// Allowed event/action routing. The ratified fleet spec §3.1 names
// opened/edited/reopened for both events; pull_request
// review_requested is added at the doorbell per the product brief.
// That is a widening of the event road, so it enters in observe like
// everything else and the fleet's own gate/assessment still decides —
// the fleet workflow triggers do not include it today, and adopting it
// fleet-side is an owner ruling, not something this endpoint can do.
var allowedActions = map[string]map[string]bool{
	"issues":       {"opened": true, "edited": true, "reopened": true},
	"pull_request": {"opened": true, "edited": true, "reopened": true, "review_requested": true},
}

// Config configures a Handler. Secret, Owner, Repos, Store and Sink are
// required; an empty repo allowlist is refused rather than treated as
// "all repos" (fail closed, spec §4.1 case 2).
type Config struct {
	Secret []byte   // GitHub App webhook secret; never logged
	Owner  string   // sole originating sender, canonical GitHub login (E4)
	Repos  []string // fleet repos, "owner/name"
	Store  DedupeStore
	Sink   Sink
	Stop   StopChecker // nil = no mirror configured (fleet still re-checks)

	// TimestampWindow bounds |now - updated_at|. GitHub signs the body
	// but sends no signed timestamp header, so the window is checked
	// against updated_at inside the signed payload — never against an
	// unsigned header an attacker could refresh. Default 15m. A manual
	// redelivery of an old event therefore lands as stale_timestamp;
	// the fleet's cron backstop is the recovery road for old items.
	TimestampWindow time.Duration
	MaxBodyBytes    int64            // default 5 MiB
	Audit           io.Writer        // structured JSON lines; default io.Discard
	Now             func() time.Time // default time.Now (tests inject)
}

// Handler serves POST /webhook and GET /healthz.
type Handler struct {
	cfg   Config
	repos map[string]bool
	// mu serialises check-then-record so transport dedupe is atomic in
	// one instance. Multi-instance deployments need a DedupeStore with
	// conditional writes instead; the fleet SeenSet is the backstop
	// either way.
	mu sync.Mutex
}

// NewHandler validates cfg and returns a Handler.
func NewHandler(cfg Config) (*Handler, error) {
	switch {
	case len(cfg.Secret) == 0:
		return nil, errors.New("webhook secret is required")
	case cfg.Owner == "":
		return nil, errors.New("owner login is required (sole originating sender)")
	case len(cfg.Repos) == 0:
		return nil, errors.New("repo allowlist is required (empty is not 'all')")
	case cfg.Store == nil || cfg.Sink == nil:
		return nil, errors.New("dedupe store and sink are required")
	}
	if cfg.TimestampWindow <= 0 {
		cfg.TimestampWindow = 15 * time.Minute
	}
	if cfg.MaxBodyBytes <= 0 {
		cfg.MaxBodyBytes = 5 << 20
	}
	if cfg.Audit == nil {
		cfg.Audit = io.Discard
	}
	if cfg.Now == nil {
		cfg.Now = time.Now
	}
	if cfg.Stop == nil {
		cfg.Stop = StaticStop{}
	}
	repos := map[string]bool{}
	for _, r := range cfg.Repos {
		repos[r] = true
	}
	return &Handler{cfg: cfg, repos: repos}, nil
}

// Routes returns the HTTP mux: POST /webhook, GET /healthz.
func (h *Handler) Routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /webhook", h.Webhook)
	mux.HandleFunc("GET /healthz", h.Health)
	return mux
}

// Health reports liveness and mode only — no config, no secrets.
func (h *Handler) Health(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"status": "ok", "service": "vaos-fleet-webhook",
		"schema": Schema, "accept_mode": Observe,
	})
}

// VerifySignature checks X-Hub-Signature-256 ("sha256=<hex>") as
// HMAC-SHA256 over the raw body, in constant time.
func VerifySignature(secret, body []byte, header string) bool {
	hexSig, ok := strings.CutPrefix(header, "sha256=")
	if !ok {
		return false
	}
	got, err := hex.DecodeString(hexSig)
	if err != nil {
		return false
	}
	mac := hmac.New(sha256.New, secret)
	mac.Write(body)
	return hmac.Equal(got, mac.Sum(nil))
}

type payload struct {
	Action     string `json:"action"`
	Issue      *obj   `json:"issue"`
	PullReq    *obj   `json:"pull_request"`
	Repository *struct {
		ID       int64  `json:"id"`
		FullName string `json:"full_name"`
	} `json:"repository"`
	Installation *struct {
		ID      int64 `json:"id"`
		Account *struct {
			Login string `json:"login"`
			Type  string `json:"type"`
		} `json:"account"`
	} `json:"installation"`
	Sender *struct {
		Login string `json:"login"`
		Type  string `json:"type"`
	} `json:"sender"`
}

type obj struct {
	Number    int64  `json:"number"`
	UpdatedAt string `json:"updated_at"`
}

// Webhook processes one GitHub delivery. Order mirrors the fleet gate
// (Intake.decide/2: stop, self-originated, sender, repo, seen) behind
// transport checks (signature, shape, timestamp, replay). Handled
// outcomes — including filtered and duplicate — return 200 so GitHub
// does not retry a decision; unavailable returns 503 so it does.
func (h *Handler) Webhook(w http.ResponseWriter, r *http.Request) {
	h.mu.Lock()
	defer h.mu.Unlock()

	now := h.cfg.Now().UTC()
	deliveryID := r.Header.Get("X-GitHub-Delivery")
	event := r.Header.Get("X-GitHub-Event")

	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, h.cfg.MaxBodyBytes))
	if err != nil {
		h.audit(now, "webhook_rejected", Handoff{DeliveryID: deliveryID, EventType: event}, "body_too_large_or_unreadable")
		writeJSON(w, http.StatusRequestEntityTooLarge, map[string]any{"error": "body too large or unreadable"})
		return
	}
	if !VerifySignature(h.cfg.Secret, body, r.Header.Get("X-Hub-Signature-256")) {
		h.audit(now, "webhook_rejected", Handoff{DeliveryID: deliveryID, EventType: event}, "bad_signature")
		writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "bad signature"})
		return
	}
	if deliveryID == "" {
		h.audit(now, "webhook_rejected", Handoff{EventType: event}, "missing_delivery_id")
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "missing X-GitHub-Delivery"})
		return
	}
	var p payload
	if err := json.Unmarshal(body, &p); err != nil {
		h.audit(now, "webhook_rejected", Handoff{DeliveryID: deliveryID, EventType: event}, "malformed_json")
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "malformed JSON"})
		return
	}
	if event == "ping" {
		h.audit(now, "webhook_ping", h.base(now, deliveryID, event, &p), "")
		writeJSON(w, http.StatusOK, map[string]any{"status": "pong"})
		return
	}

	out := h.base(now, deliveryID, event, &p)

	actions, known := allowedActions[event]
	if !known {
		h.terminal(w, now, out, DispositionIgnoredFiltered, ReasonOutOfScopeEvent, true)
		return
	}
	if !actions[p.Action] {
		h.terminal(w, now, out, DispositionIgnoredFiltered, ReasonOutOfScopeAction, true)
		return
	}

	source := p.Issue
	itemPrefix := "issue"
	if event == "pull_request" {
		source, itemPrefix = p.PullReq, "pr"
	}
	// updated_at is required, not synthesised. The fleet's fallback
	// version is SHA-256 over Erlang term_to_binary of the item's
	// salient fields (SeenSet.version/1); a Go reimplementation would
	// risk a silently different identity, which is worse than refusing.
	// GitHub issue/PR objects carry updated_at; without it this is a
	// malformed event, and the backstop remains the recovery road.
	if source == nil || source.Number <= 0 || out.Repo == "" || source.UpdatedAt == "" {
		h.audit(now, "webhook_rejected", out, "malformed_event")
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "malformed event"})
		return
	}
	updatedAt, err := time.Parse(time.RFC3339, source.UpdatedAt)
	if err != nil {
		h.audit(now, "webhook_rejected", out, "malformed_event")
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "malformed updated_at"})
		return
	}
	out.Number = source.Number
	out.Version = source.UpdatedAt
	out.ItemID = fmt.Sprintf("%s-%d", itemPrefix, source.Number)
	out.TriggerID = fmt.Sprintf("fleet:v1:%s:%s:%d:%s", out.Repo, event, source.Number, source.UpdatedAt)

	if d := now.Sub(updatedAt); d > h.cfg.TimestampWindow || d < -h.cfg.TimestampWindow {
		h.terminal(w, now, out, DispositionIgnoredFiltered, ReasonStaleTimestamp, true)
		return
	}
	if seen, err := h.cfg.Store.SeenDelivery(deliveryID); err != nil {
		h.unavailable(w, now, out, ReasonDedupeUnavailable)
		return
	} else if seen {
		h.terminal(w, now, out, DispositionDuplicate, ReasonReplayDelivery, false)
		return
	}
	if stopped, err := h.cfg.Stop.Stopped(); err != nil {
		h.unavailable(w, now, out, ReasonStopStateUnknown) // fail closed
		return
	} else if stopped {
		h.terminal(w, now, out, DispositionIgnoredFiltered, ReasonGlobalStop, true)
		return
	}
	if reason := h.senderLock(&p); reason != "" {
		h.terminal(w, now, out, DispositionIgnoredFiltered, reason, true)
		return
	}
	if !h.repos[out.Repo] {
		h.terminal(w, now, out, DispositionIgnoredFiltered, ReasonRepoNotInFleet, true)
		return
	}
	if seen, err := h.cfg.Store.SeenTrigger(out.TriggerID); err != nil {
		h.unavailable(w, now, out, ReasonDedupeUnavailable)
		return
	} else if seen {
		h.terminal(w, now, out, DispositionDuplicate, ReasonTriggerRecorded, true)
		return
	}

	out.Candidacy = true
	out.FleetAssessmentRequired = true
	out.GitHubEvent = json.RawMessage(body)
	h.deliver(w, now, out, true)
}

// senderLock enforces E4/E5: the configured owner is the sole
// originating sender; bots and senderless events are never candidates.
// Exact login match, like the fleet sender lock.
func (h *Handler) senderLock(p *payload) string {
	switch {
	case p.Sender == nil || p.Sender.Login == "":
		return ReasonSenderless
	case p.Sender.Login == "github-actions[bot]" && p.Sender.Type == "Bot":
		return ReasonSelfOriginated
	case p.Sender.Type == "Bot" || strings.HasSuffix(p.Sender.Login, "[bot]"):
		return ReasonBotSender
	case p.Sender.Login != h.cfg.Owner:
		return ReasonSenderNotOwner
	}
	return ""
}

func (h *Handler) base(now time.Time, deliveryID, event string, p *payload) Handoff {
	out := Handoff{
		Schema: Schema, EventType: event, Action: p.Action,
		Transport: "github_app_webhook", DeliveryID: deliveryID,
		ReceivedAt: now, AcceptMode: Observe, EffectiveMode: Observe,
	}
	if p.Repository != nil {
		out.Repo, out.RepositoryID = p.Repository.FullName, p.Repository.ID
	}
	if p.Sender != nil && p.Sender.Login != "" {
		out.Sender, out.SenderType = strptr(p.Sender.Login), strptr(p.Sender.Type)
	}
	if p.Installation != nil {
		out.Installation.ID = p.Installation.ID
		if p.Installation.Account != nil {
			out.Installation.Account = p.Installation.Account.Login
			out.Installation.AccountType = p.Installation.Account.Type
		}
	}
	return out
}

func (h *Handler) terminal(w http.ResponseWriter, now time.Time, out Handoff, disposition, reason string, record bool) {
	out.EndpointDisposition, out.FilterReason = strptr(disposition), strptr(reason)
	h.deliver(w, now, out, record)
}

// unavailable records the disposition in the audit log only and returns
// 503 without consuming dedupe, so GitHub's retry can succeed (spec
// §10.1: bounded retry, never a silent ignore or a default accept).
func (h *Handler) unavailable(w http.ResponseWriter, now time.Time, out Handoff, reason string) {
	out.EndpointDisposition, out.FilterReason = strptr(DispositionUnavailable), strptr(reason)
	h.audit(now, "webhook_disposition", out, reason)
	writeJSON(w, http.StatusServiceUnavailable, response(out))
}

func (h *Handler) deliver(w http.ResponseWriter, now time.Time, out Handoff, record bool) {
	if err := h.cfg.Sink.Deliver(out); err != nil {
		h.unavailable(w, now, out, ReasonSinkUnavailable)
		return
	}
	if record {
		if err := h.cfg.Store.Record(out.DeliveryID, out.TriggerID, now); err != nil {
			// Handed off but not deduped: ask for a retry and let the
			// fleet SeenSet absorb the duplicate candidate.
			h.unavailable(w, now, out, ReasonDedupeUnavailable)
			return
		}
	}
	h.audit(now, "webhook_disposition", out, "")
	writeJSON(w, http.StatusOK, response(out))
}

func response(out Handoff) map[string]any {
	return map[string]any{
		"status": "ok", "trigger_id": out.TriggerID, "candidacy": out.Candidacy,
		"endpoint_disposition": out.EndpointDisposition, "filter_reason": out.FilterReason,
		"accept_mode": out.AcceptMode,
	}
}

type auditLine struct {
	Time        time.Time `json:"time"`
	Type        string    `json:"type"`
	DeliveryID  string    `json:"delivery_id,omitempty"`
	EventType   string    `json:"event_type,omitempty"`
	Action      string    `json:"action,omitempty"`
	TriggerID   string    `json:"trigger_id,omitempty"`
	Repo        string    `json:"repo,omitempty"`
	Sender      *string   `json:"sender"`
	Disposition *string   `json:"endpoint_disposition"`
	Reason      string    `json:"filter_reason,omitempty"`
	Candidacy   bool      `json:"candidacy"`
}

// audit writes one structured JSON line. Bodies and secrets are never
// logged; the handoff record is the payload carrier.
func (h *Handler) audit(now time.Time, typ string, out Handoff, reason string) {
	if reason == "" && out.FilterReason != nil {
		reason = *out.FilterReason
	}
	_ = json.NewEncoder(h.cfg.Audit).Encode(auditLine{
		Time: now, Type: typ, DeliveryID: out.DeliveryID, EventType: out.EventType,
		Action: out.Action, TriggerID: out.TriggerID, Repo: out.Repo, Sender: out.Sender,
		Disposition: out.EndpointDisposition, Reason: reason, Candidacy: out.Candidacy,
	})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}
