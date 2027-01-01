#!/usr/bin/env python3
"""Build the VAOS evidence index (EVIDENCE-INDEX.md) from the workspace store.

The fleet's closure records live in the operator workspace (~/workspace),
not in this repo: every closure recorded on `main` traces to a leg folder
on the operator machine. This index is the bridge — for each evidence item
it records the item's workspace path, its sha256 content hash, and a
pointer to where the record lives. PATHS + HASHES + POINTERS ONLY: the
index references the evidence store, it never copies file contents, and it
never carries secrets or live state.

Run it on the operator machine (the machine that holds the store):

    python3 tools/build_evidence_index.py [--store ~/workspace] [--out PATH]

Regenerate and commit the refreshed index whenever a closure lands, a leg
receipt is written, or a kit snapshot is pushed — the index is a living
bridge, not a photograph. See the generated file's header for the item
rule, the source counts, and the full regeneration procedure.

Stdlib only. Read-only against the store; the only write is the index.
"""

import argparse
import hashlib
import os
import sys
from datetime import datetime, timezone

# --------------------------------------------------------------------------
# THE ITEM RULE (kept in sync with the generated index header — edit both).
#
# An evidence item is a file meeting any of (A), (B), or (C), subject to (D).
#
# (A) Folder-root primary records: the file sits directly in the root of a
#     top-level `vaos-*/` folder under the store root, and its basename is
#     in a record family (matched case-insensitively):
#       - receipt family: `RECEIPT.md`, `RECEIPTS.md`, or `*-RECEIPT.md`;
#       - closure family: any `.md` basename containing `CLOSURE`
#         (CLOSURE-RECORD.md, RULING-CLOSURE.md, ...).
# (B) Named records (folder root, named explicitly):
#       - vaos-ruling-session-pack-2026-12-15/JAY-RULINGS-2026-12-15.md
#         (the canonical rulings file, Decisions 1-25);
#       - vaos-output-test-2026-12-31/PLAN.md
#         (the Decision 25 output-test run plan; its RECEIPT.md is caught
#         by (A) as its records land).
# (C) Seat-review machinery, at the root of `vaos-seat-review-form/`:
#     lint_bundle.py, build_delta_bundle.py, seat-call.sh, REVIEW-FORM.md,
#     and every root `.md` whose basename contains ADDENDUM or AMENDMENT.
# (D) Exclusions: `vaos-fleet-product/` (this kit) and
#     `vaos-fleet-jay-test/` (the live tree — live state, never indexed)
#     are not evidence folders. Files nested below a folder root are not
#     items, and neither are timestamped per-tick receipts at a folder
#     root (`receipt-<timestamp>.md` — e.g. the score chain's hourly
#     ticks): bulk machine records, raw seat votes, prompts, logs and
#     evidence bundles are working material the primary records cite,
#     not primary records themselves.
# --------------------------------------------------------------------------

EXCLUDED_TOPS = {"vaos-fleet-product", "vaos-fleet-jay-test"}

NAMED_RECORDS = [
    ("vaos-ruling-session-pack-2026-12-15", "JAY-RULINGS-2026-12-15.md"),
    ("vaos-output-test-2026-12-31", "PLAN.md"),
]

MACHINERY_DIR = "vaos-seat-review-form"
MACHINERY_FILES = {
    "lint_bundle.py",
    "build_delta_bundle.py",
    "seat-call.sh",
    "REVIEW-FORM.md",
}

RULE_TEXT = """\
An **evidence item** is a file meeting any of (A), (B), or (C), subject to (D).

- **(A) Folder-root primary records:** the file sits directly in the root of a
  top-level `vaos-*/` folder under the store root (`~/workspace/`), and its
  basename is in a record family (matched case-insensitively):
  - receipt family: `RECEIPT.md`, `RECEIPTS.md`, or `*-RECEIPT.md`;
  - closure family: any `.md` basename containing `CLOSURE`
    (`CLOSURE-RECORD.md`, `RULING-CLOSURE.md`, ...).
- **(B) Named records** (folder root, named explicitly):
  - `vaos-ruling-session-pack-2026-12-15/JAY-RULINGS-2026-12-15.md` — the
    canonical rulings file (Decisions 1–25);
  - `vaos-output-test-2026-12-31/PLAN.md` — the Decision 25 output-test run
    plan (its `RECEIPT.md` is caught by (A) as its records land).
- **(C) Seat-review machinery**, at the root of `vaos-seat-review-form/`:
  `lint_bundle.py`, `build_delta_bundle.py`, `seat-call.sh`, `REVIEW-FORM.md`,
  and every root `.md` whose basename contains `ADDENDUM` or `AMENDMENT`.
- **(D) Exclusions:** `vaos-fleet-product/` (this kit) and
  `vaos-fleet-jay-test/` (the live tree — live state, never indexed) are not
  evidence folders. Files nested below a folder root are not items, and
  neither are timestamped per-tick receipts at a folder root
  (`receipt-<timestamp>.md` — e.g. the score chain's hourly ticks): bulk
  machine records, raw seat votes, prompts, logs and evidence bundles are
  working material the primary records cite, not primary records
  themselves."""


