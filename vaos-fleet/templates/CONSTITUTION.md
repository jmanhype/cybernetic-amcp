# Constitution — [owner]'s fleet (one page)

Fill the brackets. The invariant section is not editable; an edited
invariant section voids the install.

**Owner:** [GitHub login] — the sole originator of work and the only
hand that promotes, merges, graduates a category, or lifts a stop.

**Repositories and kinds:** [repo × kinds, each starting in observe]

**Ceilings (owner's record; not wired config in this kit):** [daily
coder tasks] coder tasks/day · [daily tokens] tokens/day · [per-task
tokens] per task. The JSON `budgets` block has no runtime reader —
code defaults govern accounting, and only when admission is enabled
(`config/SCHEMA.md`). Signing these numbers does not enforce them;
a proven budget gate per category is still required before any
graduation.

**Rules:** [rule ids + versions]. A rule can narrow the envelope,
never widen it. Note the seam: the fleet judges its **shipped**
`fleet/priv/fleet/proactivity_rules.json`; the JSON config `rules[]`
has no runtime reader in this kit, so review the shipped file and
record here what you actually reviewed.

**Never allowed here:** [owner's own list — paths, repos, kinds of
change, hours, anything]. This list only ever narrows.

**Digest:** [cadence] via [channel] is your ruling to make — in this
kit the digest is a manual local file (`bin/digest`: needs-owner /
health / activity from the audit record only), with no schedule and
no sender (`OBSERVE.md`). The audit record is the record.

**Observe first.** Every new or expanded behavior starts in observe
for at least 14 days: would-acts recorded, nothing acted on, a batch
review, then — maybe — one category at a time behind a proven budget
gate. Widening re-enters at observe for the widened scope only.

## Invariants (not editable)

1. Human-only promotion: the deliverable is patch + evidence; a human
   opens every pull request and performs every merge.
2. No auto-merge, no auto-PR, no threshold, no exception.
3. Append-only ratchet; the fleet never edits its own gates.
4. Consistency gate: no settling past a live contradiction.
5. Exact-or-refused restore.
6. One global stop, liftable only by the owner; a mode edit is not a stop.
7. Mandate revalidation before any resume; nothing resumes on momentum.
8. Sole human originator; no bot-originated or senderless work. Other
   senders are recorded as filtered, never candidates.
9. Nothing runs as the owner's OS user; sandboxed runner, read-only scopes.
   (Operational, not enforced by code: use the dedicated user +
   supervision recipe in `RUN.md` section 7; no sandboxed runner
   ships in this kit.)
10. Every trigger gets exactly one disposition. No silent drops.

Signed: [owner] · Date: [date] · Config schema: 1 · Ratchet registry: 1
