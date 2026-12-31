#!/usr/bin/env python3
"""Check the local toolchain against TOOLCHAIN.md. Stdlib only.

Reads versions from tools already on this host. It never installs,
downloads, or fetches anything, contacts no network (proxy variables
are stripped from every child process and HEX_OFFLINE=1 is set), and
prints only tool names, paths, and parsed version numbers -- never
environment values or raw tool output.

Policy (TOOLCHAIN.md): by default a checked tool FAILs when missing,
below its floor, or outside a declared range, and WARNs when it
differs from the exact proven version. --strict makes any deviation
from the proven version a FAIL. Exit is non-zero on any FAIL.
"""
from __future__ import annotations

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

# name, override env var, PATH name, argv, version regex,
# floor (inclusive) or None, ceiling (exclusive) or None, proven,
# required-by-default
TOOLS = [
    ("erlang-otp", "VAOS_ERL", "erl",
     ["-noshell", "-eval",
      '{ok,V}=file:read_file(filename:join([code:root_dir(),'
      '"releases",erlang:system_info(otp_release),"OTP_VERSION"])), '
      'io:format("~s",[V]), halt().'],
     r"(\d+(?:\.\d+)+)", (27,), None, (27, 3, 4), True),
    ("elixir", "VAOS_ELIXIR", "elixir", ["--version"],
     r"Elixir (\d+(?:\.\d+)+)", (1, 18), (2,), (1, 18, 4), True),
    ("mix", "VAOS_MIX", "mix", ["--version"],
     r"Mix (\d+(?:\.\d+)+)", (1, 18), (2,), (1, 18, 4), True),
    ("python3", "VAOS_PYTHON3", "python3", ["--version"],
     r"Python (\d+(?:\.\d+)+)", (3, 12), None, (3, 12, 3), True),
    # Required: fleet/config/config.exs ships exqlite force_build,
    # so the SQLite NIF always compiles from the locked Hex source
    # and the GitHub-release precompiler is never used.
    ("cc", "VAOS_CC", "cc", ["--version"],
     r"(?:^|\s)(\d+\.\d+\.\d+)(?:\s|$)", None, None, (13, 3, 0), True),
    ("make", "VAOS_MAKE", "make", ["--version"],
     r"GNU Make (\d+(?:\.\d+)+)", None, None, (4, 3), True),
]
OPTIONAL = {
    "postgres": ("postgres", "VAOS_POSTGRES", "postgres", ["--version"],
                 r"\(PostgreSQL\) (\d+(?:\.\d+)+)", (16,), None,
                 (16, 16), True),
    "go": ("go", "VAOS_GO", "go", ["version"],
           r"go(\d+(?:\.\d+)+)", (1, 25), None, (1, 27, 3), True),
    "rebar3": ("rebar3", "VAOS_REBAR3", "rebar3", ["version"],
               r"rebar (\d+(?:\.\d+)+)", None, None, (3, 28, 0), True),
}
HEX_PROVEN = (2, 8, 0)


def fmt(version):
    return ".".join(str(p) for p in version) if version else "none"


def pad(version, length=3):
    return tuple(version) + (0,) * max(0, length - len(version))


def child_env():
    env = {k: v for k, v in os.environ.items()
           if not k.lower().endswith("_proxy") and k.lower() != "proxy"}
    env["HEX_OFFLINE"] = "1"
    env.setdefault("LANG", "C.UTF-8")
    return env


def resolve(override_var, path_name):
    override = os.environ.get(override_var)
    if override:
        return override if os.access(override, os.X_OK) else None
    return shutil.which(path_name)


def probe(path, argv, pattern):
    try:
        out = subprocess.run(
            [path, *argv], stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=30, env=child_env())
    except (OSError, subprocess.TimeoutExpired):
        return None
    if out.returncode != 0:
        return None
    for line in (out.stdout + "\n" + out.stderr).splitlines():
        match = re.search(pattern, line.strip())
        if match:
            return tuple(int(p) for p in match.group(1).split("."))
    return None


def judge(name, found, floor, ceiling, proven, strict, where=""):
    """Return (status, line)."""
    expected = f"proven {fmt(proven)}"
    if floor:
        expected += f", floor {fmt(floor)}"
    if ceiling:
        expected += f", below {fmt(ceiling)}"
    if found is None:
        return "FAIL", f"FAIL {name}: not found or version unreadable ({expected})"
    got = f"found {fmt(found)}" + (f" at {where}" if where else "")
    if floor and pad(found) < pad(floor):
        return "FAIL", f"FAIL {name}: {got}, below floor ({expected})"
    if ceiling and pad(found) >= pad(ceiling):
        return "FAIL", f"FAIL {name}: {got}, outside declared range ({expected})"
    if pad(found) != pad(proven):
        status = "FAIL" if strict else "WARN"
        return status, (f"{status} {name}: {got}, differs from proven "
                        f"({expected}); untested combination")
    return "PASS", f"PASS {name}: {got} ({expected})"


def check_tool(spec, strict):
    name, var, path_name, argv, pattern, floor, ceiling, proven, required = spec
    path = resolve(var, path_name)
    if path is None and name == "rebar3":
        mix_home = Path(os.environ.get("MIX_HOME", Path.home() / ".mix"))
        candidates = sorted(mix_home.glob("elixir/*/rebar3"))
        path = str(candidates[0]) if candidates else None
    if path is None and not required and not strict:
        return "WARN", (f"WARN {name}: not found (proven {fmt(proven)}); "
                        "needed for the exqlite NIF (force_build)")
    found = probe(path, argv, pattern) if path else None
    return judge(name, found, floor, ceiling, proven, strict, path or "")


def check_hex(strict):
    mix_home = Path(os.environ.get("MIX_HOME", Path.home() / ".mix"))
    archives = sorted((mix_home / "archives").glob("hex-*"))
    found = None
    for archive in archives:
        match = re.fullmatch(r"hex-(\d+(?:\.\d+)+)", archive.name)
        if match:
            found = tuple(int(p) for p in match.group(1).split("."))
    return judge("hex", found, None, None, HEX_PROVEN, strict,
                 str(mix_home / "archives"))


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Check local tool versions against TOOLCHAIN.md. "
                    "Never installs or downloads anything.")
    parser.add_argument("--strict", action="store_true",
                        help="fail on any deviation from the proven versions")
    parser.add_argument("--with-postgres", action="store_true",
                        help="also require a local postgres binary "
                             "(skip for a container or remote database)")
    parser.add_argument("--with-go", action="store_true",
                        help="also require Go (optional kernel/webhook only)")
    parser.add_argument("--with-hex", action="store_true",
                        help="also require installed Hex and Rebar3 "
                             "(a first build installs them; see TOOLCHAIN.md)")
    parser.add_argument("--all", action="store_true",
                        help="check postgres, Go, Hex and Rebar3 too")
    args = parser.parse_args(argv)

    results = [check_tool(spec, args.strict) for spec in TOOLS]
    if args.all or args.with_postgres:
        results.append(check_tool(OPTIONAL["postgres"], args.strict))
    if args.all or args.with_go:
        results.append(check_tool(OPTIONAL["go"], args.strict))
    if args.all or args.with_hex:
        results.append(check_hex(args.strict))
        results.append(check_tool(OPTIONAL["rebar3"], args.strict))
    for _status, line in results:
        print(line)
    failed = sum(1 for status, _ in results if status == "FAIL")
    warned = sum(1 for status, _ in results if status == "WARN")
    print(f"toolchain: {len(results) - failed - warned} pass, "
          f"{warned} warn, {failed} fail")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
