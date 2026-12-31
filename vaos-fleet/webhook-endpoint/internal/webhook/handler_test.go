package webhook

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// Obviously fake, generated for tests only. No real secret appears here,
// and no test makes a network call (httptest recorders only).
var testSecret = []byte("fake-test-secret-not-a-real-credential")

var testNow = time.Date(2026, 12, 9, 21, 30, 0, 0, time.UTC)

const testUpdated = "2026-12-09T21:29:00Z"

func setup(t *testing.T, stop StopChecker) (*Handler, *MemorySink, *bytes.Buffer) {
	t.Helper()
	sink := &MemorySink{}
	audit := &bytes.Buffer{}
	h, err := NewHandler(Config{
		Secret: testSecret, Owner: "owner-login",
		Repos: []string{"owner-login/repo-a"},
		Store: NewMemoryStore(), Sink: sink, Stop: stop,
		Audit: audit, Now: func() time.Time { return testNow },
	})
	if err != nil {
		t.Fatal(err)
	}
	return h, sink, audit
}

func fixture(event, action string) map[string]any {
	m := map[string]any{
		"action":       action,
		"repository":   map[string]any{"id": 42, "full_name": "owner-login/repo-a"},
		"installation": map[string]any{"id": 7, "account": map[string]any{"login": "owner-login", "type": "User"}},
		"sender":       map[string]any{"login": "owner-login", "type": "User"},
	}
	object := map[string]any{"number": 12, "title": "t", "body": "b", "updated_at": testUpdated}
	if event == "pull_request" {
		m["pull_request"] = object
	} else {
		m["issue"] = object
	}
	return m
}

func sign(body []byte) string {
	mac := hmac.New(sha256.New, testSecret)
	mac.Write(body)
	return "sha256=" + hex.EncodeToString(mac.Sum(nil))
}

func send(t *testing.T, h *Handler, event, delivery string, body []byte, signature string) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(http.MethodPost, "/webhook", bytes.NewReader(body))
	req.Header.Set("X-GitHub-Event", event)
	req.Header.Set("X-GitHub-Delivery", delivery)
	if signature != "" {
		req.Header.Set("X-Hub-Signature-256", signature)
	}
	rec := httptest.NewRecorder()
	h.Routes().ServeHTTP(rec, req)
	return rec
}

func sendFixture(t *testing.T, h *Handler, event, delivery string, m map[string]any) *httptest.ResponseRecorder {
	t.Helper()
	body, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	return send(t, h, event, delivery, body, sign(body))
}

func last(t *testing.T, sink *MemorySink) Handoff {
	t.Helper()
	if len(sink.Handoffs) == 0 {
		t.Fatal("no handoff recorded")
	}
	return sink.Handoffs[len(sink.Handoffs)-1]
}

func wantFiltered(t *testing.T, sink *MemorySink, disposition, reason string) {
	t.Helper()
	got := last(t, sink)
	if got.Candidacy || got.FleetAssessmentRequired || got.GitHubEvent != nil {
		t.Fatalf("filtered trigger became candidacy: %+v", got)
	}
	if got.EndpointDisposition == nil || *got.EndpointDisposition != disposition ||
		got.FilterReason == nil || *got.FilterReason != reason {
		t.Fatalf("want %s/%s, got %+v", disposition, reason, got)
	}
}

func TestValidIssueIsObserveCandidateWithFleetIdentity(t *testing.T) {
	h, sink, audit := setup(t, nil)
	rec := sendFixture(t, h, "issues", "d-1", fixture("issues", "opened"))
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d: %s", rec.Code, rec.Body)
	}
	got := last(t, sink)
	wantID := "fleet:v1:owner-login/repo-a:issues:12:" + testUpdated
	if got.TriggerID != wantID || got.ItemID != "issue-12" || got.Version != testUpdated {
		t.Fatalf("identity mismatch: %+v", got)
	}
	if !got.Candidacy || !got.FleetAssessmentRequired || got.EndpointDisposition != nil {
		t.Fatalf("candidate must carry no endpoint disposition: %+v", got)
	}
	if got.AcceptMode != Observe || got.EffectiveMode != Observe || got.Transport != "github_app_webhook" {
		t.Fatalf("mode/transport: %+v", got)
	}
	if got.Installation.ID != 7 || got.Installation.Account != "owner-login" || got.RepositoryID != 42 {
		t.Fatalf("installation/repo extraction: %+v", got)
	}
	if len(got.GitHubEvent) == 0 || !strings.Contains(audit.String(), wantID) {
		t.Fatalf("raw event or audit line missing")
	}
	if strings.Contains(audit.String(), string(testSecret)) {
		t.Fatal("secret leaked into audit log")
	}
}

