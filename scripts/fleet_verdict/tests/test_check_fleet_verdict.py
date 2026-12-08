"""Black-box tests for the fleet verdict checker.

The fixtures are compact, sanitized excerpts in the exact shape of
the real re-proof audit JSONL (run 47661938931): one object per line,
`type` plus a `payload` carrying `node_id` and friends.  Negative
cases doctor the complete fixture by dropping a record type, which
is precisely the failure mode the verdict step exists to catch -- a
leg that silently left no record while the run reported success.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve()
SCRIPT = HERE.parents[1] / "check_fleet_verdict.py"
FIXTURES = HERE.parent / "fixtures"

FLEET_REPOS = "jmanhype/cybernetic-amcp,jmanhype/amcp-s1-proof-sandbox"
PRODUCING_REPOS = "jmanhype/amcp-s1-proof-sandbox"
TOOL_REPOS = "jmanhype/amcp-s1-proof-sandbox"


def load_fixture(name: str = "complete.jsonl") -> list[dict]:
    return [
        json.loads(line)
        for line in (FIXTURES / name).read_text().splitlines()
        if line.strip()
    ]


def without_types(rows: list[dict], *types: str) -> list[dict]:
    return [row for row in rows if row.get("type") not in types]


class CheckFleetVerdictTest(unittest.TestCase):
    def run_checker(
        self,
        rows: list[dict],
        *,
        logs_text: str | None = None,
        extra_args: list[str] | None = None,
        output_path: Path | None = None,
    ) -> tuple[subprocess.CompletedProcess, dict | None]:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        audit = root / "audit.jsonl"
        audit.write_text("".join(json.dumps(row) + "\n" for row in rows))
        logs = root / "fleet-logs.txt"
        logs.write_text(
            logs_text
            if logs_text is not None
            else (FIXTURES / "complete.log").read_text()
        )
        output = output_path if output_path is not None else root / "fleet-verdict.json"
        cmd = [
            sys.executable,
            str(SCRIPT),
            "--audit",
            str(audit),
            "--logs",
            str(logs),
            "--output",
            str(output),
            "--fleet-repos",
            FLEET_REPOS,
            "--producing-repos",
            PRODUCING_REPOS,
            "--tool-acquisition-repos",
            TOOL_REPOS,
            "--node-bus",
            "amqp",
            "--embeddings-provider",
            "openai_http",
            "--embeddings-model",
            "gemini-embedding-001",
            "--embeddings-dimensions",
            "768",
            "--embeddings-api-key-present",
            "--min-fleet-passes",
            "3",
        ]
        if extra_args:
            cmd.extend(extra_args)
        result = subprocess.run(cmd, capture_output=True, text=True)
        summary = json.loads(output.read_text()) if output.exists() else None
        return result, summary

    def test_min_seq_grades_only_this_runs_rows(self):
        # Step 5 continuity: the audit directory is carried
        # across runs, so it holds the prior run's records.
        # With the floor at the prior run's head, a directory
        # containing ONLY restored rows must fail every leg
        # but audit_record -- history cannot launder a run
        # that produced nothing.
        rows = load_fixture()
        result, summary = self.run_checker(rows, extra_args=["--min-seq", "13"])
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        self.assertEqual(summary["verdict"], "fail")
        self.assertEqual(summary["records_restored"], 13)
        self.assertEqual(summary["records_this_run"], 0)
        legs = {entry["name"]: entry for entry in summary["legs"]}
        self.assertEqual(legs["audit_record"]["status"], "present")
        self.assertEqual(legs["fleet_passes"]["status"], "missing")

    def test_min_seq_two_run_directory_passes_on_the_second_run(self):
        # The same directory after a second full run: the
        # first run's rows sit below the floor, the second
        # run's above it, and the verdict grades the second.
        first = load_fixture()
        second = [dict(row, seq=row["seq"] + 13) for row in load_fixture()]
        result, summary = self.run_checker(
            first + second, extra_args=["--min-seq", "13"]
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        self.assertEqual(summary["verdict"], "pass")
        self.assertEqual(summary["records_restored"], 13)
        self.assertEqual(summary["records_this_run"], 13)

    def test_complete_fixture_passes_and_writes_summary(self):
        result, summary = self.run_checker(load_fixture())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        self.assertEqual(summary["verdict"], "pass")
        self.assertEqual(summary["missing"], [])
        legs = {entry["name"]: entry for entry in summary["legs"]}
        self.assertEqual(legs["embeddings_status"]["counts"]["available_true"], 2)
        self.assertEqual(
            legs["tool_gate"]["counts"]["sdlc/amcp-s1-proof-sandbox"][
                "tool_acquisition"
            ],
            1,
        )
        # The sandbox node was offered work (items_new: 4) and
        # gated it: its legs are expected and present, with the
        # offered count auditable from the verdict record.
        self.assertEqual(legs["producing_core"]["status"], "present")
        self.assertEqual(
            legs["producing_core"]["counts"]["sdlc/amcp-s1-proof-sandbox"][
                "items_offered"
            ],
            4,
        )
        self.assertEqual(
            legs["tool_gate"]["counts"]["sdlc/amcp-s1-proof-sandbox"][
                "items_offered"
            ],
            4,
        )
        # The standing cadence plants no bus items: the delivered-item
        # record is counted (zero here) but not required.
        self.assertEqual(
            legs["node_bus"]["counts"]["sdlc/amcp-s1-proof-sandbox"][
                "node_bus_work_item"
            ],
            0,
        )

    def test_dead_letter_records_are_surfaced_without_failing_the_run(self):
        # Fleet-governance build (2026-12-07): an item version
        # that exhausts its per-item coder attempt cap is
        # dead-lettered by its node.  The verdict surfaces the
        # quarantine -- per node, with the item named -- as an
        # informational leg; a run carrying dead letters is
        # not thereby a failed run.
        rows = load_fixture()
        rows.append(
            {
                "type": "s1_item_dead_lettered",
                "seq": 14,
                "payload": {
                    "node_id": "sdlc/amcp-s1-proof-sandbox",
                    "item_id": "issue-5",
                    "item_version": "2026-12-07T04:00:00Z",
                    "kind": "coder",
                    "attempts": 3,
                },
            }
        )
        result, summary = self.run_checker(rows)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        self.assertEqual(summary["verdict"], "pass")
        self.assertEqual(summary["missing"], [])
        legs = {entry["name"]: entry for entry in summary["legs"]}
        dead = legs["dead_letter"]
        self.assertEqual(dead["status"], "not_expected")
        sandbox = dead["counts"]["sdlc/amcp-s1-proof-sandbox"]
        self.assertEqual(sandbox["s1_item_dead_lettered"], 1)
        self.assertEqual(sandbox["items"], ["issue-5"])
        self.assertEqual(
            dead["counts"]["sdlc/cybernetic-amcp"]["s1_item_dead_lettered"], 0
        )

    def test_no_dead_letters_reports_zero_counts(self):
        result, summary = self.run_checker(load_fixture())
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        legs = {entry["name"]: entry for entry in summary["legs"]}
        dead = legs["dead_letter"]
        self.assertEqual(dead["status"], "not_expected")
        for node_counts in dead["counts"].values():
            self.assertEqual(node_counts["s1_item_dead_lettered"], 0)
            self.assertEqual(node_counts["items"], [])

    def test_drained_queue_legs_are_not_expected_and_the_run_passes(self):
        # Drained-queue build (2026-12-08): the sandbox node's
        # queue is empty -- its cycle records show it was offered
        # nothing (items_new: 0) -- so it produced nothing and
        # called no tools.  That is a healthy idle node, not a
        # silent leg: its producing_core and tool_gate legs render
        # not_expected with the reason in the counts, and the run
        # can pass.  (Before this, the drained sandbox failed
        # every standing run, including runs whose real work
        # verified.)
        rows = without_types(
            load_fixture(),
            "s1_task_accepted",
            "s1_patch_gated",
            "tool_invocation",
            "s1_tool_call",
            "tool_acquisition",
        )
        for row in rows:
            if row.get("type") == "sdlc_cycle":
                row["payload"]["items_new"] = 0
                row["payload"]["admitted"] = 0
        result, summary = self.run_checker(rows)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        self.assertEqual(summary["verdict"], "pass")
        self.assertEqual(summary["missing"], [])
        legs = {entry["name"]: entry for entry in summary["legs"]}
        for name in ("producing_core", "tool_gate"):
            entry = legs[name]
            self.assertEqual(entry["status"], "not_expected")
            self.assertFalse(entry["expected"])
            sandbox = entry["counts"]["sdlc/amcp-s1-proof-sandbox"]
            self.assertEqual(sandbox["items_offered"], 0)
            self.assertTrue(
                any("items_offered: 0" in note for note in entry["notes"]),
                entry["notes"],
            )

    def test_offered_work_with_nothing_gated_still_fails_loudly(self):
        # The other direction, and the reason the drained-queue
        # rule is drawn from the record rather than the calendar:
        # the sandbox node WAS offered work this run (items_new
        # on its cycle records) yet left no gated patch and no
        # tool acquisition.  Its legs still fail, by name, exactly
        # as before the drained-queue build.
        rows = without_types(
            load_fixture(), "s1_patch_gated", "tool_acquisition"
        )
        result, summary = self.run_checker(rows)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIsNotNone(summary)
        self.assertEqual(summary["verdict"], "fail")
        legs = {entry["name"]: entry for entry in summary["legs"]}
        for name in ("producing_core", "tool_gate"):
            entry = legs[name]
            self.assertEqual(entry["status"], "missing")
            self.assertTrue(entry["expected"])
            self.assertEqual(
                entry["counts"]["sdlc/amcp-s1-proof-sandbox"]["items_offered"],
                4,
            )
        self.assertTrue(
            any("s1_patch_gated" in item for item in summary["missing"])
        )
        self.assertTrue(
            any("tool_acquisition" in item for item in summary["missing"])
        )

    def test_unwritable_summary_path_still_grades_the_run(self):
        # Regression (run 47667183651): the first live dispatch
        # pointed --output into the app-owned audit directory, the
        # write raised PermissionError, and the checker died with a
        # traceback on a run whose legs all passed.  Recording the
        # verdict is best-effort; the grade must still land.
        with tempfile.TemporaryDirectory() as tmp:
            blocker = Path(tmp) / "blocker"
            blocker.write_text("a regular file, not a directory")
            result, summary = self.run_checker(
                load_fixture(), output_path=blocker / "fleet-verdict.json"
            )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Fleet verdict: PASS", result.stdout)
        self.assertIn("could not write verdict summary", result.stderr)
        self.assertIsNone(summary)

    def test_missing_embeddings_status_fails_and_names_the_record(self):
        rows = without_types(load_fixture(), "embeddings_status")
        result, summary = self.run_checker(rows)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(summary["verdict"], "fail")
        self.assertIn("embeddings_status", result.stderr)
        self.assertTrue(
            any("embeddings_status" in item for item in summary["missing"])
        )

    def test_missing_tool_acquisition_fails_and_names_the_record(self):
        rows = without_types(load_fixture(), "tool_acquisition")
        result, summary = self.run_checker(rows)
        self.assertEqual(result.returncode, 1)
        self.assertIn("tool_acquisition", result.stderr)
        self.assertTrue(
            any("tool_acquisition" in item for item in summary["missing"])
        )

    def test_missing_bus_startup_line_fails(self):
        result, summary = self.run_checker(load_fixture(), logs_text="")
        self.assertEqual(result.returncode, 1)
        self.assertTrue(
            any("bus consumer startup" in item for item in summary["missing"])
        )

    def test_missing_gated_patch_fails(self):
        rows = without_types(load_fixture(), "s1_patch_gated")
        result, summary = self.run_checker(rows)
        self.assertEqual(result.returncode, 1)
        self.assertTrue(
            any("s1_patch_gated" in item for item in summary["missing"])
        )

    def test_tool_leg_not_expected_without_the_grant(self):
        rows = without_types(
            load_fixture(), "tool_invocation", "s1_tool_call", "tool_acquisition"
        )
        result, summary = self.run_checker(
            rows, extra_args=["--tool-acquisition-repos", ""]
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        legs = {entry["name"]: entry for entry in summary["legs"]}
        self.assertEqual(legs["tool_gate"]["status"], "not_expected")

    def test_bus_items_required_only_when_asked(self):
        result, summary = self.run_checker(
            load_fixture(),
            extra_args=[
                "--require-bus-items",
                "--bus-item-repos",
                PRODUCING_REPOS,
            ],
        )
        self.assertEqual(result.returncode, 1)
        self.assertTrue(
            any("node_bus_work_item" in item for item in summary["missing"])
        )


if __name__ == "__main__":
    unittest.main()
