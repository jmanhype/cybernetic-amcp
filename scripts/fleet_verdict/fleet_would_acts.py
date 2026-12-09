#!/usr/bin/env python3
"""Render a run's would-act entries for ledger transcription.

Proactivity spec section 5.2: in observe mode the fleet does not
act -- it records what it *would* have accepted, and those records
are transcribed into Jay's would-act ledger
(~/workspace/would-act-ledger.md) by the existing main-chat flow,
which owns the ledger file.  This script is the transcription
source: one markdown table row per would_accept disposition, in the
ledger's existing column shape (When / Chat / Would act / Mandate /
Status), so the transcriber pastes rows rather than re-deriving
them.  The trigger identity is the cross-reference key (spec
section 9.2): it appears in the Would-act text and is the same
identity the audit record and the verdict carry.

Stdlib only, like the verdict checker it ships beside.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from typing import Any, Iterable

sys.path.insert(0, str(Path(__file__).resolve().parent))

from fleet_audit import graded_rows, load_audit_rows, payload, rows_of_type

CHAT_LABEL = "cybernetic-amcp fleet (proactivity Phase 1)"


def mandate_text(entry: dict[str, Any]) -> str:
    rule = entry.get("matched_rule")
    if rule:
        return (
            f"Fleet proactivity spec (ratified 2026-12-09): rule {rule} "
            f"v{entry.get('matched_rule_version')}, rules v{entry.get('rules_version')}; "
            f"strength {entry.get('strength')}; mode observe"
        )
    return (
        "Fleet proactivity spec (ratified 2026-12-09): hint-path "
        "pre-authorization (complete s1-proof hint block); "
        f"strength {entry.get('strength')}; mode observe"
    )


def render_rows(rows: list[dict[str, Any]]) -> list[str]:
    rendered: list[str] = []
    for row in rows_of_type(rows, "fleet_trigger_disposition"):
        entry = payload(row)
        if entry.get("disposition") != "would_accept":
            continue
        category = entry.get("category")
        if isinstance(category, list) and len(category) == 2:
            repo, kind = category
        else:
            repo, kind = "-", "-"
        when = row.get("ts") or ""
        would_act = (
            f"Accept {kind} work on {repo} -- trigger {entry.get('trigger_id')}"
        )
        rendered.append(
            f"| {when} | {CHAT_LABEL} | {would_act} | {mandate_text(entry)} | recorded |"
        )
    return rendered


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Render would-act ledger rows for a fleet run."
    )
    parser.add_argument("--audit", required=True, help="Audit JSONL file or directory")
    parser.add_argument("--output", help="Write the rows markdown here")
    parser.add_argument("--min-seq", type=int, default=0)
    args = parser.parse_args(list(argv) if argv is not None else None)

    rows, _parse_errors = load_audit_rows(Path(args.audit))
    rendered = render_rows(graded_rows(rows, args.min_seq))
    text = "\n".join(rendered) + ("\n" if rendered else "")
    if args.output:
        Path(args.output).write_text(text, encoding="utf-8")
    print(text, end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
