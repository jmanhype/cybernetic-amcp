"""Tests for the fleet proactivity verdict legs and projections.

Covers check_fleet_verdict.py's proactivity legs
(disposition_completeness, dedupe_integrity, observe_integrity,
--run-kind event), fleet_digest.py, and fleet_would_acts.py --
black-box, driving the scripts the way the workflow does.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve()
VERDICT_DIR = HERE.parents[1]
CHECKER = VERDICT_DIR / "check_fleet_verdict.py"
DIGEST = VERDICT_DIR / "fleet_digest.py"
WOULD_ACTS = VERDICT_DIR / "fleet_would_acts.py"

sys.path.insert(0, str(VERDICT_DIR))

T1 = "fleet:v1:jmanhype/recastroom-studio:issues:7:2026-12-09T01:00:00Z"
T2 = "fleet:v1:jmanhype/recastroom-studio:issues:8:2026-12-09T01:00:00Z"


def row(seq: int, record_type: str, **payload) -> dict:
    return {"seq": seq, "ts": "2026-12-09T19:00:00Z", "type": record_type, "payload": payload}


def received(seq: int, trigger_id: str) -> dict:
    return row(seq, "fleet_trigger_received", trigger_id=trigger_id)


def disposition(seq: int, trigger_id: str, disp: str, **extra) -> dict:
    base = {
        "trigger_id": trigger_id,
        "disposition": disp,
        "matched_rule": "hinted-issue-intake",
        "matched_rule_version": 1,
        "rules_version": 1,
        "category": ["jmanhype/recastroom-studio", "coder"],
        "accept_mode": "observe",
        "effective_mode": "observe",
        "strength": "explicit",
    }
    base.update(extra)
    return row(seq, "fleet_trigger_disposition", **base)


def write_audit(directory: Path, rows: list[dict]) -> Path:
    path = directory / "audit.jsonl"
    path.write_text(
        "".join(json.dumps(entry) + "\n" for entry in rows), encoding="utf-8"
    )
    return path


def run_checker(audit: Path, *extra: str) -> tuple[int, dict]:
    output = audit.parent / "verdict.json"
    proc = subprocess.run(
        [
            sys.executable,
            str(CHECKER),
            "--audit",
            str(audit),
            "--output",
            str(output),
            "--min-fleet-passes",
            "0",
            *extra,
        ],
        capture_output=True,
        text=True,
    )
    summary = json.loads(output.read_text(encoding="utf-8")) if output.exists() else {}
    return proc.returncode, summary


def leg_by_name(summary: dict, name: str) -> dict:
    return next(entry for entry in summary["legs"] if entry["name"] == name)


class EventRunVerdictTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_clean_event_run_passes_with_pass_legs_not_expected(self) -> None:
        audit = write_audit(
            self.dir, [received(1, T1), disposition(2, T1, "would_accept")]
        )
        code, summary = run_checker(audit, "--run-kind", "event")
        self.assertEqual(code, 0, summary)
        self.assertEqual(summary["verdict"], "pass")
        self.assertEqual(leg_by_name(summary, "fleet_passes")["status"], "not_expected")
        self.assertEqual(
            leg_by_name(summary, "disposition_completeness")["status"], "present"
        )
        counts = leg_by_name(summary, "disposition_completeness")["counts"]
        self.assertEqual(counts["would_accept"], 1)

    def test_missing_disposition_fails(self) -> None:
        audit = write_audit(self.dir, [received(1, T1)])
        code, summary = run_checker(audit, "--run-kind", "event")
        self.assertEqual(code, 1)
        self.assertEqual(
            leg_by_name(summary, "disposition_completeness")["status"], "missing"
        )

    def test_double_disposition_fails_completeness_and_dedupe(self) -> None:
        audit = write_audit(
            self.dir,
            [
                received(1, T1),
                disposition(2, T1, "would_accept"),
                disposition(3, T1, "would_accept"),
            ],
        )
        code, summary = run_checker(audit, "--run-kind", "event")
        self.assertEqual(code, 1)
        self.assertEqual(leg_by_name(summary, "dedupe_integrity")["status"], "missing")

    def test_duplicate_disposition_is_healthy(self) -> None:
        # A redelivery is received again and resolves to
        # `duplicate`: two receipts, two dispositions, one
        # decision.
        audit = write_audit(
            self.dir,
            [
                received(1, T1),
                disposition(2, T1, "would_accept"),
                received(3, T1),
                disposition(4, T1, "duplicate"),
            ],
        )
        code, summary = run_checker(audit, "--run-kind", "event")
        self.assertEqual(code, 0, summary)

    def test_event_run_with_an_admission_fails_observe_integrity(self) -> None:
        audit = write_audit(
            self.dir,
            [
                received(1, T1),
                disposition(2, T1, "would_accept"),
                row(
                    3,
                    "s1_task_accepted",
                    node_id="sdlc/recastroom-studio",
                    item_id="issue-7",
                    item_version="v1",
                ),
            ],
        )
        code, summary = run_checker(audit, "--run-kind", "event")
        self.assertEqual(code, 1)
        self.assertEqual(leg_by_name(summary, "observe_integrity")["status"], "missing")

    def test_accepted_disposition_without_auto_fails(self) -> None:
        audit = write_audit(
            self.dir, [received(1, T1), disposition(2, T1, "accepted")]
        )
        code, summary = run_checker(audit, "--run-kind", "event")
        self.assertEqual(code, 1)
        self.assertEqual(leg_by_name(summary, "observe_integrity")["status"], "missing")

    def test_attempt_cap_breach_fails_dedupe(self) -> None:
        rows = [received(1, T1), disposition(2, T1, "would_accept")]
        for index in range(4):
            rows.append(
                row(
                    10 + index,
                    "s1_task_accepted",
                    node_id="sdlc/recastroom-studio",
                    item_id="issue-7",
                    item_version="v1",
                )
            )
        audit = write_audit(self.dir, rows)
        code, summary = run_checker(audit, "--run-kind", "pass")
        self.assertEqual(code, 1)
        self.assertEqual(leg_by_name(summary, "dedupe_integrity")["status"], "missing")


class ProducingMixTest(unittest.TestCase):
    """producing_core / tool_gate work-mix treatment.

    Only coder work gates a patch and only tool work invokes;
    a node whose accepted mix held neither must not fail the
    run (live proof: run 48398139371), while coder work that
    gated nothing still fails loudly.
    """

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def _run(self, rows: list[dict]) -> tuple[int, dict]:
        audit = write_audit(self.dir, rows)
        return run_checker(
            audit,
            "--fleet-repos",
            "jmanhype/amcp-s1-proof-sandbox",
            "--producing-repos",
            "jmanhype/amcp-s1-proof-sandbox",
            "--tool-acquisition-repos",
            "jmanhype/amcp-s1-proof-sandbox",
        )

    def _cycle(self, seq: int, items_new: int) -> dict:
        return row(
            seq,
            "sdlc_cycle",
            node_id="sdlc/amcp-s1-proof-sandbox",
            items_new=items_new,
        )

    def _accepted(self, seq: int, kind: str) -> dict:
        return row(
            seq,
            "s1_task_accepted",
            node_id="sdlc/amcp-s1-proof-sandbox",
            item_id="issue-5",
            item_version="v1",
            kind=kind,
        )

    def test_non_coder_mix_does_not_fail(self) -> None:
        code, summary = self._run(
            [self._cycle(1, 2), self._accepted(2, "reviewer"), self._accepted(3, "tool"),
             row(4, "tool_invocation", node_id="sdlc/amcp-s1-proof-sandbox"),
             row(5, "s1_tool_call", node_id="sdlc/amcp-s1-proof-sandbox"),
             row(6, "tool_acquisition", node_id="sdlc/amcp-s1-proof-sandbox")]
        )
        self.assertEqual(code, 0, summary)
        entry = leg_by_name(summary, "producing_core")
        self.assertEqual(entry["status"], "not_expected")
        self.assertEqual(entry["counts"]["sdlc/amcp-s1-proof-sandbox"]["coder_accepted"], 0)

    def test_coder_work_without_a_gate_still_fails(self) -> None:
        code, summary = self._run(
            [self._cycle(1, 1), self._accepted(2, "coder")]
        )
        self.assertEqual(code, 1)
        self.assertEqual(leg_by_name(summary, "producing_core")["status"], "missing")

    def test_offered_but_nothing_accepted_still_fails(self) -> None:
        code, summary = self._run([self._cycle(1, 3)])
        self.assertEqual(code, 1)
        self.assertEqual(leg_by_name(summary, "producing_core")["status"], "missing")


class ProjectionsTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = Path(self.tmp.name)
        self.audit = write_audit(
            self.dir,
            [
                received(1, T1),
                disposition(2, T1, "would_accept"),
                received(3, T2),
                disposition(4, T2, "ignored_filtered", filter_reason="sender_not_jay"),
                row(5, "fleet_global_stop", instruction_ref="ref-9"),
            ],
        )

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def test_digest_renders_dispositions_would_acts_and_stop(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(DIGEST), "--audit", str(self.audit)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("would_accept: 1", proc.stdout)
        self.assertIn(T1, proc.stdout)
        self.assertIn("STOP IN FORCE", proc.stdout)
        self.assertIn("sender_not_jay", proc.stdout)

    def test_would_acts_renders_one_ledger_row(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(WOULD_ACTS), "--audit", str(self.audit)],
            capture_output=True,
            text=True,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        lines = [line for line in proc.stdout.splitlines() if line.strip()]
        self.assertEqual(len(lines), 1)
        self.assertIn(T1, lines[0])
        self.assertIn("hinted-issue-intake", lines[0])
        self.assertTrue(lines[0].endswith("| recorded |"))


if __name__ == "__main__":
    unittest.main()
