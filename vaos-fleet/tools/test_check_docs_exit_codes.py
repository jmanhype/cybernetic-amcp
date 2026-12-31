#!/usr/bin/env python3
"""Offline tests for check_docs_exit_codes.py.

Stubs and disposable directories only: no daemon, Postgres,
network, GitHub, systemd, or privileged command is touched. The
shipped-docs test is the harness itself (a few seconds of stub
calls); the rest are registry, safety-scan, and mutation tests.
"""
from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import check_docs_exit_codes as harness  # noqa: E402


def copied_docs(directory, mutate=None):
    root = Path(directory)
    for name in harness.DEFAULT_DOCS:
        text = (ROOT / name).read_text()
        if mutate:
            text = mutate(name, text)
        (root / name).write_text(text)
    return root


def shipped(block_id):
    for _doc, _line, entry, text, error in harness.load(ROOT):
        if entry and entry[0] == block_id:
            assert not error, error
            return entry, text
    raise AssertionError(block_id)


class HarnessTest(unittest.TestCase):
    def test_shipped_docs_pass(self):
        lines = []
        self.assertEqual(0, harness.run_harness(ROOT, emit=lines.append),
                         "\n".join(lines))
        self.assertIn("46 block(s), 18 executed, 28 refused", lines[-1])
        self.assertIn("0 fail", lines[-1])
        self.assertTrue(any("run-shutdown/success-clean-stderr" in line
                            for line in lines))

    def test_registry_is_complete_and_honest(self):
        rows = harness.load(ROOT)
        self.assertEqual(46, len(rows))
        self.assertEqual([], [row[4] for row in rows if row[4]])
        for _doc, _line, entry, _text, _error in rows:
            block_id, _anchor, tools, reason = entry
            if tools is None:
                self.assertTrue(reason, block_id)     # refused, with why
                self.assertNotIn(block_id, harness.SCENARIOS)
            else:
                self.assertTrue(harness.SCENARIOS[block_id](), block_id)

    def test_unregistered_block_fails_and_is_not_run(self):
        with tempfile.TemporaryDirectory() as directory:
            root = copied_docs(directory, lambda name, text: text + (
                "\n```sh\ncat > harness-must-not-run\n```\n"
                if name == "RUN.md" else ""))
            lines = []
            self.assertEqual(1, harness.run_harness(
                root, list_only=True, emit=lines.append))
            self.assertTrue(any("unregistered block" in line
                                and "not run" in line for line in lines))
            self.assertFalse((root / "harness-must-not-run").exists())

    def test_anchor_mismatch_and_missing_block_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            root = copied_docs(directory, lambda name, text: text.replace(
                "shutdown confirmed", "shutdown maybe")
                if name == "RUN.md" else text)
            lines = []
            self.assertEqual(1, harness.run_harness(
                root, list_only=True, emit=lines.append))
            self.assertTrue(any("run-shutdown" in line for line in lines))

    def test_safety_scan_denies_the_dangerous_shapes(self):
        cases = [
            "sudo apt-get update",
            "docker run postgres:16",
            "curl https://example.invalid/x",
            "pg_dump vaos_fleet",
            "rm -rf state",
            "cat /etc/passwd",
            "cat ../outside",
            "eval \"$x\"",
            ". ./other.sh",
            "python3 -c 'import os; os.system(\"id\")'",
            "awk '{system(\"id\")}' file",
            "find state -exec rm {} +",
            "$REL/bin/run-once-please",
            "git push",
        ]
        for text in cases:
            self.assertTrue(harness.safety_errors("run-anchor", text), text)
        # The shipped executed blocks, and only their named stubs.
        for _doc, _line, entry, text, _error in harness.load(ROOT):
            if entry and entry[2] is not None:
                self.assertEqual([], harness.safety_errors(entry[0], text),
                                 entry[0])
        self.assertTrue(harness.safety_errors(
            "run-anchor", "sudo systemctl stop vaos-fleet"))
        self.assertEqual([], harness.safety_errors(
            "run-systemd-stop", "sudo systemctl stop vaos-fleet"))

    def test_unsafe_executed_block_is_refused_by_the_runner(self):
        with tempfile.TemporaryDirectory() as directory:
            root = copied_docs(directory, lambda name, text: text.replace(
                "$REL/bin/fleet-control anchor\n",
                "$REL/bin/fleet-control anchor\ncurl https://example.invalid\n", 1)
                if name == "RUN.md" else text)
            lines = []
            self.assertEqual(1, harness.run_harness(
                root, list_only=True, emit=lines.append))
            self.assertTrue(any("unsafe, not run" in line for line in lines))

    def test_shutdown_success_stderr_regression_is_caught(self):
        # Rehearsal 12's minor, reintroduced: the silent-socket probe
        # unredirected. The exit code is still 0; the harness must
        # fail it for the ERROR line on stderr.
        entry, text = shipped("run-shutdown")
        self.assertIn("fleet-control status >/dev/null 2>&1", text)
        mutated = text.replace(" >/dev/null 2>&1", "")
        scenario = harness.scenarios_shutdown()[0]
        with tempfile.TemporaryDirectory(dir="/var/tmp") as directory:
            problem = harness.run_scenario(
                Path(directory), entry, mutated, scenario)
        self.assertIn("stderr not clean", problem)

    def test_readiness_masked_failure_regression_is_caught(self):
        entry, text = shipped("run-readiness")
        mutated = text.replace("\n  false\n", "\n")
        self.assertNotEqual(text, mutated)
        scenario = [s for s in harness.scenarios_readiness()
                    if s.name == "not-ready-with-log"][0]
        with tempfile.TemporaryDirectory(dir="/var/tmp") as directory:
            problem = harness.run_scenario(
                Path(directory), entry, mutated, scenario)
        self.assertIn("rc=0", problem)

    def test_closed_path_and_stub_discipline(self):
        entry, _text = shipped("run-anchor")
        # Even bypassing the scan, an unregistered external command
        # is not on PATH to be found.
        scenario = harness.Scenario(
            "closed-path", "nonzero", lambda c: None,
            lambda c, r: harness.need("not found" in r.stderr, r.stderr))
        with tempfile.TemporaryDirectory(dir="/var/tmp") as directory:
            self.assertEqual("", harness.run_scenario(
                Path(directory), entry, "curl --version", scenario))
            # Unscripted and exhausted stub calls exit 99.
            stub = Path(directory) / "fleet-control"
            harness.write_stub(stub, "fleet-control",
                               {"status": [(0, "{}\n", "")]},
                               Path(directory) / "log")
            self.assertEqual(99, subprocess.run(
                [str(stub), "shutdown"], capture_output=True).returncode)
            self.assertEqual(0, subprocess.run(
                [str(stub), "status"], capture_output=True).returncode)
            self.assertEqual(99, subprocess.run(
                [str(stub), "status"], capture_output=True).returncode)
            # The sudo stub dispatches only to systemctl.
            sudo = Path(directory) / "sudo"
            harness.write_sudo_stub(sudo, Path(directory) / "log")
            self.assertEqual(99, subprocess.run(
                [str(sudo), "apt-get", "update"],
                capture_output=True).returncode)


if __name__ == "__main__":
    unittest.main()
