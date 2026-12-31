// Package webhook is the VAOS Fleet "doorbell": a dependency-light,
// serverless-ready GitHub App webhook endpoint.
//
// It validates, gates, deduplicates and hands off. It never admits work.
// The fleet's own intake (Cybernetic.Workloads.SDLC.Intake) remains the
// sole admission and assessment authority, and its SeenSet remains the
// sole seen/attempted authority. Nothing in this package can emit an
// "accepted" disposition, merge, open a pull request, or promote anything.
package webhook

import (
	"encoding/json"
	"time"
)

// Schema is the handoff payload schema identifier.
const Schema = "vaos-fleet.webhook-handoff.v1"

// Closed disposition set (PROACTIVITY-SPEC §2). The endpoint only ever
// produces the terminal-at-the-doorbell subset: ignored_filtered,
// duplicate and unavailable. accepted / would_accept /
// deferred_to_backstop are fleet assessment outcomes and are deliberately
// NOT produced here (see README, "Why a candidate has no disposition").
const (
	DispositionAccepted           = "accepted"             // fleet only; never emitted here
	DispositionWouldAccept        = "would_accept"         // fleet only; never emitted here
	DispositionIgnoredFiltered    = "ignored_filtered"     // endpoint + fleet
	DispositionDeferredToBackstop = "deferred_to_backstop" // fleet only; never emitted here
	DispositionDuplicate          = "duplicate"            // endpoint (transport) + fleet (authority)
	DispositionUnavailable        = "unavailable"          // endpoint + fleet
)

// Filter reasons. Fleet strings are reused where they are generic
// (global_stop, self_originated, repo_not_in_fleet,
// sender_not_owner); the fleet re-gates every candidate and
// records its own string in its own audit record.
const (
	ReasonGlobalStop        = "global_stop"
	ReasonSelfOriginated    = "self_originated"
	ReasonSenderNotOwner    = "sender_not_owner"
	ReasonBotSender         = "bot_sender"
	ReasonSenderless        = "senderless"
	ReasonRepoNotInFleet    = "repo_not_in_fleet"
	ReasonOutOfScopeEvent   = "out_of_scope_event"
	ReasonOutOfScopeAction  = "out_of_scope_action"
	ReasonStaleTimestamp    = "stale_timestamp"
	ReasonReplayDelivery    = "replay_delivery"
	ReasonTriggerRecorded   = "trigger_recorded"
	ReasonStopStateUnknown  = "stop_state_unknown"
	ReasonDedupeUnavailable = "dedupe_unavailable"
	ReasonSinkUnavailable   = "sink_unavailable"
)

// Observe is the only accept mode this endpoint knows. Accept modes are
// per-Category fleet policy (spec §5.1, default observe); the doorbell
// cannot widen them, so it reports observe and lets the fleet decide.
const Observe = "observe"

// Installation is the GitHub App installation extracted from the payload.
type Installation struct {
	ID          int64  `json:"id"`
	Account     string `json:"account,omitempty"`
	AccountType string `json:"account_type,omitempty"`
}

// Handoff is the disposition handoff payload: one record per received
// Trigger, shaped to match the fleet contract.
//
// Field correspondence with Cybernetic.Workloads.SDLC.Intake:
//   - TriggerID/EventType/Action/Repo/Number/Version/Sender/SenderType/
//     Transport mirror Intake.trigger exactly. Transport is
//     "github_app_webhook" (the fleet's existing transports are
//     "github_event" and "poll_discovery").
//   - TriggerID is fleet:v1:{repo}:{issues|pull_request}:{number}:{version}
//     where version is the source object's updated_at — byte-identical to
//     Intake.trigger_from_event/2 for any payload carrying updated_at.
//   - ItemID mirrors GitHubFeed's feed id ("issue-<n>" / "pr-<n>"), i.e.
//     SeenSet.key/1, and the item_id on :fleet_trigger_received.
//   - GitHubEvent carries the original signed payload for candidates only,
//     so the fleet can rebuild the Trigger with its own
//     Intake.trigger_from_event/2 and re-derive identity authoritatively
//     instead of trusting this endpoint.
type Handoff struct {
	Schema       string       `json:"schema"`
	TriggerID    string       `json:"trigger_id,omitempty"`
	EventType    string       `json:"event_type"`
	Action       string       `json:"action,omitempty"`
	Repo         string       `json:"repo,omitempty"`
	RepositoryID int64        `json:"repository_id,omitempty"`
	Number       int64        `json:"number,omitempty"`
	Version      string       `json:"version,omitempty"`
	ItemID       string       `json:"item_id,omitempty"`
	Sender       *string      `json:"sender"`
	SenderType   *string      `json:"sender_type"`
	Transport    string       `json:"transport"`
	Installation Installation `json:"installation"`
	DeliveryID   string       `json:"delivery_id"`
	ReceivedAt   time.Time    `json:"received_at"`

	// Candidacy is true only for an owner-sent, in-scope, in-fleet,
	// non-duplicate Trigger received while no global stop stands.
	// A filtered Trigger is never a candidate (spec E4/E5).
	Candidacy bool `json:"candidacy"`

	// EndpointDisposition is one of the closed set for terminal
	// doorbell outcomes, and nil for a candidate: the fleet owes the
	// Trigger its exactly-one disposition after assessment.
	EndpointDisposition *string `json:"endpoint_disposition"`
	FilterReason        *string `json:"filter_reason"`

	AcceptMode    string `json:"accept_mode"`
	EffectiveMode string `json:"effective_mode"`

	// FleetAssessmentRequired is true exactly when Candidacy is true.
	FleetAssessmentRequired bool `json:"fleet_assessment_required"`

	// GitHubEvent is the verbatim signed payload, candidates only.
	GitHubEvent json.RawMessage `json:"github_event,omitempty"`
}

// Sink receives handoff records. The local implementations are an
// in-memory sink (tests) and an append-only JSONL outbox file. A hosted
// deployment would implement this over a queue or a fleet dispatch call;
// no network sink ships here, by design (deployment is owner-gated).
type Sink interface {
	Deliver(Handoff) error
}

// StopChecker reports the global stop (spec §9.3).
//
// Authority note: in the fleet, stop state is derived from the audit
// record — the latest of :fleet_global_stop / :fleet_global_stop_lifted
// wins (Intake.stopped?/0) — never from a side file. An endpoint-side
// checker is therefore only a mirror/cache of that record, consulted so
// the doorbell stops handing off candidates promptly. It can never lift
// a fleet stop: the fleet re-checks its own record at intake and at the
// valve regardless of what this endpoint believed. An error here fails
// closed (no candidacy).
type StopChecker interface {
	Stopped() (bool, error)
}

// DedupeStore is transport dedupe only: delivery IDs (replay) and
// Trigger identities already handed off. It is NOT a second SeenSet
// (spec §3.2): attempt counts, terminal and dead-letter state live only
// in the fleet, which re-deduplicates every candidate. Losing this store
// costs duplicate handoffs, never double work.
type DedupeStore interface {
	SeenDelivery(deliveryID string) (bool, error)
	SeenTrigger(triggerID string) (bool, error)
	Record(deliveryID, triggerID string, at time.Time) error
}

func strptr(s string) *string { return &s }
