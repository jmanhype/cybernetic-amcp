#!/usr/bin/env python3
"""Render a fleet run's Digest (proactivity spec section 9).

The Digest is the fleet's only routine voice: one artifact per run
that says what the fleet did, what it decided, and the few things
that need a human -- promotions awaiting Jay, dead-lettered items,
refused work with its reasons, would-acts awaiting batch review,
and any stop in force.  It is a pure projection of the run's audit
record (rows above --min-seq), so it can always be re-rendered from
the record and never disagrees with the verdict step, which grades
the same rows.

Stdlib only, like the verdict checker it ships beside.
"""

from __future__ import annotations

import argparse
import sys
from collections import Counter
from pathlib import Path
from typing import Any, Iterable

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fleet_audit import graded_rows, load_audit_rows, payload, rows_of_type


def category_label(entry: dict[str, Any]) -> str:
    category = entry.get("category")
    if isinstance(category, list) and len(category) == 2:
        return f"{category[0]}#{category[1]}"
    return "-"


def stop_state(all_rows: list[dict[str, Any]]) -> tuple[bool, str | None]:
    """Whether a global stop stands, from the whole record.

    The stop persists across run boundaries, so this reads every
    row, not just the graded ones: the latest stop/lift record in
    the carried record decides.
    """
    events = [
        row
        for row in all_rows
        if row.get("type") in ("fleet_global_stop", "fleet_global_stop_lifted")
    ]
    if not events:
        return False, None
    last = events[-1]
    if last.get("type") == "fleet_global_stop":
        return True, payload(last).get("instruction_ref")
    return False, None


def render_digest(
    rows: list[dict[str, Any]],
    *,
    run_kind: str,
    run_id: str | None,
    all_rows: list[dict[str, Any]] | None = None,
) -> str:
    received = rows_of_type(rows, "fleet_trigger_received")
    dispositions = rows_of_type(rows, "fleet_trigger_disposition")
    passes = rows_of_type(rows, "fleet_pass")
    gated = rows_of_type(rows, "s1_patch_gated")
    dead = rows_of_type(rows, "s1_item_dead_lettered")

    lines: list[str] = []
    lines.append("# Fleet Digest")
    lines.append("")
    lines.append(f"- run kind: {run_kind}")
    if run_id:
        lines.append(f"- run id: {run_id}")
    lines.append(f"- fleet passes: {len(passes)}")
    lines.append(f"- triggers received: {len(received)}")
    lines.append("")

    lines.append("## Dispositions")
    lines.append("")
    counts = Counter(str(payload(row).get("disposition")) for row in dispositions)
    if counts:
        for name in sorted(counts):
            lines.append(f"- {name}: {counts[name]}")
    else:
        lines.append("- none")
    lines.append("")

    would = [
        payload(row)
        for row in dispositions
        if payload(row).get("disposition") == "would_accept"
    ]
    lines.append("## Would-acts awaiting batch review")
    lines.append("")
    if would:
        for entry in would:
            rule = entry.get("matched_rule") or "hint-path (no rule matched)"
            lines.append(
                f"- {entry.get('trigger_id')} -- category "
                f"{category_label(entry)}, rule {rule}, strength "
                f"{entry.get('strength')}"
            )
    else:
        lines.append("- none")
    lines.append("")

    verified = [row for row in gated if payload(row).get("status") == "verified"]
    lines.append("## Promotions awaiting Jay")
    lines.append("")
    if verified:
        for row in verified:
            entry = payload(row)
            lines.append(
                f"- node {entry.get('node_id')}: item {entry.get('item_id')} "
                "gated :verified -- promotion is a human act"
            )
    else:
        lines.append("- none")
    lines.append("")

    lines.append("## Dead-lettered items")
    lines.append("")
    if dead:
        for row in dead:
            entry = payload(row)
            lines.append(
                f"- node {entry.get('node_id')}: item {entry.get('item_id')} "
                f"(attempts {entry.get('attempts')})"
            )
    else:
        lines.append("- none")
    lines.append("")

    filtered = [
        payload(row)
        for row in dispositions
        if payload(row).get("disposition")
        in ("ignored_filtered", "deferred_to_backstop", "unavailable")
    ]
    lines.append("## Refused, deferred, unavailable")
    lines.append("")
    if filtered:
        for entry in filtered:
            lines.append(
                f"- {entry.get('trigger_id')}: {entry.get('disposition')}"
                f" ({entry.get('filter_reason') or 'no rule matched'})"
            )
    else:
        lines.append("- none")
    lines.append("")

    lines.append("## Global stop")
    lines.append("")
    in_force, ref = stop_state(all_rows if all_rows is not None else rows)
    if in_force:
        lines.append(f"- STOP IN FORCE (ref {ref})")
    else:
        lines.append("- no stop in force")
    lines.append("")
    return "\n".join(lines)


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Render a fleet run's Digest.")
    parser.add_argument("--audit", required=True, help="Audit JSONL file or directory")
    parser.add_argument("--output", help="Write the Digest markdown here")
    parser.add_argument("--min-seq", type=int, default=0)
    parser.add_argument("--run-kind", default="pass")
    parser.add_argument("--run-id", default=None)
    args = parser.parse_args(list(argv) if argv is not None else None)

    rows, _parse_errors = load_audit_rows(Path(args.audit))
    text = render_digest(
        graded_rows(rows, args.min_seq),
        run_kind=args.run_kind,
        run_id=args.run_id,
        all_rows=rows,
    )
    if args.output:
        Path(args.output).write_text(text, encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