def is_receipt_family(basename: str) -> bool:
    b = basename.lower()
    if not b.endswith(".md"):
        return False
    return b in ("receipt.md", "receipts.md") or b.endswith("-receipt.md")


def is_closure_family(basename: str) -> bool:
    b = basename.lower()
    return b.endswith(".md") and "closure" in b


def is_machinery(basename: str) -> bool:
    if basename in MACHINERY_FILES:
        return True
    b = basename.lower()
    return b.endswith(".md") and ("addendum" in b or "amendment" in b)


def collect_items(store: str):
    """Return (items, folders_scanned) where items is a sorted list of
    store-relative paths."""
    items = set()
    tops = sorted(
        d
        for d in os.listdir(store)
        if d.startswith("vaos-")
        and os.path.isdir(os.path.join(store, d))
        and d not in EXCLUDED_TOPS
    )
    for top in tops:
        root = os.path.join(store, top)
        for fn in sorted(os.listdir(root)):
            path = os.path.join(root, fn)
            if not os.path.isfile(path):
                continue
            if is_receipt_family(fn) or is_closure_family(fn):
                items.add(os.path.join(top, fn))
            elif top == MACHINERY_DIR and is_machinery(fn):
                items.add(os.path.join(top, fn))
    for top, fn in NAMED_RECORDS:
        if os.path.isfile(os.path.join(store, top, fn)):
            items.add(os.path.join(top, fn))
    return sorted(items), len(tops)


def sha256_of(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    kit_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap.add_argument(
        "--store",
        default=os.path.expanduser("~/workspace"),
        help="workspace store root (default: ~/workspace)",
    )
    ap.add_argument(
        "--out",
        default=os.path.join(kit_root, "EVIDENCE-INDEX.md"),
        help="index output path (default: <kit>/EVIDENCE-INDEX.md)",
    )
    args = ap.parse_args()
    store = os.path.abspath(args.store)

    rel_items, folders_scanned = collect_items(store)

    rows = []
    failures = []
    for rel in rel_items:
        full = os.path.join(store, rel)
        try:
            digest = sha256_of(full)
            size = os.path.getsize(full)
        except OSError as e:
            failures.append((rel, str(e)))
            continue
        rows.append((rel, digest, size, full))

    generated = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    out = []
    out.append("# VAOS Evidence Index")
    out.append("")
    out.append(
        "A hashed index of the VAOS fleet's evidence store. The fleet's "
        "closure records live in the operator workspace, not in this repo: "
        "every closure recorded on `main` traces to a leg folder on the "
        "operator machine. This index is the bridge — each row names one "
        "evidence item by its workspace path, its sha256 content hash, and "
        "a pointer to where the record lives. **Paths + hashes + pointers "
        "only** — the index references the evidence store; it does not copy "
        "file contents, and it carries no secrets and no live state."
    )
    out.append("")
    out.append(f"- **Generated:** {generated} (UTC)")
    out.append("- **Generator:** `vaos-fleet/tools/build_evidence_index.py`")
    out.append(f"- **Store root:** `{store}`")
    out.append(
        f"- **Source counts:** {folders_scanned} `vaos-*/` evidence folders "
        f"scanned (kit and live tree excluded, see rule (D)); "
        f"{len(rel_items)} items found under the rule; "
        f"{len(rows)} items indexed."
    )
    out.append("")
    out.append("## Item rule")
    out.append("")
    out.append(RULE_TEXT)
    out.append("")
    out.append("## Regeneration")
    out.append("")
    out.append(
        "Run on the operator machine (the machine that holds the store):"
    )
    out.append("")
    out.append("```")
    out.append("python3 vaos-fleet/tools/build_evidence_index.py")
    out.append("```")
    out.append("")
    out.append(
        "The script is read-only against the store; its only write is this "
        "file. Regenerate and commit the refreshed index **whenever a "
        "closure lands, a leg receipt is written, or a kit snapshot is "
        "pushed** — a stale index is another photograph of the past, which "
        "is the failure this file exists to end. A changed hash for an "
        "existing row means the record on disk changed after it was "
        "indexed (receipts are append-only, so a changed hash should be "
        "an append, never a rewrite — investigate any shrink)."
    )
    out.append("")
    out.append("## Index")
    out.append("")
    out.append("| # | Workspace path | sha256 | Bytes | Record lives at |")
    out.append("|---|---|---|---|---|")
    for i, (rel, digest, size, full) in enumerate(rows, 1):
        out.append(f"| {i} | `{rel}` | `{digest}` | {size} | `{full}` |")
    if failures:
        out.append("")
        out.append("## Read failures (found under the rule, not indexed)")
        out.append("")
        for rel, err in failures:
            out.append(f"- `{rel}` — {err}")
    out.append("")

    with open(args.out, "w", encoding="utf-8") as f:
        f.write("\n".join(out))

    print(
        f"folders scanned: {folders_scanned}; items found: {len(rel_items)}; "
        f"items indexed: {len(rows)}; failures: {len(failures)}"
    )
    print(f"index written: {args.out}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
