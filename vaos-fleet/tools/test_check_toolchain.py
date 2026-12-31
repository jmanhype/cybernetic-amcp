#!/usr/bin/env python3
"""Offline tests for check_toolchain.py: stub tools only, no network."""
from __future__ import annotations

import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
PROVEN = {
    "VAOS_ERL": ("erl", "27.3.4"),
    "VAOS_ELIXIR": ("elixir", "Elixir 1.18.4 (compiled with Erlang/OTP 27)"),
    "VAOS_MIX": ("mix", "Mix 1.18.4 (compiled with Erlang/OTP 27)"),
    "VAOS_PYTHON3": ("python3", "Python 3.12.3"),
    "VAOS_CC": ("cc", "cc (stub) 13.3.0"),
    "VAOS_MAKE": ("make", "GNU Make 4.3"),
    "VAOS_POSTGRES": ("postgres", "postgres (PostgreSQL) 16.16"),
    "VAOS_GO": ("go", "go version go1.27.3 linux/amd64"),
    "VAOS_REBAR3": ("rebar3", "rebar 3.28.0 on Erlang/OTP 27"),
}


class CheckToolchainTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        (self.root / "mix-home" / "archives" / "hex-2.8.0").mkdir(parents=True)
        self.env = {k: v for k, v in os.environ.items()
                    if not k.startswith("VAOS_")}
        self.env["MIX_HOME"] = str(self.root / "mix-home")
        for var, (name, line) in PROVEN.items():
            self.env[var] = str(self.stub(name, line))

    def tearDown(self):
        self.tmp.cleanup()

    def stub(self, name, line):
        path = self.root / name
        path.write_text(f"#!/bin/sh\nprintf '%s\\n' '{line}'\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return path

    def run_checker(self, *args):
        return subprocess.run(
            [sys.executable, str(HERE / "check_toolchain.py"), *args],
            stdin=subprocess.DEVNULL, capture_output=True, text=True,
            env=self.env, timeout=60)

    def test_proven_all_strict_passes(self):
        out = self.run_checker("--all", "--strict")
        self.assertEqual(out.returncode, 0, out.stdout)
        self.assertIn("10 pass, 0 warn, 0 fail", out.stdout)

    def test_missing_required_fails(self):
        self.env["VAOS_ERL"] = str(self.root / "no-such-erl")
        out = self.run_checker()
        self.assertEqual(out.returncode, 1)
        self.assertIn("FAIL erlang-otp: not found", out.stdout)

    def test_below_declared_floor_fails(self):
        self.env["VAOS_ELIXIR"] = str(self.stub("elixir-old", "Elixir 1.17.3"))
        out = self.run_checker()
        self.assertEqual(out.returncode, 1)
        self.assertIn("FAIL elixir:", out.stdout)
        self.assertIn("below floor", out.stdout)

    def test_go_below_kernel_floor_fails(self):
        self.env["VAOS_GO"] = str(self.stub(
            "go-old", "go version go1.23.0 linux/amd64"))
        out = self.run_checker("--with-go")
        self.assertEqual(out.returncode, 1)
        self.assertIn("FAIL go:", out.stdout)

    def test_deviation_warns_by_default_and_fails_strict(self):
        self.env["VAOS_POSTGRES"] = str(self.stub(
            "pg-new", "postgres (PostgreSQL) 16.17"))
        out = self.run_checker("--with-postgres")
        self.assertEqual(out.returncode, 0, out.stdout)
        self.assertIn("WARN postgres:", out.stdout)
        out = self.run_checker("--with-postgres", "--strict")
        self.assertEqual(out.returncode, 1)
        self.assertIn("FAIL postgres:", out.stdout)

    def test_missing_cc_or_make_fails(self):
        # exqlite force_build is shipped: the C toolchain is required,
        # not conditional on a precompiler download.
        for var in ("VAOS_CC", "VAOS_MAKE"):
            saved = self.env[var]
            self.env[var] = str(self.root / "no-such-tool")
            out = self.run_checker()
            self.assertEqual(out.returncode, 1, out.stdout)
            self.env[var] = saved

    def test_raw_tool_output_and_env_are_not_printed(self):
        self.env["VAOS_ERL"] = str(self.stub("erl-noisy", "secret-shaped-noise"))
        out = self.run_checker()
        self.assertEqual(out.returncode, 1)
        self.assertNotIn("secret-shaped-noise", out.stdout + out.stderr)


if __name__ == "__main__":
    unittest.main()
