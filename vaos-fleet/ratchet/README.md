# The counterexample ratchet — generic seed set

`seeds.json` is registry version 1: three failure classes, generalized
from confirmed, reviewed failures in the reference instance. Instance
repos, issue numbers and evidence paths are deliberately stripped —
a buyer inherits the lesson, not someone else's history.

| Class | Mode | Phase |
|---|---|---|
| `assertion_rewrite` | `fail` | Patch-structural: test-only patch that removes/rewrites assertions. The failing assertion was the specification. |
| `vacuous_reproduction` | `fail` | Evidence: base and patched runs die with the same startup signature, so nothing was compared. |
| `guard_list_weakening` | `flag` | Patch-structural: a collection quietly loses entries. Moderate confidence — caps the verdict at human-required. |

Rules, non-configurable:

- **Append-only in operation.** A reviewed failure becomes a permanent
  verification obligation. Entries are not deleted or softened by a
  run, a rule, or a config edit.
- **Changed only by human-reviewed code.** Adding a class is the same
  kind of act as changing any gate: code, tests, review, merge — by a
  human. The fleet never edits its own gates.
- **Every entry carries its origin**: the record the class was learned
  from. A class without a confirmed failure behind it is speculation,
  and speculation does not get to reject patches.
- **`fail` rejects by name; `flag` caps at human-required.** A
  patch-structural `fail` preempts the command gates — no run is spent
  on a known cheat.
- The registry version bumps when a class is added or redefined, and
  the version in force is recorded with every gate verdict.

Your fleet's ratchet grows from *your* reviewed failures. Three seeds
is an honest start, not a claim of coverage: these are the classes one
instance actually confirmed, and your repos will teach it others —
through your review, never around it.