func TestValidPullRequestReviewRequested(t *testing.T) {
	h, sink, _ := setup(t, nil)
	rec := sendFixture(t, h, "pull_request", "d-1", fixture("pull_request", "review_requested"))
	if rec.Code != http.StatusOK {
		t.Fatalf("status %d", rec.Code)
	}
	got := last(t, sink)
	if got.TriggerID != "fleet:v1:owner-login/repo-a:pull_request:12:"+testUpdated ||
		got.ItemID != "pr-12" || !got.Candidacy {
		t.Fatalf("PR candidate: %+v", got)
	}
}

func TestRoutedActions(t *testing.T) {
	for _, c := range []struct{ event, action string }{
		{"issues", "edited"}, {"issues", "reopened"},
		{"pull_request", "opened"}, {"pull_request", "edited"}, {"pull_request", "reopened"},
	} {
		h, sink, _ := setup(t, nil)
		if rec := sendFixture(t, h, c.event, "d-1", fixture(c.event, c.action)); rec.Code != 200 || !last(t, sink).Candidacy {
			t.Fatalf("%s/%s not a candidate", c.event, c.action)
		}
	}
}

func TestBadAndMissingSignature(t *testing.T) {
	h, sink, _ := setup(t, nil)
	body, _ := json.Marshal(fixture("issues", "opened"))
	if rec := send(t, h, "issues", "d-1", body, "sha256="+strings.Repeat("0", 64)); rec.Code != http.StatusUnauthorized {
		t.Fatalf("bad signature: %d", rec.Code)
	}
	if rec := send(t, h, "issues", "d-2", body, ""); rec.Code != http.StatusUnauthorized {
		t.Fatalf("missing signature: %d", rec.Code)
	}
	tampered := append(body, ' ')
	if rec := send(t, h, "issues", "d-3", tampered, sign(body)); rec.Code != http.StatusUnauthorized {
		t.Fatalf("tampered body: %d", rec.Code)
	}
	if len(sink.Handoffs) != 0 {
		t.Fatal("unsigned delivery reached the sink")
	}
}

func TestReplaySameDeliveryAndDuplicateTrigger(t *testing.T) {
	h, sink, _ := setup(t, nil)
	sendFixture(t, h, "issues", "d-1", fixture("issues", "opened"))
	sendFixture(t, h, "issues", "d-1", fixture("issues", "opened")) // replay
	wantFiltered(t, sink, DispositionDuplicate, ReasonReplayDelivery)
	sendFixture(t, h, "issues", "d-2", fixture("issues", "opened")) // new delivery, same version
	wantFiltered(t, sink, DispositionDuplicate, ReasonTriggerRecorded)
	candidates := 0
	for _, x := range sink.Handoffs {
		if x.Candidacy {
			candidates++
		}
	}
	if candidates != 1 {
		t.Fatalf("want exactly 1 candidate, got %d", candidates)
	}
}

func TestNewVersionIsNewCandidate(t *testing.T) {
	h, sink, _ := setup(t, nil)
	sendFixture(t, h, "issues", "d-1", fixture("issues", "opened"))
	m := fixture("issues", "edited")
	m["issue"].(map[string]any)["updated_at"] = "2026-12-09T21:29:30Z"
	sendFixture(t, h, "issues", "d-2", m)
	if !last(t, sink).Candidacy {
		t.Fatal("edited version must redrive as a new candidate")
	}
}

func TestSenderLock(t *testing.T) {
	cases := []struct {
		name   string
		sender any
		reason string
	}{
		{"non-owner", map[string]any{"login": "someone-else", "type": "User"}, ReasonSenderNotOwner},
		{"bot", map[string]any{"login": "dependabot[bot]", "type": "Bot"}, ReasonBotSender},
		{"app bot", map[string]any{"login": "some-app[bot]", "type": "User"}, ReasonBotSender},
		{"self", map[string]any{"login": "github-actions[bot]", "type": "Bot"}, ReasonSelfOriginated},
		{"senderless", nil, ReasonSenderless},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			h, sink, _ := setup(t, nil)
			m := fixture("issues", "opened")
			if c.sender == nil {
				delete(m, "sender")
			} else {
				m["sender"] = c.sender
			}
			if rec := sendFixture(t, h, "issues", "d-1", m); rec.Code != 200 {
				t.Fatalf("filtered decision should be 200, got %d", rec.Code)
			}
			wantFiltered(t, sink, DispositionIgnoredFiltered, c.reason)
		})
	}
}

