# Fleet Proactivity — The Standing Rules

*Companion to `priv/fleet/proactivity_rules.json`. The JSON is the
machine-readable original the fleet loads; this page is the same
rules in prose, for the human who authors them. If the two ever
disagree, the JSON is what ran — and the disagreement is a bug to
file, not a reading to choose between.*

*Governing document: `docs/PROACTIVITY-SPEC.md` (ratified
2026-12-09, as amended). Rules are how Jay pre-authorizes proactive
work: a rule names in advance what the fleet may propose, on whose
say-so, and within what bounds. A rule never widens a node's
envelope — where a rule's kind falls outside the envelope, the rule
is inert for that node, and the disposition says so.*

## The file

- `rules_version` — the version of the rule set as a whole. Every
  disposition records it.
- Each rule carries: `id`, `version`, `trigger_scope` (which GitHub
  events, on which repos, may wake it), `sender` (only `jay` is
  expressible — intake is single-principal), `allowed_kinds`,
  `repo_scope`, `kind_mode` (where the candidate worker kind comes
  from: `hinted` — the item's hint block names it; `fixed:<kind>` —
  the rule names it), `requires` (a precondition: `complete_hint`,
  `producing_repo`, or `none`), `caps` (empty until a rule needs
  one), `communication` (how the outcome surfaces), and `statement`
  (the rule in one sentence, as Jay would say it).

## The rules

### `hinted-issue-intake` (v1)

- **Statement:** when Jay files an issue with a complete work
  order, the fleet may take it up without waiting to be asked
  again.
- **Trigger:** `issues` events, any fleet repo.
- **Kind:** the item's hint block names it (`kind_mode: hinted`);
  any of triage, reviewer, tester, coder.
- **Requires:** a *complete* hint block — kind, scope paths, and
  acceptance (tests or commands). An issue without one is not this
  rule's business; it defers to the backstop.
- **Communication:** digest.

### `pr-review-request` (v1)

- **Statement:** a pull request on a producing repo gets a
  reviewer's eyes without a separate ask.
- **Trigger:** `pull_request` events on
  `jmanhype/amcp-s1-proof-sandbox` and
  `jmanhype/recastroom-studio` (the producing repos).
- **Kind:** reviewer, fixed by the rule.
- **Requires:** a producing repo.
- **Communication:** digest.

The fleet's own repo is deliberately absent from the second rule:
reviewing its own pull requests is the one candidacy the spec
excludes (§3.4) — the fleet's code changes are reviewed by Jay.

## What is not here

- **No CI-failure rule.** Jay cut senderless intake at ratification
  (2026-12-09): no work originates without a sender, and the only
  sender is Jay. A failing CI run reaches a human through GitHub's
  own notifications, as before.
- **No auto-merge, no auto-PR.** Promotion is a human act,
  constitutionally (§1.3, E2) — not a rule's to grant.
- **No modes.** Accept modes live with the deployment
  (`SDLC_FLEET_ACCEPT_MODES`), not with the rules: the same rule
  set serves the observe window and any later go-live.

## Changing a rule

Edit the JSON, bump the rule's `version` (and `rules_version` when
the set's shape changes), update this page in the same commit, and
say in the commit message which behavior changed. A rule change is
a mandate change: it takes effect for triggers received after it
lands, and dispositions recorded before it keep the versions they
recorded.
