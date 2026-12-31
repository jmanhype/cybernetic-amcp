# Versioning, support, and terms note

## Versioning

- The package, the config schema, and the ratchet registry version
  independently, and every audit record should carry all three plus
  the matched rule version. A verdict you cannot tie to the versions
  in force is not a receipt.
- **Config schema:** integer, currently `1`. A schema bump ships with
  a migration note and a validator that rejects the old shape loudly
  rather than guessing. Invariants never become configurable in any
  schema version; a release that adds such a key is a defect, not a
  feature.
- **Ratchet registry:** integer, currently `1` (three seeds). Bumps
  when a class is added or redefined, by human-reviewed code only.
  Your local classes are yours; upgrades must never delete them —
  append-only applies to us too.
- **Package:** semantic versioning once there is a release. There is
  no release yet (see `CHANGELOG.md`); `0.0.0-skeleton` is the honest
  label. Kernel and ledger are pinned per package, never floating:
  ledger `d49adf2cfe45acf9d49fc02cb6db75b24888a0aa` (MIT, 88 files);
  kernel `b55995ba9d947b4e8e838dd9cc914c0d55aba44a` (**GPL-3.0**,
  local/unpushed upstream, 92 of 112 files — not a remote pin). See
  `components/README.md` and each `PROVENANCE.md`. Copyleft terms for
  the kernel are a legal review item before any sale; packaging does
  not resolve them.
- Behavior changes follow the product's own discipline: a new or
  expanded autonomous behavior ships default-off or in observe, with
  its own window. An upgrade never graduates a category for you.

## Support surface

Realistic for a one-operator product, stated before anyone pays:

- **In scope:** install and config validation, observe-window
  interpretation, gate/ratchet verdict explanations from the audit
  record, upgrade migrations, security fixes.
- **Out of scope:** your repositories' snowflakes (a build that only
  passes on one machine is yours to fix; the fleet will honestly
  report vacuous evidence), model-provider outages and bills,
  writing your rules for you, and any request to relax an invariant.
- **Evidence first:** support starts from the audit record and the
  disposition trail, not from screenshots of vibes. Never send secret
  values; a support request containing one gets the secret treated as
  burned and rotation advised.
- No response-time promise is made in this skeleton. A paid tier must
  state its hours and limits before it takes money, not after.

## Terms note (not legal advice; a lawyer reviews before any sale)

- **The owner promotes.** The fleet proposes patches with evidence;
  every pull request and every merge is a human act by the owner or
  their team. Responsibility for merged code rests with the human who
  merged it — that is the design, not a disclaimer bolted on after.
- The software is provided as a governed tool, not a guarantee of
  correctness, savings, income, or backlog reduction. Model output
  can be wrong; the gates, ratchet and human promotion exist because
  of that, and they reduce risk without eliminating it.
- You bring your own model key and pay your own provider; budgets in
  config are an install record with no runtime reader in this kit
  (`config/SCHEMA.md`); code defaults govern its own accounting, and
  neither is a cap on your provider's bill for anything outside it.
- Your audit record, beliefs, ratchet classes and config are yours.
  The reference instance's history is not in the kit, and your history
  does not come back to us.
- Security: read-only token scopes by default, no execution as your
  OS user, secrets only in your secret store. If a future feature
  needs more scope, it arrives default-off with the scope named.
