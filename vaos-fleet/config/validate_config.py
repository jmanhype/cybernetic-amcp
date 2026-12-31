#!/usr/bin/env python3
"""Validate a VAOS Fleet buyer config. Python standard library only.

This is a skeleton validator for the product package. It checks the
config *surface* only; it does not contact GitHub, a model provider,
or any fleet process, and it grants no authority to act.

Constitutional invariants are not configuration. If a config tries to
name one -- even with the "safe" value -- validation fails. That is
deliberate: a key that exists can be flipped.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

SCHEMA_VERSION = 1
KINDS = {"triage", "reviewer", "tester", "coder"}
MODES = {"off", "observe", "auto"}
CADENCES = {"daily", "weekdays", "weekly"}
CHANNELS = {"file", "email", "whatsapp"}
TOP_LEVEL = {
    "schema_version", "owner", "originators", "repos", "rules",
    "budgets", "digest", "model", "admission", "trust_loop", "github_mcp",
    "webhook", "observe",
}
# Non-configurable invariants (blueprint section 5; proactivity
# exclusions E1-E5). Presence anywhere in the document is an error.
INVARIANT_KEYS = {
    "invariants", "human_only_promotion", "promotion", "merge_policy",
    "auto_merge", "auto_pr", "auto_pull_request", "open_pull_requests",
    "append_only_ratchet", "ratchet_mutable", "ratchet_editable",
    "consistency_gate", "exact_or_refused_restore", "restore_policy",
    "global_stop", "mandate_revalidation", "allow_bots",
    "bot_originators", "allow_senderless", "senderless",
    "executor_as_operator", "run_as_os_user",
}
# Secret values never live in config. Only an env-var *name* may appear.
SECRET_KEYS = {
    "api_key", "token", "access_token", "secret", "password",
    "private_key", "credential", "credentials", "pat",
}
REPO_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?/[A-Za-z0-9._-]+$")
LOGIN_RE = re.compile(r"^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$")
ENV_RE = re.compile(r"^[A-Z_][A-Z0-9_]*$")
# Exact shipped placeholders, matched case-insensitively (GitHub
# logins are case-insensitive). This is the whole set -- no
# substring or "looks like an example" rule, so a real owner with
# a repo literally named "example-repo" still validates:
#   logins (owner, originator, or a repo's owner segment):
#     example-owner (example config), your-login (webhook README),
#     owner-login (production-admission doc)
#   model.provider: example-provider; model.model: example-model
# The unedited example therefore fails validation, env generation
# and the installer (both call validate()); production boot refuses
# the same logins hand-set in env, plus reserved example.com/.net/
# .org kernel hosts (Cybernetic.BootGate / Trust.ProductionConfig).
PLACEHOLDER_LOGINS = {"example-owner", "your-login", "owner-login"}
PLACEHOLDER_MODEL = {"provider": "example-provider", "model": "example-model"}


def _placeholder_login(value):
    return isinstance(value, str) and value.lower() in PLACEHOLDER_LOGINS


def _placeholder_repo(value):
    # Only the owner segment: "example-owner/anything" is the shipped
    # placeholder account; "real-owner/example-repo" is legitimate.
    return isinstance(value, str) and "/" in value and _placeholder_login(value.split("/", 1)[0])


def _walk(node, path="$"):
    if isinstance(node, dict):
        for key, value in node.items():
            yield f"{path}.{key}", key, value
            yield from _walk(value, f"{path}.{key}")
    elif isinstance(node, list):
        for i, value in enumerate(node):
            yield from _walk(value, f"{path}[{i}]")


def _pos_int(errors, obj, key, where):
    value = obj.get(key) if isinstance(obj, dict) else None
    if not isinstance(value, int) or isinstance(value, bool) or value <= 0:
        errors.append(f"{where}.{key}: must be a positive integer")
        return None
    return value


def validate(cfg):
    """Return a list of error strings; empty means valid."""
    errors = []
    if not isinstance(cfg, dict):
        return ["$: config must be a JSON object"]

    for path, key, _ in _walk(cfg):
        if key in INVARIANT_KEYS:
            errors.append(f"{path}: invariant {key!r} is non-configurable and must not be present")
        if key in SECRET_KEYS:
            errors.append(f"{path}: secret values are forbidden in config; reference an env var name instead")

    unknown = sorted(set(cfg) - TOP_LEVEL)
    if unknown:
        errors.append(f"$: unknown top-level keys: {', '.join(unknown)}")
    if cfg.get("schema_version") != SCHEMA_VERSION:
        errors.append(f"$.schema_version: must be {SCHEMA_VERSION}")

    owner = cfg.get("owner") or {}
    login = owner.get("github_login") if isinstance(owner, dict) else None
    if not isinstance(login, str) or not LOGIN_RE.match(login):
        errors.append("$.owner.github_login: must be a plain GitHub login (no bot/app suffix)")
    elif _placeholder_login(login):
        errors.append("$.owner.github_login: shipped placeholder "
                      f"{login!r}; replace it with your GitHub login")

    # Sole-originator invariant: exactly the owner, no bots, no list
    # to widen by config edit. Widening admission is a ladder re-entry.
    originators = cfg.get("originators")
    if isinstance(originators, list) and any(_placeholder_login(o) for o in originators):
        errors.append("$.originators: shipped placeholder login; "
                      "replace it with your GitHub login")
    if originators != [login]:
        errors.append("$.originators: must be exactly [owner.github_login] "
                      "(sole human originator; bots/senderless work is excluded)")

    repos = cfg.get("repos")
    if not isinstance(repos, list) or not repos:
        errors.append("$.repos: must be a non-empty list")
        repos = []
    seen_repos = set()
    for i, repo in enumerate(repos):
        where = f"$.repos[{i}]"
        if not isinstance(repo, dict):
            errors.append(f"{where}: must be an object")
            continue
        name = repo.get("full_name")
        if not isinstance(name, str) or not REPO_RE.match(name):
            errors.append(f"{where}.full_name: must be 'owner/repo', not a URL")
        elif _placeholder_repo(name):
            errors.append(f"{where}.full_name: shipped placeholder {name!r}; "
                          "replace it with a real owner/repo")
            seen_repos.add(name)
        elif name in seen_repos:
            errors.append(f"{where}.full_name: duplicate repo {name!r}")
        else:
            seen_repos.add(name)
        if not isinstance(repo.get("producing", False), bool):
            errors.append(f"{where}.producing: must be a boolean")
        seen_kinds = set()
        for j, cat in enumerate(repo.get("categories") or []):
            cwhere = f"{where}.categories[{j}]"
            if not isinstance(cat, dict):
                errors.append(f"{cwhere}: must be an object")
                continue
            kind, mode = cat.get("kind"), cat.get("mode", "observe")
            if kind not in KINDS:
                errors.append(f"{cwhere}.kind: must be one of {sorted(KINDS)}")
            elif kind in seen_kinds:
                errors.append(f"{cwhere}.kind: duplicate category for {kind!r}")
            else:
                seen_kinds.add(kind)
            if mode not in MODES:
                errors.append(f"{cwhere}.mode: must be one of {sorted(MODES)}")
            if mode == "auto":
                # No fleet-wide go-live, no silent go-live: an auto
                # category must cite the owner's per-category ruling
                # and a proven budget gate.
                if not cat.get("graduation_reference"):
                    errors.append(f"{cwhere}: mode 'auto' requires graduation_reference "
                                  "(the owner's per-category ruling)")
                if cat.get("budget_gate_proven") is not True:
                    errors.append(f"{cwhere}: mode 'auto' requires budget_gate_proven: true")

    for i, rule in enumerate(cfg.get("rules") or []):
        where = f"$.rules[{i}]"
        if not isinstance(rule, dict):
            errors.append(f"{where}: must be an object")
            continue
        if not rule.get("id"):
            errors.append(f"{where}.id: required")
        _pos_int(errors, rule, "version", where)
        scope = rule.get("repo_scope") or []
        for name in scope:
            if _placeholder_repo(name):
                errors.append(f"{where}.repo_scope: shipped placeholder {name!r}; "
                              "replace it with a configured real repo")
            elif name not in seen_repos:
                errors.append(f"{where}.repo_scope: {name!r} is not a configured repo")
        kinds = rule.get("allowed_kinds") or []
        if not kinds or not set(kinds) <= KINDS:
            errors.append(f"{where}.allowed_kinds: must be a non-empty subset of {sorted(KINDS)}")
        kind_mode = rule.get("kind_mode")
        if kind_mode != "hinted":
            fixed = kind_mode[6:] if isinstance(kind_mode, str) and kind_mode.startswith("fixed:") else None
            if fixed not in KINDS:
                errors.append(f"{where}.kind_mode: must be 'hinted' or 'fixed:<kind>'")
            elif fixed not in kinds:
                errors.append(f"{where}.kind_mode: fixed kind {fixed!r} not in allowed_kinds")

    budgets = cfg.get("budgets") or {}
    _pos_int(errors, budgets, "daily_coder_tasks", "$.budgets")
    daily = _pos_int(errors, budgets, "daily_tokens", "$.budgets")
    per_task = _pos_int(errors, budgets, "per_task_tokens", "$.budgets")
    if daily and per_task and per_task > daily:
        errors.append("$.budgets.per_task_tokens: must not exceed daily_tokens")

    digest = cfg.get("digest") or {}
    if digest.get("cadence") not in CADENCES:
        errors.append(f"$.digest.cadence: must be one of {sorted(CADENCES)}")
    if digest.get("channel") not in CHANNELS:
        errors.append(f"$.digest.channel: must be one of {sorted(CHANNELS)}")

    model = cfg.get("model") or {}
    if not model.get("provider") or not model.get("model"):
        errors.append("$.model: provider and model are required")
    for field, placeholder in PLACEHOLDER_MODEL.items():
        value = model.get(field)
        if isinstance(value, str) and value.lower() == placeholder:
            errors.append(f"$.model.{field}: shipped placeholder {value!r}; "
                          "record your intended value, or 'none' if no "
                          "model is chosen (observe needs none)")
    env = model.get("api_key_env")
    if not isinstance(env, str) or not ENV_RE.match(env):
        errors.append("$.model.api_key_env: must be an environment variable NAME, never a key value")

    enabled = {}
    for flag in ("admission", "trust_loop", "github_mcp", "webhook"):
        block = cfg.get(flag, {"enabled": False})
        if not isinstance(block, dict) or not isinstance(block.get("enabled", False), bool):
            errors.append(f"$.{flag}.enabled: must be a boolean (default false)")
            enabled[flag] = False
        else:
            enabled[flag] = block.get("enabled", False)
    # Production construction requires both flags together
    # (VAOS_FLEET_ADMISSION_ENABLED + VAOS_FLEET_TRUST_LOOP_ENABLED);
    # one alone refuses boot in the fleet, so refuse it here too.
    if enabled["admission"] != enabled["trust_loop"]:
        errors.append("$.admission/$.trust_loop: admission and trust_loop "
                      "must be enabled together or both off (default)")

    observe = cfg.get("observe") or {}
    days = _pos_int(errors, observe, "window_days", "$.observe")
    if days is not None and days < 14:
        errors.append("$.observe.window_days: observe window is at least 14 days")
    return errors


def main(argv):
    if len(argv) != 2:
        print("usage: validate_config.py <config.json>", file=sys.stderr)
        return 2
    try:
        cfg = json.loads(Path(argv[1]).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"INVALID: cannot read config: {exc}")
        return 1
    errors = validate(cfg)
    if errors:
        print(f"INVALID: {len(errors)} error(s)")
        for error in errors:
            print(f"  - {error}")
        return 1
    print("VALID")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
