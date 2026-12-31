#!/usr/bin/env python3
"""Tests for generate_env.py. Run: python3 -m unittest -v test_generate_env"""
import copy
import json
import unittest
from pathlib import Path

import generate_env

EXAMPLE = Path(__file__).resolve().parent / "vaos-fleet.example.json"

def legitimate(cfg):
    """The example with every shipped placeholder replaced."""
    cfg["owner"]["github_login"] = "acme-ops"
    cfg["originators"] = ["acme-ops"]
    cfg["repos"][0]["full_name"] = "acme-ops/widgets"
    for rule in cfg["rules"]:
        rule["repo_scope"] = ["acme-ops/widgets"]
    cfg["model"].update(provider="none", model="none")
    return cfg


class GenerateEnvTest(unittest.TestCase):
    def setUp(self):
        self.cfg = legitimate(json.loads(EXAMPLE.read_text()))

    def test_legitimate_exact_env(self):
        text, errors = generate_env.generate(self.cfg)
        self.assertEqual(errors, [])
        self.assertIn("SDLC_FLEET_OWNER=acme-ops\n", text)
        self.assertIn("SDLC_FLEET_REPOS=acme-ops/widgets\n", text)
        self.assertIn(
            "SDLC_FLEET_ACCEPT_MODES='acme-ops/widgets#triage=observe,"
            "acme-ops/widgets#reviewer=observe,"
            "acme-ops/widgets#tester=observe,"
            "acme-ops/widgets#coder=observe'\n", text)
        self.assertIn("SDLC_FLEET_INTERVAL_MS=3600000\n", text)
        for absent in ("auto=", "=auto", "GITHUB_TOKEN=", "DATABASE_URL=",
                       "PGPASSWORD", "VAOS_FLEET_ADMISSION_ENABLED=",
                       "SDLC_FLEET_PRODUCING_REPOS=", "AMQP_URL=",
                       "RELEASE_DISTRIBUTION=", "RELEASE_COOKIE=",
                       "VAOS_FLEET_REMOTE_DISTRIBUTION=", "FLEET_CONTROL=",
                       "VAOS_FLEET_CONTROL_SOCKET=",
                       "VAOS_FLEET_CONTROL_SECRET_FILE="):
            self.assertNotIn(absent, text)

    def test_off_carried_unlisted_observe(self):
        cfg = copy.deepcopy(self.cfg)
        cfg["repos"][0]["categories"] = [{"kind": "coder", "mode": "off"}]
        text, errors = generate_env.generate(cfg)
        self.assertEqual(errors, [])
        self.assertIn("#coder=off", text)
        self.assertIn("#triage=observe", text)

    def test_refuses_auto(self):
        cfg = copy.deepcopy(self.cfg)
        cfg["repos"][0]["categories"][0].update(
            mode="auto", graduation_reference="r", budget_gate_proven=True)
        text, errors = generate_env.generate(cfg)
        self.assertIsNone(text)
        self.assertTrue(any("auto refused" in e for e in errors))

    def test_refuses_producing(self):
        cfg = copy.deepcopy(self.cfg)
        cfg["repos"][0]["producing"] = True
        text, errors = generate_env.generate(cfg)
        self.assertIsNone(text)
        self.assertTrue(any("producing=true refused" in e for e in errors))

    def test_refuses_enabled_flags(self):
        cfg = copy.deepcopy(self.cfg)
        cfg["admission"]["enabled"] = True
        cfg["trust_loop"]["enabled"] = True
        text, errors = generate_env.generate(cfg)
        self.assertIsNone(text)
        self.assertEqual(len([e for e in errors if "default-off" in e]), 2)

    def test_invalid_config_refused(self):
        cfg = copy.deepcopy(self.cfg)
        cfg["auto_merge"] = True
        text, errors = generate_env.generate(cfg)
        self.assertIsNone(text)
        self.assertTrue(errors)

    def test_unedited_example_refused(self):
        text, errors = generate_env.generate(json.loads(EXAMPLE.read_text()))
        self.assertIsNone(text)
        self.assertTrue(any("shipped placeholder" in e for e in errors))

    def test_bad_interval_refused(self):
        self.assertIsNone(generate_env.generate(self.cfg, 0)[0])


if __name__ == "__main__":
    unittest.main()
