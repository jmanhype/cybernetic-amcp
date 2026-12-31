#!/usr/bin/env python3
"""VAOS Fleet installer skeleton: local checks and scaffolding only.

What this does: validate a buyer config, confirm the model key env var
is *named* (never read or printed), create local state directories,
generate the local fleet-control secret file (0600, only when absent,
never printed or overwritten -- RUN.md), and print the remaining
owner taps from SETUP.md.

What this deliberately does not do: contact GitHub or any network,
create a GitHub App, write workflows into a repo, read secret values,
push, deploy, or enable any category. Those are owner taps or later,
separately proven steps. Default is a dry run; pass --apply to create
the local directories.
"""
from __future__ import annotations

import argparse
import json
import os
import secrets
import stat
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "config"))
from validate_config import validate  # noqa: E402

STATE_DIRS = ("state", "state/audit", "state/evidence", "state/digest",
              "state/control")
CONTROL_SECRET = "state/control/control.secret"
OWNER_TAPS = (
    "1. Pick repositories yourself. No GitHub App ships; intake is the fleet's own read-only polling (RUN.md / OBSERVE.md).",
    "2. A model key is not needed for observe. If you set one later, keep it in your own secret store; never paste it into config or chat.",
    "3. Read and sign the constitution one-pager (templates/CONSTITUTION.md); keep the signed copy with your config (no code reads it).",
    "4. Build and start per RUN.md, then run the observe window per OBSERVE.md (would-acts are audit-log dispositions; bin/digest writes a manual local digest, no schedule or sender).",
    "5. After at least 14 days, rule category by category. No fleet-wide go-live exists.",
)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("config", help="path to your vaos-fleet config JSON")
    parser.add_argument("--root", default=".", help="install root (default: current directory)")
    parser.add_argument("--apply", action="store_true",
                        help="create local state directories (default: dry run)")
    args = parser.parse_args(argv)

    try:
        cfg = json.loads(Path(args.config).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        print(f"STOP: cannot read config: {exc}")
        return 1
    errors = validate(cfg)
    if errors:
        print(f"STOP: config invalid ({len(errors)} error(s))")
        for error in errors:
            print(f"  - {error}")
        return 1
    print("config: VALID")

    auto = [f"{r['full_name']} x {c['kind']}"
            for r in cfg["repos"] for c in r.get("categories", [])
            if c.get("mode") == "auto"]
    if auto:
        print("STOP: a fresh install starts in observe; auto categories present: "
              + ", ".join(auto))
        return 1
    enabled = [flag for flag in ("admission", "trust_loop", "github_mcp", "webhook")
               if (cfg.get(flag) or {}).get("enabled")]
    if enabled:
        print("STOP: a fresh install starts default-off; enabled flags present: "
              + ", ".join(enabled))
        return 1
    print(f"categories: all observe/off; admission/trust/MCP/webhook off; "
          f"observe window {cfg['observe']['window_days']} days")

    env_name = cfg["model"]["api_key_env"]
    # Presence only (set and non-empty). The value is never printed.
    present = bool(os.environ.get(env_name))
    print(f"model key env {env_name}: {'present' if present else 'absent (not needed for observe)'}")

    root = Path(args.root)
    for rel in STATE_DIRS:
        target = root / rel
        if args.apply:
            target.mkdir(parents=True, exist_ok=True)
            print(f"created/kept: {target}")
        else:
            print(f"would create: {target}")
    # Authenticated Unix-socket control secret (RUN.md): generated
    # locally on --apply only when absent, 0600 in a 0700 directory,
    # never printed, never overwritten. A dry run writes nothing.
    secret_path = root / CONTROL_SECRET
    if args.apply:
        # Every kit-owned state directory exactly 0700, not just
        # state/ (the audit head checkpoint lives there, beside
        # state/audit; RUN.md section 5) and state/control:
        # creation under a setgid parent and a group-friendly
        # umask otherwise leaves audit/evidence/digest at 2770
        # (measured 2026-12-11). Path.chmod is the chmod(2)
        # syscall, so 0o700 also clears setgid/sticky, unlike
        # numeric shell chmod on a directory. This tightens
        # pre-existing kit state directories on a re-run too;
        # state/ was already forced 0700, so no group access
        # through it was possible to lose.
        for rel in STATE_DIRS:
            (root / rel).chmod(0o700)
        if secret_path.is_symlink() or (secret_path.exists()
                                        and not secret_path.is_file()):
            print(f"STOP: {secret_path} exists and is not a regular file")
            return 1
        if secret_path.exists():
            if stat.S_IMODE(secret_path.stat().st_mode) & 0o077:
                print(f"STOP: {secret_path} has group/other permission "
                      "bits; chmod 600 it (boot refuses it otherwise)")
                return 1
            print(f"kept (never overwritten): {secret_path}")
        else:
            fd = os.open(secret_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL,
                         0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(secrets.token_hex(32) + "\n")
            print(f"created (0600, value never printed): {secret_path}")
    else:
        verb = "would keep" if secret_path.exists() else "would create (0600)"
        print(f"{verb}: {secret_path}")
    print("\nRemaining owner taps (see SETUP.md):")
    for tap in OWNER_TAPS:
        print(f"  {tap}")
    print("\nNothing was contacted, pushed, deployed or enabled.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
