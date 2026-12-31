# HINT-BLOCK — the `s1-proof` issue format

The operator-authored task-data block the feed parser actually reads
(`fleet/lib/cybernetic/workloads/sdlc/github_feed.ex`, `put_hints/2`;
completeness in `fleet/lib/cybernetic/workloads/sdlc/intake.ex`,
`complete_hint?/1`). Every marked example below is extracted from
this file and run through that real parser plus `complete_hint?/1`
by `fleet/test/cybernetic/workloads/hint_block_docs_test.exs`, so an
example that stops parsing fails the suite. That is parser proof,
not a live GitHub rehearsal: no example here was filed on a real
repo for this document.

## What it does, and what it does not

Polling sees open issues/PRs only. An unhinted owner issue matches
no shipped rule and lands `deferred_to_backstop`. An owner item with
a **complete** hint (below) can land `would_accept` in observe via
a shipped rule or the hint path — a would-act record, nothing more.
In observe/off nothing is dispatched: no worker, LLM, tool, or
command in the block runs, and nothing writes to GitHub. A complete
hint is not a guarantee: non-owner authors are filtered, an `off`
repo × kind category is `ignored_filtered`, a standing stop, a
duplicate/seen version, or an unavailable feed each change the
outcome, and later gates judge admitted work again. Commands and
paths are task data you are authoring for a possible future
graduation; write only commands you would run yourself, and never
put a secret, token, or password in an issue.

## Syntax

One HTML comment in the issue body, `key: value` lines inside it:

- The comment opens `<!--` then optional whitespace then
  `s1-proof`, and ends at the first `-->`. Only the **first** such
  block is read.
- Each line splits on its **first** colon, so values may contain
  later colons. Keys and values are trimmed. Lines without a colon
  and unrecognized keys are ignored; a repeated key's last line
  wins. There is no quoting, escaping, or multi-line value.
- Any block at all (even unrecognized) marks the item
  operator-authored (`strength: explicit`); only the fields below
  do anything else. Unknown `work:`/`executor:` values are ignored,
  never guessed.
- The parser validates shape, not meaning: it does not check that
  paths exist or commands are sensible. Empty values are not a
  shortcut — write real, non-empty values.

| Key | Values / parsing |
|---|---|
| `work` | exactly one of `triage`, `reviewer`, `tester`, `coder`, `tool` |
| `scope_paths` | comma-separated paths, each trimmed (e.g. `lib/, test/`) |
| `max_files` | integer; leading integer is parsed, unparseable becomes none |
| `acceptance_tests` | one value (not a comma list), e.g. a test command |
| `acceptance_commands` | one value (not a comma list), e.g. a check command |
| `reproduction` | one reproduction command (coder gate) |
| `executor` | exactly `glm` or `opencode`; anything else ignored |
| `tool` | registry tool name, verbatim string; empty ignored. Naming a tool grants nothing — the tool gate classifies it |
| `tool_params` | single-line JSON **object**; malformed or non-object JSON becomes no params, silently |
| `study` | a study target, or empty / `repo` for the node's own repo |

**Complete** (the would-act bar) is exactly: a recognized `work:`,
a non-empty `scope_paths:` list, and at least one of
`acceptance_tests:` / `acceptance_commands:`. Everything else is
optional. Note `max_files:` alone creates a scope with no paths and
is therefore incomplete, and a `tool:` line without the three
complete fields is incomplete too, however it would dispatch later.

## Copy-paste examples (one per kind)

Replace the prose, paths, and commands with your repo's real ones.
Keep the block in the issue body, filed by the configured owner.

### Coder

<!-- hint-example: coder -->
```markdown
Fix the clamp so values above the ceiling saturate instead of wrapping.

<!-- s1-proof
work: coder
scope_paths: lib/, test/
max_files: 3
acceptance_tests: mix test
reproduction: mix test test/clamp_test.exs
-->
```

### Tester

<!-- hint-example: tester -->
```markdown
Run the calculator suite and report failures.

<!-- s1-proof
work: tester
scope_paths: test/
acceptance_commands: mix test test/sandbox_calc_test.exs
-->
```

### Reviewer

<!-- hint-example: reviewer -->
```markdown
Review the intake change for a dropped disposition.

<!-- s1-proof
work: reviewer
scope_paths: lib/cybernetic/workloads/sdlc/
acceptance_commands: mix test test/cybernetic/workloads/sdlc_intake_test.exs
-->
```

### Triage

<!-- hint-example: triage -->
```markdown
Classify this report and name the owning area.

<!-- s1-proof
work: triage
scope_paths: lib/
acceptance_commands: true
-->
```

### Tool

The tool name below is the registry name used in this kit's own
parser tests; use a name your node's registry actually mounts, or
skip this kind. In observe it is classification only.

<!-- hint-example: tool -->
```markdown
List what the aggregator mounts.

<!-- s1-proof
work: tool
tool: magg_proxy
tool_params: {"action": "list", "type": "tool"}
scope_paths: lib/
acceptance_commands: true
-->
```

## Week 1 checklist

1. Day 0, before the window: pick the one repo × kind category you
   want evidence for; confirm it is `observe`, not `off`.
2. File at least five real, complete-hinted owner issues in that
   category during week 1 (the proposed eligibility threshold in
   `OBSERVE.md` is ≥5 would-acts with zero gate misclassifications
   in review — a proposal, not a ruling). Five copies of one issue
   are five items but weak evidence; file real work.
3. After the first poll, check the digest/audit: each hinted issue
   should carry a disposition. `deferred_to_backstop` on a hinted
   issue usually means an incomplete block (missing paths or
   acceptance, or an unrecognized `work:`); `ignored_filtered`
   names its reason (non-owner, category off). Editing an issue
   makes a new version — that is the correction road.
4. Zero would-acts after a week of hinted issues is a defect to
   stop and report, not a quiet pass.