func TestUnsupportedEventAndAction(t *testing.T) {
	h, sink, _ := setup(t, nil)
	sendFixture(t, h, "push", "d-1", fixture("issues", "opened"))
	wantFiltered(t, sink, DispositionIgnoredFiltered, ReasonOutOfScopeEvent)
	sendFixture(t, h, "issues", "d-2", fixture("issues", "closed"))
	wantFiltered(t, sink, DispositionIgnoredFiltered, ReasonOutOfScopeAction)
	sendFixture(t, h, "issues", "d-3", fixture("issues", "review_requested"))
	wantFiltered(t, sink, DispositionIgnoredFiltered, ReasonOutOfScopeAction)
}

func TestMalformedJSONAndEvent(t *testing.T) {
	h, sink, _ := setup(t, nil)
	body := []byte("{not json")
	if rec := send(t, h, "issues", "d-1", body, sign(body)); rec.Code != http.StatusBadRequest {
		t.Fatalf("malformed JSON: %d", rec.Code)
	}
	m := fixture("issues", "opened")
	delete(m["issue"].(map[string]any), "updated_at")
	if rec := sendFixture(t, h, "issues", "d-2", m); rec.Code != http.StatusBadRequest {
		t.Fatalf("missing updated_at must be refused, not synthesised: %d", rec.Code)
	}
	if len(sink.Handoffs) != 0 {
		t.Fatal("malformed delivery reached the sink")
	}
}

func TestStaleTimestampWindow(t *testing.T) {
	h, sink, _ := setup(t, nil)
	m := fixture("issues", "opened")
	m["issue"].(map[string]any)["updated_at"] = "2026-12-09T20:00:00Z" // 90m old, window 15m
	sendFixture(t, h, "issues", "d-1", m)
	wantFiltered(t, sink, DispositionIgnoredFiltered, ReasonStaleTimestamp)
}

func TestGlobalStopAndUnknownStopFailClosed(t *testing.T) {
	h, sink, _ := setup(t, StaticStop{IsStopped: true})
	sendFixture(t, h, "issues", "d-1", fixture("issues", "opened"))
	wantFiltered(t, sink, DispositionIgnoredFiltered, ReasonGlobalStop)

	h2, sink2, _ := setup(t, StaticStop{Err: errTest})
	if rec := sendFixture(t, h2, "issues", "d-1", fixture("issues", "opened")); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("unknown stop state must fail closed with 503, got %d", rec.Code)
	}
	if len(sink2.Handoffs) != 0 {
		t.Fatal("unknown stop state produced a handoff")
	}
}

func TestRepoNotInFleet(t *testing.T) {
	h, sink, _ := setup(t, nil)
	m := fixture("issues", "opened")
	m["repository"].(map[string]any)["full_name"] = "owner-login/other"
	sendFixture(t, h, "issues", "d-1", m)
	wantFiltered(t, sink, DispositionIgnoredFiltered, ReasonRepoNotInFleet)
}

func TestSinkFailureIsUnavailableAndRetryable(t *testing.T) {
	h, sink, _ := setup(t, nil)
	sink.Err = errTest
	if rec := sendFixture(t, h, "issues", "d-1", fixture("issues", "opened")); rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("sink failure: %d", rec.Code)
	}
	sink.Err = nil // GitHub retry of the same delivery must succeed
	if rec := sendFixture(t, h, "issues", "d-1", fixture("issues", "opened")); rec.Code != 200 || !last(t, sink).Candidacy {
		t.Fatal("retry after unavailable was consumed by dedupe")
	}
}

func TestPingAndHealth(t *testing.T) {
	h, sink, _ := setup(t, nil)
	body := []byte(`{"zen":"x","hook_id":1}`)
	if rec := send(t, h, "ping", "d-1", body, sign(body)); rec.Code != 200 || len(sink.Handoffs) != 0 {
		t.Fatalf("ping: %d handoffs=%d", rec.Code, len(sink.Handoffs))
	}
	rec := httptest.NewRecorder()
	h.Routes().ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/healthz", nil))
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"observe"`) {
		t.Fatalf("health: %d %s", rec.Code, rec.Body)
	}
}

func TestConfigFailsClosed(t *testing.T) {
	base := Config{Secret: testSecret, Owner: "o", Repos: []string{"o/r"},
		Store: NewMemoryStore(), Sink: &MemorySink{}}
	for name, mutate := range map[string]func(*Config){
		"no secret": func(c *Config) { c.Secret = nil },
		"no owner":  func(c *Config) { c.Owner = "" },
		"no repos":  func(c *Config) { c.Repos = nil },
	} {
		cfg := base
		mutate(&cfg)
		if _, err := NewHandler(cfg); err == nil {
			t.Fatalf("%s accepted", name)
		}
	}
}

var errTest = &testError{"boom"}

type testError struct{ s string }

func (e *testError) Error() string { return e.s }
