"""Shared audit-record loading for the fleet's run projections.

The digest and would-act renderers read the same audit JSONL the
verdict checker grades.  Loading matches the checker's semantics:
every parseable row under the path, unparseable lines counted and
skipped (the renderers can run while a line is mid-append).
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any


def load_audit_rows(audit_path: Path) -> tuple[list[dict[str, Any]], int]:
    if audit_path.is_file():
        files = [audit_path]
    elif audit_path.is_dir():
        files = sorted(audit_path.rglob("*.jsonl"))
    else:
        return [], 0

    rows: list[dict[str, Any]] = []
    parse_errors = 0
    for path in files:
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            if not line.strip():
                continue
            try:
                value = json.loads(line)
            except json.JSONDecodeError:
                parse_errors += 1
                continue
            if isinstance(value, dict):
                rows.append(value)
            else:
                parse_errors += 1
    return rows, parse_errors


def payload(row: dict[str, Any]) -> dict[str, Any]:
    value = row.get("payload")
    return value if isinstance(value, dict) else {}


def row_seq(row: dict[str, Any]) -> int:
    seq = row.get("seq")
    return seq if isinstance(seq, int) else 0


def rows_of_type(rows: list[dict[str, Any]], record_type: str) -> list[dict[str, Any]]:
    return [row for row in rows if row.get("type") == record_type]


def graded_rows(rows: list[dict[str, Any]], min_seq: int) -> list[dict[str, Any]]:
    """This run's rows only: the carried record holds prior runs too."""
    return [row for row in rows if row_seq(row) > min_seq]
