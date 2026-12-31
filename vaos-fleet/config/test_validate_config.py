#!/usr/bin/env python3
"""Tests for validate_config.py. Run: python3 -m unittest -v test_validate_config"""
import copy
import json
import unittest
from pathlib import Path

from validate_config import validate

EXAMPLE = json.loads((Path(__file__).parent / "vaos-fleet.example.json").read_text())



def legitimate(cfg):
    """The example with every shipped placeholder replaced."""
    cfg["owner"]["github_login"] = "acme-ops"
    cfg["originators"] = ["acme-ops"]
    cfg["repos"][0]["full_name"] = "acme-ops/widgets"
    for rule in cfg["rules"]:
        rule["repo_scope"] = ["acme-ops/widgets"]
    cfg["model"].update(provider="none", model="none")
    return cfg

def fresh():
    return legitimate(copy.deepcopy(EXAMPLE))


class ValidateConfigTest(unittest.TestCase):
    def assertRejected(self, cfg, needle):
        errors = validate(cfg)
        self.assertTrue(any(needle in e for e in errors), f"{needle!r} not in {errors}")

    def test_legitimate_config_is_valid(self):
        self.assertEqual(validate(fresh()), [])

    def test_unedited_example_rejected(self):
        errors = validate(copy.deepcopy(EXAMPLE))
        self.assertTrue(errors)
        self.assertTrue(all("shipped placeholder" in e for e in errors), errors)

    def test_each_placeholder_rejected_alone(self):
        cases = []
        cfg = fresh(); cfg["owner"]["github_login"] = "Example-Owner"; cfg["originators"] = ["Example-Owner"]; cases.append(cfg)
        for login in ("your-login", "owner-login"):
            cfg = fresh(); cfg["owner"]["github_login"] = login; cfg["originators"] = [login]; cases.append(cfg)
        cfg = fresh(); cfg["repos"][0]["full_name"] = "example-owner/other"
        for r in cfg["rules"]: r["repo_scope"] = ["example-owner/other"]
        cases.append(cfg)
        cfg = fresh(); cfg["model"]["provider"] = "example-provider"; cases.append(cfg)
        cfg = fresh(); cfg["model"]["model"] = "EXAMPLE-MODEL"; cases.append(cfg)
        for cfg in cases:
            self.assertRejected(cfg, "shipped placeholder")

    def test_real_owner_example_repo_name_passes(self):
        cfg = fresh(); cfg["repos"][0]["full_name"] = "acme-ops/example-repo"
        for r in cfg["rules"]: r["repo_scope"] = ["acme-ops/example-repo"]
        self.assertEqual(validate(cfg), [])

    def test_every_category_defaults_to_observe_in_example(self):
        modes = [c["mode"] for r in EXAMPLE["repos"] for c in r["categories"]]
        self.assertEqual(set(modes), {"observe"})

    def test_auto_merge_key_rejected_even_when_false(self):
        cfg = fresh(); cfg["auto_merge"] = False
        self.assertRejected(cfg, "non-configurable")

    def test_nested_invariant_key_rejected(self):
        cfg = fresh(); cfg["repos"][0]["global_stop"] = True
        self.assertRejected(cfg, "non-configurable")

    def test_invariants_block_rejected(self):
        cfg = fresh(); cfg["invariants"] = {"human_only_promotion": True}
        self.assertRejected(cfg, "non-configurable")

    def test_secret_value_rejected(self):
        cfg = fresh(); cfg["model"]["api_key"] = "not-a-real-key"
        self.assertRejected(cfg, "secret values are forbidden")

    def test_api_key_env_must_be_a_name_not_a_value(self):
        cfg = fresh(); cfg["model"]["api_key_env"] = "sk-lowercase-value"
        self.assertRejected(cfg, "api_key_env")

    def test_second_originator_rejected(self):
        cfg = fresh(); cfg["originators"].append("someone-else")
        self.assertRejected(cfg, "sole human originator")

    def test_bot_originator_rejected(self):
        cfg = fresh(); cfg["originators"] = ["dependabot[bot]"]
        self.assertRejected(cfg, "sole human originator")

    def test_unknown_top_level_key_rejected(self):
        cfg = fresh(); cfg["surprise"] = 1
        self.assertRejected(cfg, "unknown top-level")

    def test_unknown_kind_rejected(self):
        cfg = fresh(); cfg["repos"][0]["categories"][0]["kind"] = "deployer"
        self.assertRejected(cfg, "kind")

    def test_auto_without_graduation_ruling_rejected(self):
        cfg = fresh(); cfg["repos"][0]["categories"][1]["mode"] = "auto"
        self.assertRejected(cfg, "graduation_reference")

    def test_auto_with_ruling_and_proven_budget_gate_accepted(self):
        cfg = fresh()
        cat = cfg["repos"][0]["categories"][1]
        cat.update(mode="auto", graduation_reference="owner ruling 2026-01-01, repo x reviewer",
                   budget_gate_proven=True)
        self.assertEqual(validate(cfg), [])

    def test_per_task_budget_cannot_exceed_daily(self):
        cfg = fresh(); cfg["budgets"]["per_task_tokens"] = cfg["budgets"]["daily_tokens"] + 1
        self.assertRejected(cfg, "per_task_tokens")

    def test_zero_budget_rejected(self):
        cfg = fresh(); cfg["budgets"]["daily_coder_tasks"] = 0
        self.assertRejected(cfg, "daily_coder_tasks")

    def test_observe_window_under_14_days_rejected(self):
        cfg = fresh(); cfg["observe"]["window_days"] = 3
        self.assertRejected(cfg, "window_days")

    def test_repo_url_instead_of_full_name_rejected(self):
        cfg = fresh(); cfg["repos"][0]["full_name"] = "https://github.com/example-owner/example-repo"
        self.assertRejected(cfg, "full_name")

    def test_rule_scope_must_be_configured_repo(self):
        cfg = fresh(); cfg["rules"][0]["repo_scope"] = ["acme-ops/not-configured"]
        self.assertRejected(cfg, "not a configured repo")

    def test_fixed_kind_must_be_allowed(self):
        cfg = fresh(); cfg["rules"][1]["kind_mode"] = "fixed:coder"
        self.assertRejected(cfg, "not in allowed_kinds")

    def test_duplicate_repo_rejected(self):
        cfg = fresh(); cfg["repos"].append(copy.deepcopy(cfg["repos"][0]))
        self.assertRejected(cfg, "duplicate repo")

    def test_admission_and_trust_loop_must_match(self):
        cfg = fresh(); cfg["admission"]["enabled"] = True
        self.assertRejected(cfg, "enabled together")
        cfg = fresh(); cfg["trust_loop"]["enabled"] = True
        self.assertRejected(cfg, "enabled together")

    def test_all_stream_flags_off_in_example(self):
        for flag in ("admission", "trust_loop", "github_mcp", "webhook"):
            self.assertIs(EXAMPLE[flag]["enabled"], False)


if __name__ == "__main__":
    unittest.main()
