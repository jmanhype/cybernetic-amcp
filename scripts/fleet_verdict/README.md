# Fleet verdict checker

`check_fleet_verdict.py` grades a standing-fleet run from its own
record. The fleet workflow runs it after the passes complete and
before the artifact upload; it exits non-zero when a leg the run was
configured to exercise left no record, and writes a verdict summary
(`fleet-verdict.json`) alongside `fleet-logs.txt` so the evidence is
in the artifact whether the run is red or green. (The summary does
not live in the audit directory itself: that directory is owned by
the app user, and the runner cannot write into it — the first live
dispatch, run 47667183651, failed on exactly that before the
location was moved. The script also treats an unwritable summary
path as a warning, never a crash: grading the run is the job.)

It exists because of the combined-dogfood failure mode (2026-12-06):
legs can be unreachable or unrecorded while every workflow step
reports success. The G1–G4 fixes made the legs reachable and
recorded; this checker makes a future silent regression turn the
run red, with the missing leg and record type named in the step log.

Stdlib-only Python 3 — the Actions runner's stock `python3` runs it,
and CI pins 3.12 for its test suite.

## Expected legs

Every expectation derives from the fleet's own configuration (the
script's defaults read the same env the fleet job sets):

| Leg | Config source | Requires |
| --- | --- | --- |
| `audit_record` | `--audit` | At least one parseable audit JSONL row |
| `fleet_passes` | fleet.yml pass wait (`--min-fleet-passes 3`) | At least 3 `fleet_pass` records |
| `node_cycles` | `SDLC_FLEET_REPOS` | At least one `sdlc_cycle` per configured node |
| `embeddings_status` | `EMBEDDINGS_PROVIDER` / `EMBEDDINGS_MODEL` / `EMBEDDINGS_DIMENSIONS` (+ `EMBEDDINGS_API_KEY` presence) | An `embeddings_status` matching every `sdlc_cycle` (node, cycle), with the configured provider/model/dimensions; when the key is set, `available: true` and `probe: "ok"` |
| `producing_core` | `SDLC_FLEET_PRODUCING_REPOS` | Per producing node offered work: at least one `s1_task_accepted` and one `s1_patch_gated` |
| `tool_gate` | `SDLC_FLEET_TOOL_ACQUISITION_REPOS` | Per granted node offered work: at least one `tool_invocation`, one `s1_tool_call`, and one `tool_acquisition` |
| `node_bus` | `SDLC_NODE_BUS=amqp` | Per fleet node: the BusConsumer startup line in `fleet-logs.txt` |

A leg whose config is absent is reported `not_expected`, never
failed: no producing repos, no tool-gate leg; no embeddings provider,
no embeddings leg; bus not `amqp`, no bus leg.

### The drained-queue rule

The same `not_expected` treatment applies per node, from the run's
own record, when a node's queue was drained: if a node's
`sdlc_cycle` records show it was offered no work at all
(`items_offered: 0`, the sum of `items_new` over its cycles), its
`producing_core` and `tool_gate` legs are not expected — an idle
node cannot produce, and failing it turned every standing run red
(including runs whose real work verified) once the proof sandbox's
queue emptied. The per-node counts carry `items_offered` and the
leg's notes say why, so the call is auditable from the verdict
record alone. A node that *was* offered work and left nothing gated
still fails loudly, exactly as before.

Node ids are derived from repo names exactly as the fleet derives
them (`Cybernetic.VSM.Node.Fleet`: `sdlc/<last repo segment>`).

### The bus expectation, honestly

The audit record has no "consumer started" or "drained empty"
record: `BusConsumer` writes its startup line to the container log
and records `:node_bus_work_item` only when a delivery arrives. The
standing cadence has no external publisher, so a delivered-item
record cannot be required of a scheduled run — it would false-fail
forever. The standing expectation is therefore the startup line per
node in `fleet-logs.txt` (which the artifact already carries);
delivered items are counted in the summary, and are required only
with `--require-bus-items --bus-item-repos <repos>` — the shape a
proof run that plants a bus item uses.

## Running it

The fleet workflow invokes it with explicit paths; the configuration
comes from the job env:

```sh
python3 scripts/fleet_verdict/check_fleet_verdict.py \
  --audit "$FLEET_PRIV" \
  --logs fleet-logs.txt \
  --output fleet-verdict.json \
  --min-fleet-passes 3
```

Exit codes: `0` every expected leg present, `1` at least one leg
missing (each named, with the record type looked for, on stderr and
in the summary), `2` configuration error.

## Tests

```sh
python3 -m unittest discover -s scripts/fleet_verdict/tests -v
```

The fixtures are compact, sanitized excerpts in the shape of the
real re-proof audit JSONL (run 47661938931); the negative tests
doctor the complete fixture by dropping a record type — the exact
silent-leg failure the checker exists to catch. CI runs the suite
(the `fleet-verdict` job in `.github/workflows/ci.yml`).
