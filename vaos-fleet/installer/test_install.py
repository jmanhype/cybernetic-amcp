#!/usr/bin/env python3
"""Tests for install.py. Run: python3 -m unittest -v test_install"""
import copy
import io
import json
import os
import stat
import tempfile
from unittest import mock
import unittest
from contextlib import redirect_stdout
from pathlib import Path

import install

EXAMPLE = Path(__file__).resolve().parent.parent / "config" / "vaos-fleet.example.json"

def legitimate(cfg):
    """The example with every shipped placeholder replaced."""
    cfg["owner"]["github_login"] = "acme-ops"
    cfg["originators"] = ["acme-ops"]
    cfg["repos"][0]["full_name"] = "acme-ops/widgets"
    for rule in cfg["rules"]:
        rule["repo_scope"] = ["acme-ops/widgets"]
    cfg["model"].update(provider="none", model="none")
    return cfg

import tempfile as _tf
_legit_dir = _tf.mkdtemp(prefix="vaos-legit-")
LEGIT = Path(_legit_dir) / "cfg.json"
LEGIT.write_text(json.dumps(legitimate(json.loads(EXAMPLE.read_text()))))


class InstallTest(unittest.TestCase):
    def run_install(self, cfg_path, root, *extra):
        out = io.StringIO()
        with redirect_stdout(out):
            code = install.main([str(cfg_path), "--root", str(root), *extra])
        return code, out.getvalue()

    def test_dry_run_creates_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            code, out = self.run_install(LEGIT, tmp)
            self.assertEqual(code, 0)
            self.assertIn("would create", out)
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_apply_creates_state_dirs_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            code, _ = self.run_install(LEGIT, tmp, "--apply")
            self.assertEqual(code, 0)
            for rel in install.STATE_DIRS:
                self.assertTrue((Path(tmp) / rel).is_dir(), rel)

    def test_fresh_install_refuses_auto_category(self):
        cfg = legitimate(json.loads(EXAMPLE.read_text()))
        cat = cfg["repos"][0]["categories"][1]
        cat.update(mode="auto", graduation_reference="ruling", budget_gate_proven=True)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cfg.json"
            path.write_text(json.dumps(cfg))
            code, out = self.run_install(path, tmp, "--apply")
            self.assertEqual(code, 1)
            self.assertIn("starts in observe", out)

    def test_fresh_install_refuses_enabled_flags(self):
        cfg = legitimate(json.loads(EXAMPLE.read_text()))
        cfg["admission"]["enabled"] = True
        cfg["trust_loop"]["enabled"] = True
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cfg.json"
            path.write_text(json.dumps(cfg))
            code, out = self.run_install(path, tmp, "--apply")
            self.assertEqual(code, 1)
            self.assertIn("starts default-off", out)

    def test_model_key_presence_wording(self):
        name = "VAOS_FLEET_MODEL_API_KEY"
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.dict(os.environ, {}, clear=False):
                os.environ.pop(name, None)
                _, out = self.run_install(LEGIT, tmp)
                self.assertIn(f"{name}: absent", out)
                os.environ[name] = ""
                _, out = self.run_install(LEGIT, tmp)
                self.assertIn(f"{name}: absent", out)
                os.environ[name] = "placeholder-not-a-secret"
                _, out = self.run_install(LEGIT, tmp)
                self.assertIn(f"{name}: present", out)
                self.assertNotIn("placeholder-not-a-secret", out)

    def test_apply_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.run_install(LEGIT, tmp, "--apply")[0], 0)
            self.assertEqual(self.run_install(LEGIT, tmp, "--apply")[0], 0)

    def test_unedited_example_stops_and_creates_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            code, out = self.run_install(EXAMPLE, tmp, "--apply")
            self.assertEqual(code, 1)
            self.assertIn("shipped placeholder", out)
            self.assertEqual(list(Path(tmp).iterdir()), [])

    def test_invalid_config_stops(self):
        cfg = legitimate(json.loads(EXAMPLE.read_text()))
        cfg["auto_merge"] = True
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cfg.json"
            path.write_text(json.dumps(cfg))
            code, out = self.run_install(path, tmp)
            self.assertEqual(code, 1)
            self.assertIn("non-configurable", out)

    def test_apply_generates_control_secret_0600_never_printed(self):
        with tempfile.TemporaryDirectory() as tmp:
            code, out = self.run_install(LEGIT, tmp, "--apply")
            self.assertEqual(code, 0)
            secret = Path(tmp) / install.CONTROL_SECRET
            self.assertTrue(secret.is_file())
            self.assertEqual(stat.S_IMODE(secret.stat().st_mode), 0o600)
            self.assertEqual(
                stat.S_IMODE((Path(tmp) / "state/control").stat().st_mode), 0o700)
            value = secret.read_text().strip()
            self.assertGreaterEqual(len(value), 32)
            self.assertNotIn(value, out)

    def test_control_secret_never_overwritten(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.run_install(LEGIT, tmp, "--apply")[0], 0)
            secret = Path(tmp) / install.CONTROL_SECRET
            before = secret.read_bytes()
            code, out = self.run_install(LEGIT, tmp, "--apply")
            self.assertEqual(code, 0)
            self.assertIn("never overwritten", out)
            self.assertEqual(secret.read_bytes(), before)

    def test_open_control_secret_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(self.run_install(LEGIT, tmp, "--apply")[0], 0)
            (Path(tmp) / install.CONTROL_SECRET).chmod(0o644)
            code, out = self.run_install(LEGIT, tmp, "--apply")
            self.assertEqual(code, 1)
            self.assertIn("chmod 600", out)


    def test_apply_state_dirs_exact_0700_under_setgid_parent(self):
        # Rehearsal 6: setgid parent + umask 0007 left
        # state/{audit,evidence,digest} at 2770. Every kit state
        # directory must end exactly 0700, including a
        # pre-existing wider one on a re-run.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            root.chmod(0o2770)
            (root / "state/audit").mkdir(parents=True)
            (root / "state/audit").chmod(0o2770)
            old = os.umask(0o007)
            try:
                code, _ = self.run_install(LEGIT, tmp, "--apply")
            finally:
                os.umask(old)
            self.assertEqual(code, 0)
            for rel in install.STATE_DIRS:
                self.assertEqual(
                    stat.S_IMODE((root / rel).stat().st_mode), 0o700, rel)
            self.assertEqual(stat.S_IMODE(
                (root / install.CONTROL_SECRET).stat().st_mode), 0o600)

if __name__ == "__main__":
    unittest.main()
