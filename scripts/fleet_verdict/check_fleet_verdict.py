#!/usr/bin/env python3
"""Grade a standing-fleet run from its own audit record.

The fleet workflow runs this after the passes complete.  The checker
reads the audit JSONL produced by that same run (plus the container
log, for the one leg whose startup evidence is a log line rather than
an audit record) and exits non-zero when a leg the run was configured
to exercise left no record.  Expectations are derived from the fleet
configuration passed in by the workflow -- the SDLC_FLEET_* repo
lists, SDLC_NODE_BUS, and the EMBEDDINGS_* settings -- never from a
hardcoded picture of what a good run once looked like.

Stdlib only, so the GitHub Actions runner's stock python3 runs it.

Continuity (Pedram-route step 5): since the fleet's audit directory is
carried across runs, the directory holds prior runs' records too. The
workflow counts the restored entries before boot and passes the count
as --min-seq; every leg below the audit_record leg grades only rows
with a higher sequence number -- this run's own records. The audit
record leg still reads the whole directory: a carried record is a
healthy record.

Drained queues: a node whose own sdlc_cycle records show it was
offered no work at all this run (items_new summing to zero) cannot
produce, so its producing_core / tool_gate legs render not_expected
for that node -- the same informational treatment the dead_letter leg
gets -- instead of failing the run.  A node that WAS offered work and
left nothing gated still fails loudly.  The distinction is drawn from
the run's record alone, never from configuration, so an empty queue
stops crying wolf without muting a node that dropped work it was
handed.

Proactivity (Phase 1): a run is one of two kinds.  A `pass` run is
the backstop cadence.  An `event` run (--run-kind event) was woken by
one GitHub event and exists to do intake for it: the pass-shaped legs
render not_expected, and three proactivity legs grade the intake
itself -- disposition_completeness (exactly one disposition per
received trigger), dedupe_integrity (no second decision per trigger
identity; the shared attempt cap holds), and observe_integrity
(Phase 1 admits nothing).  The three legs also grade pass runs,
whose discovery road records dispositions too.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Iterable


def csv_values(raw: str | None) -> list[str]:
    if not raw:
        return []
    return [part.strip() for part in raw.split(",") if part.strip()]


def node_id_for(repo: str) -> str:
    """The fleet's node id for a repo: `sdlc/<last path segment>`.

    Mirrors Cybernetic.VSM.Node.Fleet.normalize_entry/1, which builds
    the id from the repo's last segment.
    """
    return "sdlc/" + repo.rstrip("/").split("/")[-1]


def payload(row: dict[str, Any]) -> dict[str, Any]:
    value = row.get("payload")
    return value if isinstance(value, dict) else {}


def row_seq(row: dict[str, Any]) -> int:
    seq = row.get("seq")
    return seq if isinstance(seq, int) else 0


def rows_of_type(rows: list[dict[str, Any]], record_type: str) -> list[dict[str, Any]]:
    return [row for row in rows if row.get("type") == record_type]


def rows_for_node(rows: list[dict[str, Any]], record_type: str, node_id: str) -> list[dict[str, Any]]:
    return [
        row
        for row in rows_of_type(rows, record_type)
        if payload(row).get("node_id") == node_id
    ]


def items_offered(rows: list[dict[str, Any]], node_id: str) -> int:
    """Work offered to a node this run, from its own cycle records.

    Every sdlc_cycle row carries items_new -- the count of new items
    the node was presented with that cycle (each one is then accepted
    or denied at the valve).  Summed over the run's graded rows, zero
    means the node's queue was drained: nothing was offered, so
    nothing could be produced.  Rows from before the field existed
    (and feed-unavailable cycles, which carry no count) contribute
    nothing.
    """
    total = 0
    for row in rows_for_node(rows, "sdlc_cycle", node_id):
        value = payload(row).get("items_new")
        if isinstance(value, int):
            total += value
    return total


def leg(
    name: str,
    source: str,
    looked_for: list[str],
    counts: dict[str, Any],
    missing: list[str],
    *,
    expected: bool = True,
    notes: list[str] | None = None,
) -> dict[str, Any]:
    return {
        "name": name,
        "expected": expected,
        "status": "present" if expected and not missing else ("missing" if expected else "not_expected"),
        "source": source,
        "looked_for": looked_for,
        "counts": counts,
        "missing": missing,
        "notes": notes or [],
    }


def load_audit_rows(audit_path: Path) -> tuple[list[dict[str, Any]], list[str], int]:
    """Load every audit JSONL row under a file or directory path."""
    if audit_path.is_file():
        files = [audit_path]
    elif audit_path.is_dir():
        files = sorted(audit_path.rglob("*.jsonl"))
    else:
        return [], [], 0

    rows: list[dict[str, Any]] = []
    parse_errors = 0
    for path in files:
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            if not line.strip():
                continue
            try:
                value = json.loads(line)
            except json.JSONDecodeError:
                # The verdict step runs while the fleet container is
                # still up (the stop step comes after the upload), so
                # a line can be mid-append.  Count it and move on; a
                # record that never lands still fails its leg below.
                parse_errors += 1
                continue
            if isinstance(value, dict):
                rows.append(value)
            else:
                parse_errors += 1
    return rows, [str(path) for path in files], parse_errors


def check_fleet_passes(rows: list[dict[str, Any]], minimum: int) -> dict[str, Any]:
    count = len(rows_of_type(rows, "fleet_pass"))
    missing = [] if count >= minimum else [f"fleet_pass: found {count}, need at least {minimum}"]
    return leg(
        "fleet_passes",
        "fleet.yml pass wait (--min-fleet-passes)",
        ["fleet_pass"],
        {"fleet_pass": count, "minimum": minimum},
        missing,
    )


def check_node_cycles(rows: list[dict[str, Any]], fleet_repos: list[str]) -> dict[str, Any]:
    counts: dict[str, int] = {}
    missing: list[str] = []
    for repo in fleet_repos:
        node_id = node_id_for(repo)
        count = len(rows_for_node(rows, "sdlc_cycle", node_id))
        counts[node_id] = count
        if count < 1:
            missing.append(f"sdlc_cycle for node {node_id} (repo {repo})")
    return leg(
        "node_cycles",
        "SDLC_FLEET_REPOS",
        ["sdlc_cycle per configured fleet node"],
        counts,
        missing,
    )


def check_embeddings(
    rows: list[dict[str, Any]],
    *,
    provider: str,
    model: str,
    dimensions: int | None,
    api_key_present: bool,
) -> dict[str, Any]:
    if not provider:
        return leg(
            "embeddings_status",
            "EMBEDDINGS_PROVIDER (unset)",
            ["embeddings_status"],
            {},
            [],
            expected=False,
            notes=["No embeddings provider configured for the run; leg not expected."],
        )

    cycles = {
        (payload(row).get("node_id"), payload(row).get("cycle"))
        for row in rows_of_type(rows, "sdlc_cycle")
        if payload(row).get("node_id") is not None
    }
    statuses = {
        (payload(row).get("node_id"), payload(row).get("cycle")): payload(row)
        for row in rows_of_type(rows, "embeddings_status")
    }

    missing: list[str] = []
    available = 0
    for node_id, cycle in sorted(cycles, key=lambda pair: (str(pair[0]), str(pair[1]))):
        status = statuses.get((node_id, cycle))
        if status is None:
            missing.append(
                f"embeddings_status for node {node_id} cycle {cycle} "
                "(record type embeddings_status)"
            )
            continue
        if provider and status.get("provider") != provider:
            missing.append(
                f"embeddings_status for node {node_id} cycle {cycle}: "
                f"provider {status.get('provider')!r}, expected {provider!r}"
            )
        if model and status.get("model") != model:
            missing.append(
                f"embeddings_status for node {node_id} cycle {cycle}: "
                f"model {status.get('model')!r}, expected {model!r}"
            )
        if dimensions is not None and status.get("dimensions") != dimensions:
            missing.append(
                f"embeddings_status for node {node_id} cycle {cycle}: "
                f"dimensions {status.get('dimensions')!r}, expected {dimensions!r}"
            )
        if status.get("available") is True:
            available += 1
        if api_key_present and status.get("available") is not True:
            missing.append(
                f"embeddings_status for node {node_id} cycle {cycle}: "
                "available is not true although EMBEDDINGS_API_KEY is set"
            )
        if api_key_present and status.get("probe") != "ok":
            missing.append(
                f"embeddings_status for node {node_id} cycle {cycle}: "
                f"probe {status.get('probe')!r}, expected 'ok'"
            )

    return leg(
        "embeddings_status",
        "EMBEDDINGS_PROVIDER / EMBEDDINGS_MODEL / EMBEDDINGS_DIMENSIONS "
        "(+ EMBEDDINGS_API_KEY presence for availability)",
        ["embeddings_status matching every sdlc_cycle (node_id, cycle)"],
        {
            "sdlc_cycles": len(cycles),
            "embeddings_status": len(statuses),
            "available_true": available,
            "api_key_present": api_key_present,
        },
        missing,
        notes=[]
        if api_key_present
        else [
            "EMBEDDINGS_API_KEY is not set: status records are required, "
            "but availability is not (the layer degrades honestly without a key)."
        ],
    )


def check_producing(rows: list[dict[str, Any]], producing_repos: list[str]) -> dict[str, Any]:
    if not producing_repos:
        return leg(
            "producing_core",
            "SDLC_FLEET_PRODUCING_REPOS (unset)",
            ["s1_task_accepted", "s1_patch_gated"],
            {},
            [],
            expected=False,
            notes=["No producing repos configured for the run; leg not expected."],
        )

    counts: dict[str, Any] = {}
    missing: list[str] = []
    notes: list[str] = []
    any_expected = False
    for repo in producing_repos:
        node_id = node_id_for(repo)
        accepted = rows_for_node(rows, "s1_task_accepted", node_id)
        gated = rows_for_node(rows, "s1_patch_gated", node_id)
        statuses = Counter(str(payload(row).get("status")) for row in gated)
        offered = items_offered(rows, node_id)
        # Only coder work gates a patch.  A node whose offered
        # mix held no coder items -- reviewer / tester / tool /
        # triage only -- has nothing that could gate, the same
        # work-mix property the drained-queue treatment handles
        # one level up (live proof: run 48398139371, where the
        # sandbox node's five acceptances were tool/tester/
        # reviewer and the leg failed a healthy run).
        coder_accepted = sum(
            1 for row in accepted if payload(row).get("kind") == "coder"
        )
        counts[node_id] = {
            "items_offered": offered,
            "s1_task_accepted": len(accepted),
            "coder_accepted": coder_accepted,
            "s1_patch_gated": len(gated),
            "gate_statuses": dict(statuses),
        }
        if offered == 0:
            notes.append(
                f"node {node_id} (repo {repo}) was offered no work this "
                "run (items_offered: 0 across its sdlc_cycle records); "
                "its producing legs are not expected."
            )
            continue
        if not accepted:
            # Offered work and accepted none of it: a real
            # failure, whatever the mix would have been.
            any_expected = True
            missing.append(f"s1_task_accepted for node {node_id} (repo {repo})")
            missing.append(f"s1_patch_gated for node {node_id} (repo {repo})")
            continue
        if coder_accepted == 0:
            notes.append(
                f"node {node_id} (repo {repo}) accepted no coder work "
                "this run; only coder work gates a patch, so its "
                "s1_patch_gated leg is not expected."
            )
            continue
        any_expected = True
        if not gated:
            missing.append(f"s1_patch_gated for node {node_id} (repo {repo})")
    if not any_expected:
        notes.append(
            "No producing node had coder work to gate this run; leg not expected."
        )
    return leg(
        "producing_core",
        "SDLC_FLEET_PRODUCING_REPOS",
        ["s1_task_accepted per producing node", "s1_patch_gated per producing node"],
        counts,
        missing,
        expected=any_expected,
        notes=notes,
    )


def check_dead_letter(rows: list[dict[str, Any]], fleet_repos: list[str]) -> dict[str, Any]:
    """The dead-letter surface: informational, never a leg that can fail.

    Since the fleet-governance build (2026-12-07), an item version that
    exhausts its per-item coder attempt cap is dead-lettered by its node
    (:s1_item_dead_lettered) -- quarantined for a human, not retried and
    not silently dropped.  The verdict's job here is visibility: count
    the records per configured node and name the items, so a run whose
    queue holds a poison item says so in its summary.  A run with no
    dead letters is just as healthy, so the leg is never expected and
    never contributes to `missing`.
    """
    counts: dict[str, Any] = {}
    for repo in fleet_repos:
        node_id = node_id_for(repo)
        dead = rows_for_node(rows, "s1_item_dead_lettered", node_id)
        counts[node_id] = {
            "s1_item_dead_lettered": len(dead),
            "items": sorted(
                {
                    str(payload(row).get("item_id"))
                    for row in dead
                    if payload(row).get("item_id") is not None
                }
            ),
        }
    total = sum(entry["s1_item_dead_lettered"] for entry in counts.values())
    return leg(
        "dead_letter",
        "the run's audit record (informational)",
        ["s1_item_dead_lettered per configured fleet node"],
        counts,
        [],
        expected=False,
        notes=[
            "Dead-lettered items are quarantined for human triage "
            "(redrive: edit the issue upstream -- a new version is "
            f"admitted fresh). {total} dead-letter record(s) this run."
        ],
    )


def check_tool_gate(rows: list[dict[str, Any]], tool_repos: list[str]) -> dict[str, Any]:
    if not tool_repos:
        return leg(
            "tool_gate",
            "SDLC_FLEET_TOOL_ACQUISITION_REPOS (unset)",
            ["tool_invocation", "s1_tool_call", "tool_acquisition"],
            {},
            [],
            expected=False,
            notes=["No tool-acquisition repos configured for the run; leg not expected."],
        )

    counts: dict[str, Any] = {}
    missing: list[str] = []
    notes: list[str] = []
    any_expected = False
    for repo in tool_repos:
        node_id = node_id_for(repo)
        invocations = rows_for_node(rows, "tool_invocation", node_id)
        calls = rows_for_node(rows, "s1_tool_call", node_id)
        acquisitions = rows_for_node(rows, "tool_acquisition", node_id)
        offered = items_offered(rows, node_id)
        # Tool records ride on tool-kind work only; a node
        # whose offered mix held no tool items has nothing
        # that could invoke -- the same work-mix property
        # check_producing handles for coder work.
        accepted = rows_for_node(rows, "s1_task_accepted", node_id)
        tool_accepted = sum(
            1 for row in accepted if payload(row).get("kind") == "tool"
        )
        counts[node_id] = {
            "items_offered": offered,
            "tool_accepted": tool_accepted,
            "tool_invocation": len(invocations),
            "s1_tool_call": len(calls),
            "tool_acquisition": len(acquisitions),
        }
        if offered == 0:
            notes.append(
                f"node {node_id} (repo {repo}) was offered no work this "
                "run (items_offered: 0 across its sdlc_cycle records); "
                "tool work rides on offered items, so its tool legs "
                "are not expected."
            )
            continue
        if not accepted:
            # Offered work and accepted none of it: a real
            # failure, whatever the mix would have been.
            any_expected = True
            missing.append(f"tool_invocation for node {node_id} (repo {repo})")
            missing.append(f"s1_tool_call for node {node_id} (repo {repo})")
            missing.append(f"tool_acquisition for node {node_id} (repo {repo})")
            continue
        if tool_accepted == 0:
            tool_records = len(invocations) + len(calls) + len(acquisitions)
            if tool_records > 0:
                # Tool records exist without a tool acceptance
                # in the excerpt the checker can see: judge the
                # full expectation -- a partial tool record is a
                # real failure, not a mix artifact.
                any_expected = True
                if not invocations:
                    missing.append(f"tool_invocation for node {node_id} (repo {repo})")
                if not calls:
                    missing.append(f"s1_tool_call for node {node_id} (repo {repo})")
                if not acquisitions:
                    missing.append(f"tool_acquisition for node {node_id} (repo {repo})")
                continue
            notes.append(
                f"node {node_id} (repo {repo}) accepted no tool work "
                "this run; its tool legs are not expected."
            )
            continue
        any_expected = True
        if not invocations:
            missing.append(f"tool_invocation for node {node_id} (repo {repo})")
        if not calls:
            missing.append(f"s1_tool_call for node {node_id} (repo {repo})")
        if not acquisitions:
            missing.append(f"tool_acquisition for node {node_id} (repo {repo})")
    if not any_expected:
        notes.append(
            "No tool-granted node had tool work this run; leg not expected."
        )
    return leg(
        "tool_gate",
        "SDLC_FLEET_TOOL_ACQUISITION_REPOS",
        [
            "tool_invocation per granted node",
            "s1_tool_call per granted node",
            "tool_acquisition per granted node",
        ],
        counts,
        missing,
        expected=any_expected,
        notes=notes,
    )


def check_bus(
    rows: list[dict[str, Any]],
    logs_text: str,
    *,
    node_bus: str,
    fleet_repos: list[str],
    require_items: bool,
    bus_item_repos: list[str],
) -> dict[str, Any]:
    if node_bus != "amqp":
        return leg(
            "node_bus",
            "SDLC_NODE_BUS (not 'amqp')",
            ["Node bus consumer startup line per fleet node (fleet-logs.txt)"],
            {},
            [],
            expected=False,
            notes=["Per-node bus not enabled for the run; leg not expected."],
        )

    counts: dict[str, Any] = {}
    missing: list[str] = []
    for repo in fleet_repos:
        node_id = node_id_for(repo)
        startup_line = f"Node bus consumer for {node_id} consuming "
        started = startup_line in logs_text
        delivered = len(rows_for_node(rows, "node_bus_work_item", node_id))
        counts[node_id] = {"consumer_started": started, "node_bus_work_item": delivered}
        if not started:
            missing.append(
                f"bus consumer startup for node {node_id} (repo {repo}): "
                f"looked for log line '{startup_line.strip()}' in fleet-logs.txt"
            )

    notes = [
        "Standing cadence has no external publisher, so delivered-item "
        "records (node_bus_work_item) are counted but not required; they "
        "are required only for repos named by --bus-item-repos "
        "(proof runs that plant a bus item)."
    ]
    item_repos = bus_item_repos or fleet_repos
    if require_items:
        for repo in item_repos:
            node_id = node_id_for(repo)
            if counts.get(node_id, {}).get("node_bus_work_item", 0) < 1:
                missing.append(f"node_bus_work_item for node {node_id} (repo {repo})")

    return leg(
        "node_bus",
        "SDLC_NODE_BUS=amqp (+ fleet-logs.txt for consumer startup)",
        ["Node bus consumer startup line per fleet node (fleet-logs.txt)"],
        counts,
        missing,
        notes=notes,
    )


def check_dispositions(rows: list[dict[str, Any]]) -> dict[str, Any]:
    """Disposition completeness (proactivity spec section 10.3).

    Every Trigger the run received must carry exactly one
    disposition from the closed set -- filtered outcomes
    included; there is no silent drop in intake.  A
    disposition with no matching receipt is just as much a
    failure: the record would be claiming a decision about
    an event it never saw.
    """
    received = rows_of_type(rows, "fleet_trigger_received")
    dispositions = rows_of_type(rows, "fleet_trigger_disposition")
    received_ids = [payload(row).get("trigger_id") for row in received]
    disposition_ids = [payload(row).get("trigger_id") for row in dispositions]

    # The pairing is per receipt, not per identity: a
    # redelivery is itself received (and recorded) and gets
    # its own disposition -- `duplicate`.  So the invariant
    # is equal counts plus no orphan dispositions; that a
    # redelivery resolved to `duplicate` rather than to a
    # second decision is dedupe_integrity's job.
    missing: list[str] = []
    if len(disposition_ids) != len(received_ids):
        missing.append(
            f"{len(received_ids)} trigger(s) received but "
            f"{len(disposition_ids)} disposition(s) recorded; need one per receipt"
        )
    for trigger_id in disposition_ids:
        if trigger_id not in received_ids:
            missing.append(f"disposition recorded for unreceived trigger {trigger_id}")

    counts = {
        "fleet_trigger_received": len(received),
        "fleet_trigger_disposition": len(dispositions),
        "would_accept": sum(
            1 for row in dispositions if payload(row).get("disposition") == "would_accept"
        ),
        "duplicate": sum(
            1 for row in dispositions if payload(row).get("disposition") == "duplicate"
        ),
    }
    return leg(
        "disposition_completeness",
        "fleet proactivity spec 10.3 (fleet_trigger_received / fleet_trigger_disposition)",
        ["exactly one fleet_trigger_disposition per fleet_trigger_received"],
        counts,
        missing,
    )


def check_dedupe(rows: list[dict[str, Any]]) -> dict[str, Any]:
    """Dedupe integrity (proactivity spec sections 3.2, 7.2).

    Two invariants, both read off this run's rows:

    - a trigger identity carries at most one non-duplicate
      disposition -- a redelivery must resolve to
      `duplicate`, never to a second decision;
    - no (node, item, version) exceeds the shared attempt
      cap of 3 acceptances across the event and backstop
      paths combined.
    """
    non_duplicate: Counter = Counter()
    for row in rows_of_type(rows, "fleet_trigger_disposition"):
        entry = payload(row)
        if entry.get("disposition") != "duplicate":
            non_duplicate[entry.get("trigger_id")] += 1

    missing: list[str] = []
    for trigger_id, count in non_duplicate.items():
        if count > 1:
            missing.append(
                f"trigger {trigger_id} has {count} non-duplicate dispositions"
            )

    accepted: Counter = Counter()
    for row in rows_of_type(rows, "s1_task_accepted"):
        entry = payload(row)
        accepted[(entry.get("node_id"), entry.get("item_id"), entry.get("item_version"))] += 1
    for (node_id, item_id, version), count in accepted.items():
        if count > 3:
            missing.append(
                f"item {item_id} version {version} on node {node_id} accepted "
                f"{count} times (shared attempt cap is 3)"
            )

    return leg(
        "dedupe_integrity",
        "fleet proactivity spec 3.2 / 7.2 (fleet_trigger_disposition, s1_task_accepted)",
        [
            "at most one non-duplicate disposition per trigger identity",
            "at most 3 s1_task_accepted per (node, item, version)",
        ],
        {
            "non_duplicate_dispositions": sum(non_duplicate.values()),
            "accepted_item_versions": len(accepted),
            "max_acceptances_per_item_version": max(accepted.values(), default=0),
        },
        missing,
    )


def check_observe(rows: list[dict[str, Any]], run_kind: str) -> dict[str, Any]:
    """Observe integrity (proactivity spec section 11, Phase 1).

    Phase 1 admits nothing.  An `accepted` disposition is
    only ever legitimate for a Category whose accept mode
    is `auto` -- and no Category is `auto` in Phase 1, so
    any acceptance fails here twice over.  On an event run
    the sharper invariant holds: the run exists to record
    decisions, so any `s1_task_accepted` row at all is a
    breach.
    """
    missing: list[str] = []
    accepted_dispositions = 0
    for row in rows_of_type(rows, "fleet_trigger_disposition"):
        entry = payload(row)
        if entry.get("disposition") == "accepted":
            accepted_dispositions += 1
            if entry.get("accept_mode") != "auto":
                missing.append(
                    f"trigger {entry.get('trigger_id')} accepted with "
                    f"accept_mode {entry.get('accept_mode')!r} (only 'auto' may accept)"
                )
    accepted_rows = len(rows_of_type(rows, "s1_task_accepted"))
    if run_kind == "event" and accepted_rows:
        missing.append(
            f"event run recorded {accepted_rows} s1_task_accepted row(s); "
            "observe mode admits nothing"
        )
    return leg(
        "observe_integrity",
        "fleet proactivity spec 11 Phase 1 (fleet_trigger_disposition, s1_task_accepted)",
        [
            "no accepted disposition without accept_mode 'auto'",
            "no s1_task_accepted rows on an event run",
        ],
        {
            "accepted_dispositions": accepted_dispositions,
            "s1_task_accepted": accepted_rows,
            "run_kind": run_kind,
        },
        missing,
    )


def not_expected_leg(name: str, source: str, looked_for: list[str], note: str) -> dict[str, Any]:
    return leg(name, source, looked_for, {}, [], expected=False, notes=[note])


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Fail a fleet run when a configured leg left no record."
    )
    parser.add_argument("--audit", required=True, help="Audit JSONL file or directory")
    parser.add_argument("--logs", help="Container log file (fleet-logs.txt)")
    parser.add_argument("--output", help="Write the verdict summary JSON here")
    parser.add_argument(
        "--fleet-repos", default=os.environ.get("SDLC_FLEET_REPOS", "")
    )
    parser.add_argument(
        "--producing-repos",
        default=os.environ.get("SDLC_FLEET_PRODUCING_REPOS", ""),
    )
    parser.add_argument(
        "--tool-acquisition-repos",
        default=os.environ.get("SDLC_FLEET_TOOL_ACQUISITION_REPOS", ""),
    )
    parser.add_argument("--node-bus", default=os.environ.get("SDLC_NODE_BUS", ""))
    parser.add_argument(
        "--embeddings-provider", default=os.environ.get("EMBEDDINGS_PROVIDER", "")
    )
    parser.add_argument(
        "--embeddings-model", default=os.environ.get("EMBEDDINGS_MODEL", "")
    )
    parser.add_argument(
        "--embeddings-dimensions", default=os.environ.get("EMBEDDINGS_DIMENSIONS", "")
    )
    parser.add_argument(
        "--embeddings-api-key-present",
        action=argparse.BooleanOptionalAction,
        default=bool(os.environ.get("EMBEDDINGS_API_KEY")),
        help="Whether EMBEDDINGS_API_KEY was set for the run (value is never read)",
    )
    parser.add_argument("--min-fleet-passes", type=int, default=1)
    parser.add_argument(
        "--run-kind",
        choices=["pass", "event"],
        default="pass",
        help=(
            "What kind of run produced the record: 'pass' (the backstop "
            "cadence; the default) or 'event' (woken by one GitHub event "
            "for intake only -- pass-shaped legs are then not_expected "
            "and observe integrity requires zero admissions)"
        ),
    )
    parser.add_argument(
        "--min-seq",
        type=int,
        default=0,
        help=(
            "Sequence floor for grading: rows with seq <= this value are a "
            "prior run's restored records (step 5 continuity carry) and do "
            "not count toward any leg except audit_record"
        ),
    )
    parser.add_argument(
        "--require-bus-items",
        action="store_true",
        default=os.environ.get("FLEET_VERDICT_REQUIRE_BUS_ITEMS", "").lower()
        in {"1", "true", "yes"},
        help="Require node_bus_work_item records (proof runs that plant bus items)",
    )
    parser.add_argument(
        "--bus-item-repos",
        default=os.environ.get("FLEET_VERDICT_BUS_ITEM_REPOS", ""),
        help="Repos whose nodes must show node_bus_work_item when --require-bus-items is set",
    )
    return parser


def main(argv: Iterable[str] | None = None) -> int:
    args = build_parser().parse_args(list(argv) if argv is not None else None)

    dimensions: int | None = None
    if args.embeddings_dimensions:
        try:
            dimensions = int(args.embeddings_dimensions)
        except ValueError:
            print(
                f"EMBEDDINGS_DIMENSIONS is not an integer: {args.embeddings_dimensions!r}",
                file=sys.stderr,
            )
            return 2

    audit_path = Path(args.audit)
    rows, audit_files, parse_errors = load_audit_rows(audit_path)
    # Step 5: the directory may carry prior runs' records.
    # Legs grade only this run's rows (seq above the floor
    # the workflow counted before boot); audit_record reads
    # the whole directory.
    graded = [row for row in rows if row_seq(row) > args.min_seq]
    logs_text = ""
    if args.logs:
        logs_path = Path(args.logs)
        if logs_path.is_file():
            logs_text = logs_path.read_text(encoding="utf-8", errors="replace")

    fleet_repos = csv_values(args.fleet_repos)
    producing_repos = csv_values(args.producing_repos)
    tool_repos = csv_values(args.tool_acquisition_repos)
    bus_item_repos = csv_values(args.bus_item_repos)

    legs: list[dict[str, Any]] = []
    if not audit_files or not rows:
        legs.append(
            leg(
                "audit_record",
                "--audit (the run's fleet-priv directory)",
                ["at least one parseable audit JSONL row"],
                {"audit_files": len(audit_files), "records": len(rows)},
                [f"no audit JSONL rows found under {audit_path}"],
            )
        )
    else:
        legs.append(
            leg(
                "audit_record",
                "--audit (the run's fleet-priv directory)",
                ["at least one parseable audit JSONL row"],
                {"audit_files": len(audit_files), "records": len(rows)},
                [],
            )
        )
        if args.run_kind == "event":
            note = (
                "Event run (--run-kind event): the run exists to do "
                "intake for the one event that woke it; pass-shaped "
                "legs are not expected."
            )
            legs.extend(
                [
                    not_expected_leg(
                        "fleet_passes",
                        "fleet.yml pass wait (--min-fleet-passes)",
                        ["fleet_pass"],
                        note,
                    ),
                    not_expected_leg(
                        "node_cycles",
                        "SDLC_FLEET_REPOS",
                        ["sdlc_cycle per configured fleet node"],
                        note,
                    ),
                    not_expected_leg(
                        "embeddings_status",
                        "EMBEDDINGS_PROVIDER / EMBEDDINGS_MODEL / EMBEDDINGS_DIMENSIONS",
                        ["embeddings_status matching every sdlc_cycle (node_id, cycle)"],
                        note,
                    ),
                    not_expected_leg(
                        "producing_core",
                        "SDLC_FLEET_PRODUCING_REPOS",
                        ["s1_task_accepted per producing node", "s1_patch_gated per producing node"],
                        note,
                    ),
                    check_dead_letter(graded, fleet_repos),
                    not_expected_leg(
                        "tool_gate",
                        "SDLC_FLEET_TOOL_ACQUISITION_REPOS",
                        ["tool_invocation per granted node"],
                        note,
                    ),
                    not_expected_leg(
                        "node_bus",
                        "SDLC_NODE_BUS=amqp (+ fleet-logs.txt for consumer startup)",
                        ["Node bus consumer startup line per fleet node (fleet-logs.txt)"],
                        note,
                    ),
                    check_dispositions(graded),
                    check_dedupe(graded),
                    check_observe(graded, args.run_kind),
                ]
            )
        else:
            legs.extend(
                [
                    check_fleet_passes(graded, args.min_fleet_passes),
                    check_node_cycles(graded, fleet_repos),
                    check_embeddings(
                        graded,
                        provider=args.embeddings_provider,
                        model=args.embeddings_model,
                        dimensions=dimensions,
                        api_key_present=args.embeddings_api_key_present,
                    ),
                    check_producing(graded, producing_repos),
                    check_dead_letter(graded, fleet_repos),
                    check_tool_gate(graded, tool_repos),
                    check_bus(
                        graded,
                        logs_text,
                        node_bus=args.node_bus,
                        fleet_repos=fleet_repos,
                        require_items=args.require_bus_items,
                        bus_item_repos=bus_item_repos,
                    ),
                    check_dispositions(graded),
                    check_dedupe(graded),
                    check_observe(graded, args.run_kind),
                ]
            )

    missing = [
        f"{entry['name']}: {item}" for entry in legs for item in entry["missing"]
    ]
    summary = {
        "verdict": "fail" if missing else "pass",
        "run_kind": args.run_kind,
        "records_total": len(rows),
        "records_this_run": len(graded),
        "records_restored": len(rows) - len(graded),
        "min_seq": args.min_seq,
        "parse_errors": parse_errors,
        "audit_files": [Path(path).name for path in audit_files],
        "legs": legs,
        "missing": missing,
    }

    if args.output:
        output_path = Path(args.output)
        try:
            output_path.parent.mkdir(parents=True, exist_ok=True)
            output_path.write_text(
                json.dumps(summary, indent=2) + "\n", encoding="utf-8"
            )
        except OSError as exc:
            # Recording the verdict is best-effort; grading the run
            # is the job.  A summary location that turns out to be
            # unwritable (the fleet's audit dir is owned by the app
            # user, not the runner) must not mask the grade itself
            # behind a traceback -- the first live dispatch
            # (run 47667183651) failed exactly that way, on a run
            # whose legs all passed.
            print(
                f"WARNING: could not write verdict summary to "
                f"{output_path}: {exc}",
                file=sys.stderr,
            )

    print(f"Fleet verdict: {summary['verdict'].upper()}")
    for entry in legs:
        print(
            f"  {entry['name']}: {entry['status']} "
            f"(looked for: {', '.join(entry['looked_for'])}) counts={entry['counts']}"
        )
        for note in entry["notes"]:
            print(f"    note: {note}")
    for item in missing:
        print(f"MISSING {item}", file=sys.stderr)
    if parse_errors:
        print(
            f"note: {parse_errors} unparseable audit line(s) ignored "
            "(the verdict step can read the log while a line is mid-append)"
        )
    return 1 if missing else 0


if __name__ == "__main__":
    raise SystemExit(main())
