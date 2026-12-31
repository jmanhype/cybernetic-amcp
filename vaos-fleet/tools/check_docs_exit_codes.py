#!/usr/bin/env python3
"""Scripted exit-code harness for fenced recipes in the operator docs.

The docs lint (``check_docs_shell.py``) proves shapes statically;
this harness proves the exit-code *logic* of the key recipes by
running them -- safely, against stubs, and only the blocks it can
prove safe. It is not an installer, not a rehearsal, and never a
substitute for either.

How it works, plainly:

- Fenced ``sh``/``bash``/``shell`` blocks are extracted verbatim
  from the operator docs with the lint's own extractor. Every block
  must appear, in order, in this file's registry, matched by a
  distinctive anchor line. A new, moved, missing, or unrecognised
  block fails the harness and is not run: adding a recipe means
  classifying it here first, so coverage cannot rot silently.
- Each registry entry is either EXECUTED (named scenarios below)
  or REFUSED with its reason printed -- privileged or networked
  recipes (apt, Docker, useradd, systemd enable, ``run-once``),
  Postgres backup/restore and other placeholder recipes, single
  commands with no exit-code composition to prove, and the
  declared exploratory ``exit last`` block are refused, never run.
- An executed block must first pass a conservative safety scan
  (no apt/Docker/network/database/destructive/privileged commands
  except the stubs named for that block, no absolute paths beyond
  ``/dev/null`` and ``/proc/$pid/stat``, no ``..``, no ``eval``,
  no URLs, no sourcing except the env recipe's own file, and the
  one ``python3 -c`` / ``awk`` / ``find -exec`` shapes the docs
  actually use). Then it runs verbatim in a brand-new bash
  (``--noprofile --norc``) with an empty environment bar PATH,
  HOME, TMPDIR, LANG and the scenario's carried variables, cwd and
  HOME inside a fresh disposable directory under ``/var/tmp``
  (system temp if that is absent), deleted afterwards.
- PATH is the real gate, not the scan: it holds one directory
  containing only the scenario's stubs (``fleet-control``,
  ``migrate``, ``cybernetic``, ``mix``, ``python3``, ``sudo``,
  ``systemctl``, ``journalctl``, an instant ``sleep``) plus
  symlinks to the few real coreutils that block is registered for
  (``seq``, ``tail``, ``awk``, ``grep``, ``chmod``, ``cat``,
  ``find``, and real ``python3`` only for shutdown's JSON read).
  Anything else is simply not found. A stub answers only the
  argument shapes its scenario scripted, in order, logs every
  call, and exits 99 on an unscripted or exhausted call; the
  ``sudo`` stub dispatches only to the ``systemctl`` stub.
- Scenarios script success and each failure outcome (shutdown
  clean / zombie / no pid / failed status with valid JSON /
  refused / still running / still answering, readiness ready /
  retry / NOT READY with and without a log, guards firing,
  accumulator, chains stopping, ``set -e`` subshells, fixture
  refusal, grep absent/present/missing, empty secret prompts,
  restore modes, systemd up/down, the stop drill) and judge the
  exit code, the plain message, which stubs were called, and --
  for a clean shutdown -- that stderr is empty and the discarded
  socket probe leaks nothing (rehearsal 12's minor).

Limits, plainly: stubs prove the recipes' shell logic against
scripted answers, nothing about the real commands. No daemon,
Postgres, container, systemd, apt, network, or GitHub is touched;
a stub that lies differently from the real ``fleet-control``
(output shape, timing, a socket that hangs rather than refuses)
is outside it, as are inline prose, interactive-shell guard
behaviour, pid reuse, and every refused block. The scan plus a
closed PATH is a safety design for this kit's docs, not a sandbox
for arbitrary shell: do not point it at untrusted documents. A
docs-alone rehearsal with the real build and daemon is still the
proof that matters; this keeps the exit codes from regressing
between rehearsals.

Run: ``python3 tools/check_docs_exit_codes.py`` (``--list`` prints
the registry and runs nothing; ``--keep`` keeps the disposable
directory and names it). Exit is non-zero on any failure.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.dont_write_bytecode = True   # running the checker dirties no kit
sys.path.insert(0, str(Path(__file__).resolve().parent))
from check_docs_shell import DEFAULT_DOCS, blocks, strip_quoted  # noqa: E402

# (id, anchor substring, real tools or None if refused, reason)
# Order is the doc's order; the anchor must occur in the block.
def _run(id, anchor, tools=()):
    return (id, anchor, tuple(tools), "")


def _refuse(id, anchor, reason):
    return (id, anchor, None, reason)


REGISTRY = {
    "RUN.md": [
        _refuse("run-toolchain", "tools/check_toolchain.py",
                "real host probe; one command, no composition"),
        _refuse("run-otp-version", "erl -noshell",
                "real Erlang probe; one command"),
        _refuse("run-copy-example", "cp config/vaos-fleet.example.json",
                "one command, no composition"),
        _run("run-config-install", "config/validate_config.py", ("chmod",)),
        _run("run-build", "mix local.hex"),
        _refuse("run-apt-postgres", "sudo apt-get update",
                "privileged, networked, real Postgres"),
        _refuse("run-docker-postgres", "docker run -d",
                "container, networked image, real Postgres"),
        _run("run-env-append", "PGUSER=vaos_fleet", ("cat",)),
        _run("run-password", "Postgres password:", ("chmod",)),
        _run("run-token", "GitHub read-only token:", ("chmod",)),
        _run("run-source", "unset SDLC_FLEET_OWNER"),
        _run("run-migrate-daemon", "$REL/bin/migrate &&"),
        _run("run-readiness", "NOT READY", ("seq", "tail")),
        _run("run-verify", "vaos_rc=0"),
        _run("run-anchor", "fleet-control anchor"),
        _refuse("run-anchor-sign", "anchor-sign --init-epoch-floor",
                "real anchor signing, placeholder anchor/mac"),
        _refuse("run-envelope", "envelope-hash envelope.json",
                "real envelope hash/verify; operator-supplied file"),
        _refuse("run-envelope-ed25519", "--ed25519-public-keys-file",
                "real envelope verify; operator-supplied files"),
        _refuse("run-audit-append", "audit-append ruling-record.json",
                "real ruling audit append; operator-supplied files"),
        _refuse("run-envelope-decide", "envelope-decide envelope.json",
                "real envelope policy decision + audit append; operator files"),
        _refuse("run-anchor-prefix", "--anchor '<the line you kept>'",
                "placeholder; one command"),
        _refuse("run-anchor-exact", "--anchor '<the line you kept>' --exact",
                "placeholder; one command"),
        _refuse("run-run-once", "fleet-control run-once",
                "real run-once polls GitHub over the network"),
        _refuse("run-digest", "$REL/bin/digest",
                "one real release command, no composition"),
        _refuse("run-digest-window", "--batch-review",
                "date placeholders; one command"),
        _run("run-shutdown", "shutdown confirmed", ("seq", "awk", "python3")),
        _refuse("run-daemon-restart", "$REL/bin/cybernetic daemon",
                "real daemon; one command"),
        _run("run-systemd-stop", "systemctl stop vaos-fleet"),
        _refuse("run-useradd", "sudo useradd",
                "privileged user creation and chown of /opt"),
        _refuse("run-systemd-enable", "systemd-analyze verify",
                "privileged, absolute system paths"),
        _run("run-systemd-status", "systemctl status vaos-fleet"),
        _refuse("run-backup", "BACKUP=/path/to/",
                "real pg_dump, placeholder paths"),
        _refuse("run-restore", "NEW_ROOT=/path/to/new-root",
                "real Postgres restore, placeholder paths"),
        _run("run-restore-modes", "find state -type d", ("find", "chmod")),
        _refuse("run-verify-chain", "fleet-control verify-chain",
                "one real release command, no composition"),
        _refuse("run-restore-anchor", "--anchor '<the line you kept>' --exact",
                "placeholder; one command"),
        _refuse("run-drill-root", "DRILL=/path/to/",
                "placeholder absolute paths"),
        _run("run-drill-config", "--interval-ms 86400000", ("chmod",)),
        _run("run-fixture", "rehearse-fixture anchored"),
        _run("run-grep-absence", "grep -q belief_state_restored", ("grep",)),
    ],
    "SETUP.md": [],
    "OBSERVE.md": [
        _refuse("observe-digest", "$REL/bin/digest",
                "one real release command, no composition"),
        _refuse("observe-exploratory", "docs-lint: exit last",
                "declared exploratory; docs say do not script a verdict"),
        _run("observe-stop-drill", "fleet-control stop drill-1"),
    ],
    "TOOLCHAIN.md": [
        _refuse("toolchain-default", "tools/check_toolchain.py",
                "real host probe; one command"),
        _refuse("toolchain-all", "check_toolchain.py --all",
                "real host probe; one command"),
        _refuse("toolchain-strict", "check_toolchain.py --all --strict",
                "real host probe; one command"),
    ],
}

# Commands a block may name only where its scenarios stub them.
STUB_ONLY = {
    "run-build": {"mix"},
    "run-systemd-stop": {"sudo", "systemctl"},
    "run-systemd-status": {"sudo", "systemctl", "journalctl"},
}
DENY = ("apt apt-get dpkg docker podman curl wget git gh ssh scp rsync "
        "telnet ncat nc rm rmdir mv dd shred mkfs useradd userdel usermod "
        "chown pg_dump pg_restore psql createdb createuser pg_ctlcluster "
        "pg_isready kill pkill killall reboot poweroff mount umount "
        "iptables nft pip pip3 npm npx erl elixir tar unzip openssl "
        "xargs sed sudo systemctl journalctl mix coproc eval enable "
        "ulimit command builtin").split()
KNOWN_PYTHON_C = 'import json,sys; print(json.load(sys.stdin)["pid"])'
KNOWN_AWK = "{print $3}"


def safety_errors(block_id, text):
    """Conservative scan; the closed PATH is the enforcing gate."""
    errors = []
    code = "\n".join(strip_quoted(line) for line in text.splitlines())
    allowed = STUB_ONLY.get(block_id, set())
    for word in DENY:
        if word not in allowed and re.search(r"\b" + word + r"\b", code):
            errors.append(f"denied command {word!r}")
    if re.search(r"(?<!-)\bexec\b", code):
        errors.append("denied exec")
    if "://" in code or "`" in code or "<(" in code or ">(" in code:
        errors.append("denied URL/backtick/process substitution")
    if re.search(r"(?:^|[\s\"'(=])\.\.(?:/|\s|$)", code, re.M):
        errors.append("denied .. path")
    if "~" in code:
        errors.append("denied ~ path")
    scrubbed = code.replace("/dev/null", "").replace("/proc/$pid/stat", "")
    if re.search(r"(?<![\w$.}])/[A-Za-z]", scrubbed):
        errors.append("denied absolute path")
    if block_id != "run-source" and re.search(
            r"(?:^|[;&|]\s*)(?:source|\.)\s+\S", code, re.M):
        errors.append("denied sourcing")
    for program in re.findall(r"python3\s+-c\s+'([^']*)'", text):
        if program != KNOWN_PYTHON_C:
            errors.append("unregistered python3 -c program")
    if "python3 -c" in code and not re.search(r"python3\s+-c\s+'", text):
        errors.append("unregistered python3 -c shape")
    for program in re.findall(r"\bawk\s+'([^']*)'", text):
        if program != KNOWN_AWK:
            errors.append("unregistered awk program")
    for match in re.finditer(r"-exec\s+(\S+(?:\s+\S+)*?)\s+\+", code):
        if not re.fullmatch(r"chmod [A-Za-z0-9,=+-]+ \{\}", match.group(1)):
            errors.append("unregistered find -exec")
    for name in re.findall(r"\$REL/bin/([\w-]+)", code):
        if name not in ("fleet-control", "migrate", "cybernetic"):
            errors.append(f"unregistered release binary {name!r}")
    return errors


# ---- stubs ----------------------------------------------------------

def write_stub(path, name, rules, log, repeat=()):
    """A stub answering scripted first-argument shapes, in order.

    rules: {first_arg_or_"*": [(rc, stdout, stderr), ...]}. An
    unscripted or exhausted call exits 99, so a recipe calling
    more than the scenario scripted fails instead of passing.
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        f"#!{sys.executable}\n"
        "import json, re, sys\n"
        "from pathlib import Path\n"
        f"NAME, RULES, LOG, REPEAT = {name!r}, {rules!r}, {str(log)!r}, {set(repeat)!r}\n"
        "args = sys.argv[1:]\n"
        "with open(LOG, 'a') as fh:\n"
        "    fh.write(json.dumps({'cmd': NAME, 'args': args}) + '\\n')\n"
        "key = args[0] if args else ''\n"
        "if key not in RULES:\n"
        "    key = '*' if '*' in RULES else key\n"
        "if key not in RULES:\n"
        "    print(f'stub {NAME}: unscripted call {args}', file=sys.stderr); sys.exit(99)\n"
        "state = Path(__file__).with_name(\n"
        "    Path(__file__).name + '.state-' + re.sub(r'[^A-Za-z0-9]', '_', key))\n"
        "index = int(state.read_text()) if state.exists() else 0\n"
        "state.write_text(str(index + 1))\n"
        "responses = RULES[key]\n"
        "if index >= len(responses) and key not in REPEAT:\n"
        "    print(f'stub {NAME}: exhausted {key}', file=sys.stderr); sys.exit(99)\n"
        "rc, out, err = responses[min(index, len(responses) - 1)]\n"
        "sys.stdout.write(out); sys.stderr.write(err); sys.exit(rc)\n")
    path.chmod(0o755)


def write_sudo_stub(path, log):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        f"#!{sys.executable}\n"
        "import json, os, sys\n"
        f"LOG = {str(log)!r}\n"
        "args = sys.argv[1:]\n"
        "with open(LOG, 'a') as fh:\n"
        "    fh.write(json.dumps({'cmd': 'sudo', 'args': args}) + '\\n')\n"
        "if not args or args[0] != 'systemctl':\n"
        "    print('stub sudo: only systemctl', file=sys.stderr); sys.exit(99)\n"
        "os.execvpe('systemctl', args, os.environ)\n")
    path.chmod(0o755)


class Ctx:
    def __init__(self, root):
        self.root, self.work = root, root / "work"
        self.bin, self.rel = root / "bin", root / "rel"
        self.log = root / "calls.jsonl"
        self.procs = []
        for directory in (self.work, self.bin, root / "home", root / "tmp"):
            directory.mkdir(parents=True)
        self.env = {"PATH": str(self.bin), "HOME": str(root / "home"),
                    "TMPDIR": str(root / "tmp"), "LANG": "C.UTF-8"}
        write_stub(self.bin / "sleep", "sleep", {"*": [(0, "", "")]},
                   self.log, repeat=("*",))

    def calls(self, name=None):
        if not self.log.exists():
            return []
        rows = [json.loads(line) for line in self.log.read_text().splitlines()]
        return [r for r in rows if name is None or r["cmd"] == name]

    def keys(self, name):
        return [(r["args"][0] if r["args"] else "") for r in self.calls(name)]

    def use_rel(self):
        self.env["REL"] = str(self.rel)
        (self.rel / "bin").mkdir(parents=True, exist_ok=True)

    def fleet(self, rules, repeat=(), where=None):
        where = where or (self.rel / "bin" / "fleet-control")
        write_stub(where, "fleet-control", rules, self.log, repeat)

    def release(self, name, rc=0, out="", err=""):
        write_stub(self.rel / "bin" / name, name, {"*": [(rc, out, err)]},
                   self.log)


def need(condition, message):
    if not condition:
        raise AssertionError(message)


class Scenario:
    def __init__(self, name, expect, setup, check=None, stdin=""):
        self.name, self.expect = name, expect    # "zero" | "nonzero"
        self.setup, self.check, self.stdin = setup, check, stdin


# ---- scenarios --------------------------------------------------------

def _config_rules(validate=0, apply=0):
    return {"config/validate_config.py": [(validate, "VALID\n", "")],
            "installer/install.py": [(0, "", ""), (apply, "", "")],
            "config/generate_env.py": [(0, "HARNESS_DUMMY=1\n", "")]}


def scenarios_config():
    def setup(rules):
        return lambda c: write_stub(c.bin / "python3", "python3", rules, c.log)
    return [
        Scenario("success", "zero", setup(_config_rules()),
                 lambda c, r: need(
                     (c.work / "vaos-fleet.env").stat().st_mode & 0o777 == 0o600,
                     "env not 0600")),
        Scenario("validate-fails-stops", "nonzero", setup(_config_rules(1)),
                 lambda c, r: need(c.keys("python3") ==
                                   ["config/validate_config.py"],
                                   f"ran on: {c.keys('python3')}")),
        Scenario("apply-fails-stops", "nonzero", setup(_config_rules(apply=1)),
                 lambda c, r: need("config/generate_env.py"
                                   not in c.keys("python3"), "env generated")),
    ]


def scenarios_build():
    def setup(deps=0):
        def go(c):
            (c.work / "fleet").mkdir()
            write_stub(c.bin / "mix", "mix",
                       {"local.hex": [(0, "", "")], "local.rebar": [(0, "", "")],
                        "deps.get": [(deps, "", "")], "release": [(0, "", "")]},
                       c.log)
        return go
    return [Scenario("success", "zero", setup()),
            Scenario("deps-fail-stops", "nonzero", setup(1),
                     lambda c, r: need("release" not in c.keys("mix"),
                                       "release built"))]


def scenarios_env_append():
    def directory(c):
        (c.work / "vaos-fleet.env").mkdir()
    return [Scenario("success", "zero", lambda c: None,
                     lambda c, r: need(
                         "PGDATABASE=vaos_fleet" in
                         (c.work / "vaos-fleet.env").read_text()
                         and str(c.work) in
                         (c.work / "vaos-fleet.env").read_text(),
                         "env lines missing")),
            Scenario("unwritable-stops", "nonzero", directory)]


def _secret(name):
    # Synthetic value only; never printed, disposable file only.
    def setup(c):
        (c.work / "vaos-fleet.env").write_text("HARNESS_DUMMY=1\n")
    return [Scenario("supplied", "zero", setup,
                     lambda c, r: need(
                         (c.work / "vaos-fleet.env").stat().st_mode & 0o777 == 0o600
                         and len((c.work / "vaos-fleet.env").read_text()
                                 .splitlines()) == 2, "line/mode wrong"),
                     stdin="harness-synthetic-value\n"),
            Scenario("empty-refused", "nonzero", setup,
                     lambda c, r: need(
                         (c.work / "vaos-fleet.env").read_text()
                         == "HARNESS_DUMMY=1\n", "empty answer wrote a line"),
                     stdin="\n")]


def scenarios_source():
    def ok(c):
        (c.work / "vaos-fleet.env").write_text("HARNESS_DUMMY=1\n")
    return [Scenario("success", "zero", ok),
            Scenario("missing", "nonzero", lambda c: None,
                     lambda c, r: need("FAILED to source" in r.stderr,
                                       "no plain message"))]


def scenarios_migrate():
    def setup(migrate=0, daemon=0):
        def go(c):
            c.use_rel(); c.release("migrate", migrate)
            c.release("cybernetic", daemon)
        return go
    return [Scenario("success", "zero", setup()),
            Scenario("migrate-fails-no-daemon", "nonzero", setup(1),
                     lambda c, r: need(not c.calls("cybernetic"),
                                       "daemon started")),
            Scenario("daemon-fails", "nonzero", setup(daemon=1))]


def scenarios_readiness():
    silent = (1, "", "ERROR: fleet control socket is not answering (stub)\n")
    def setup(responses, log=False, repeat=()):
        def go(c):
            c.use_rel(); c.fleet({"status": responses}, repeat=repeat)
            if log:
                path = c.rel / "tmp/log/erlang.log.1"
                path.parent.mkdir(parents=True)
                path.write_text("stub daemon log line\n")
        return go
    return [
        Scenario("ready", "zero", setup([(0, '{"pid": 1}\n', "")]),
                 lambda c, r: need(r.stderr == "", f"stderr {r.stderr!r}")),
        Scenario("retry-then-ready", "zero",
                 setup([silent, (0, '{"pid": 1}\n', "")]),
                 lambda c, r: need(r.stderr == "", "probe error leaked")),
        Scenario("not-ready-with-log", "nonzero",
                 setup([silent], log=True, repeat=("status",)),
                 lambda c, r: need("NOT READY" in r.stderr
                                   and "stub daemon log" in r.stdout,
                                   "message/log missing")),
        Scenario("not-ready-no-log", "nonzero",
                 setup([silent], repeat=("status",)),
                 lambda c, r: need("NOT READY" in r.stderr, "no message")),
    ]


def scenarios_verify():
    def setup(verify=0, chain=0):
        def go(c):
            c.use_rel()
            c.fleet({"verify": [(verify, "", "")],
                     "verify-chain": [(chain, "", "")]})
        return go
    both = lambda c, r: need(c.keys("fleet-control") ==
                             ["verify", "verify-chain"],
                             f"calls {c.keys('fleet-control')}")
    return [Scenario("both-pass", "zero", setup(), both),
            Scenario("verify-fails-chain-still-runs", "nonzero",
                     setup(verify=1), both),
            Scenario("chain-fails", "nonzero", setup(chain=1), both)]


def scenarios_anchor():
    def setup(rc=0):
        def go(c):
            c.use_rel(); c.fleet({"anchor": [(rc, "anchor-line\n", "")]})
        return go
    return [Scenario("success", "zero", setup()),
            Scenario("command-fails", "nonzero", setup(1)),
            Scenario("guard-unset-rel", "nonzero", lambda c: None,
                     lambda c, r: need("REL" in r.stderr, "guard unnamed"))]


def _gone_pid():
    proc = subprocess.Popen([sys.executable, "-c", "pass"])
    proc.wait()
    need(not Path(f"/proc/{proc.pid}/stat").exists(), "pid reused at once")
    return proc.pid


def scenarios_shutdown():
    probe = (1, "probe-stdout-must-not-leak\n",
             "ERROR: fleet control socket is not answering (stub)\n")

    def base(c, pid, status_tail, shutdown=None):
        # The real shutdown command prints its JSON line
        # (verified on a real daemon 2026-12-11); a silent or
        # differently shaped stub would let RUN.md claim
        # "only the confirmation line" unchallenged.
        if shutdown is None:
            shutdown = (0, json.dumps(
                {"action": "shutdown", "ok": True, "pid": pid}) + "\n", "")
        c.use_rel()
        first = (0, json.dumps({"pid": pid}) + "\n", "")
        c.fleet({"status": [first] + status_tail, "shutdown": [shutdown]})

    def success(c):
        base(c, _gone_pid(), [probe])

    def clean(c, r):
        need(r.stderr == "", f"success stderr not clean: {r.stderr!r}")
        # Exactly what RUN.md promises: the shutdown JSON,
        # then the confirmation, nothing else.
        lines = r.stdout.splitlines()
        need(len(lines) == 2, f"success stdout not two lines: {r.stdout!r}")
        answer = json.loads(lines[0])
        need(answer.get("action") == "shutdown" and answer.get("ok") is True,
             f"first stdout line is not the shutdown JSON: {lines[0]!r}")
        need(lines[1].startswith("shutdown confirmed: pid "),
             f"second stdout line is not the confirmation: {lines[1]!r}")
        need("ERROR" not in r.stdout and "probe-stdout" not in r.stdout,
             "socket probe leaked into stdout")

    def zombie(c):
        proc = subprocess.Popen([sys.executable, "-c", "pass"])
        c.procs.append(proc)
        for _ in range(200):
            stat = Path(f"/proc/{proc.pid}/stat")
            if stat.exists() and stat.read_text().split()[2] == "Z":
                break
            time.sleep(0.01)
        else:
            raise AssertionError("child never became a zombie")
        base(c, proc.pid, [probe])

    def live(c):
        proc = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)"])
        c.procs.append(proc)
        base(c, proc.pid, [])

    def answering(c):
        pid = _gone_pid()
        base(c, pid, [(0, "probe-stdout-must-not-leak\n", "")])

    def status_only(response):
        def go(c):
            c.use_rel(); c.fleet({"status": [response]})
        return go

    def refused(c):
        base(c, _gone_pid(), [], shutdown=(1, "", "stub refusal\n"))

    plain = lambda word: (lambda c, r: need(word in r.stderr,
                                            f"no {word} in {r.stderr!r}"))
    return [
        Scenario("success-clean-stderr", "zero", success, clean),
        Scenario("zombie-is-gone", "zero", zombie, clean),
        Scenario("no-pid-status-down", "nonzero",
                 status_only((1, "", "ERROR: not answering (stub)\n")),
                 plain("NO PID")),
        Scenario("no-pid-failed-status-valid-json", "nonzero",
                 status_only((1, '{"pid": 424242}\n', "stub error\n")),
                 plain("NO PID")),
        Scenario("no-pid-missing-field", "nonzero",
                 status_only((0, '{"stopped": true}\n', "")), plain("NO PID")),
        Scenario("no-pid-zero", "nonzero",
                 status_only((0, '{"pid": 0}\n', "")), plain("NO PID")),
        Scenario("shutdown-refused", "nonzero", refused,
                 plain("SHUTDOWN FAILED")),
        Scenario("still-running", "nonzero", live, plain("STILL RUNNING")),
        Scenario("socket-still-answering", "nonzero", answering,
                 lambda c, r: need("SOCKET STILL ANSWERING" in r.stderr
                                   and "probe-stdout" not in r.stdout,
                                   "message missing or probe leaked")),
        Scenario("guard-unset-rel", "nonzero", lambda c: None),
    ]


def _systemd(c, rules):
    write_sudo_stub(c.bin / "sudo", c.log)
    write_stub(c.bin / "systemctl", "systemctl", rules, c.log)


def scenarios_systemd_stop():
    def setup(active="inactive\n", main="0\n"):
        return lambda c: _systemd(c, {"stop": [(0, "", "")],
                                      "is-active": [(3, active, "")],
                                      "show": [(0, main, "")]})
    # is-active exits non-zero on inactive: the test, not it, judges.
    return [Scenario("stopped", "zero", setup()),
            Scenario("still-active", "nonzero", setup("active\n")),
            Scenario("mainpid-remains", "nonzero", setup(main="4242\n"))]


def scenarios_systemd_status():
    def setup(rc):
        def go(c):
            _systemd(c, {"status": [(rc, "stub status\n", "")]})
            write_stub(c.bin / "journalctl", "journalctl",
                       {"*": [(0, "stub journal\n", "")]}, c.log)
        return go
    return [Scenario("up", "zero", setup(0)),
            Scenario("down-journal-does-not-mask", "nonzero", setup(3),
                     lambda c, r: need("FAILED" in r.stderr
                                       and "stub journal" in r.stdout,
                                       "message/journal missing"))]


def scenarios_restore_modes():
    def setup(c):
        root = c.work / "new-root"
        (root / "state/control").mkdir(parents=True)
        (root / "vaos-fleet.env").write_text("HARNESS_DUMMY=1\n")
        (root / "state/control/control.secret").write_text("synthetic\n")
        for path in (root / "state", root / "state/control"):
            path.chmod(0o777)
        c.env["NEW_ROOT"] = str(root)

    def check(c, r):
        root = c.work / "new-root"
        need((root / "state").stat().st_mode & 0o7777 == 0o700, "dir mode")
        need((root / "vaos-fleet.env").stat().st_mode & 0o777 == 0o600,
             "file mode")
    return [Scenario("success", "zero", setup, check),
            Scenario("guard-unset-new-root", "nonzero", lambda c: None)]


def scenarios_drill_config():
    def setup(validate=0):
        def go(c):
            kit = c.root / "kit"
            c.env["KIT"] = str(kit)
            write_stub(c.bin / "python3", "python3", {
                str(kit / "config/validate_config.py"): [(validate, "", "")],
                str(kit / "installer/install.py"): [(0, "", "")],
                str(kit / "config/generate_env.py"):
                    [(0, "HARNESS_DUMMY=1\n", "")]}, c.log)
        return go
    return [Scenario("success", "zero", setup()),
            Scenario("validate-fails-stops", "nonzero", setup(1),
                     lambda c, r: need(len(c.calls("python3")) == 1,
                                       "ran on")),
            Scenario("guard-unset-kit", "nonzero", lambda c: None)]


def scenarios_fixture():
    def setup(migrate=0, fixture=((1, "", "refused (stub)\n"), (0, "", ""))):
        def go(c):
            c.use_rel(); c.release("migrate", migrate)
            c.fleet({"rehearse-fixture": list(fixture)})
        return go
    return [Scenario("refused-then-opted-in", "zero", setup(),
                     lambda c, r: need(len(c.calls("fleet-control")) == 2,
                                       "fixture calls wrong")),
            Scenario("unexpected-success", "nonzero",
                     setup(fixture=((0, "", ""),)),
                     lambda c, r: need("UNEXPECTED" in r.stderr,
                                       "no plain message")),
            Scenario("opted-in-fails", "nonzero",
                     setup(fixture=((1, "", ""), (1, "", "")))),
            Scenario("migrate-fails", "nonzero", setup(migrate=1),
                     lambda c, r: need(not c.calls("fleet-control"),
                                       "fixture ran"))]


def scenarios_grep():
    def setup(content=None):
        def go(c):
            if content is not None:
                path = c.work / "state/audit/audit-1.jsonl"
                path.parent.mkdir(parents=True)
                path.write_text(content)
        return go
    return [Scenario("absent", "zero", setup('{"type":"stop"}\n')),
            Scenario("present", "nonzero",
                     setup('{"type":"belief_state_restored"}\n'),
                     lambda c, r: need("UNEXPECTED" in r.stderr, "no message")),
            Scenario("missing-file-is-failure", "nonzero", setup())]


def scenarios_observe_drill():
    def setup(stop=0, run_once=0):
        def go(c):
            where = (c.work / "fleet/_build/prod/rel/cybernetic/bin"
                     / "fleet-control")
            c.fleet({"stop": [(stop, "", "")], "status": [(0, "", ""), (0, "", "")],
                     "run-once": [(run_once, "", "")], "lift": [(0, "", "")]},
                    where=where)
        return go
    return [Scenario("success", "zero", setup(),
                     lambda c, r: need(c.keys("fleet-control") ==
                                       ["stop", "status", "run-once",
                                        "lift", "status"], "chain wrong")),
            Scenario("stop-fails-no-run-once", "nonzero", setup(stop=1),
                     lambda c, r: need("run-once" not in c.keys("fleet-control"),
                                       "run-once ran")),
            Scenario("run-once-fails", "nonzero", setup(run_once=1),
                     lambda c, r: need("lift" not in c.keys("fleet-control"),
                                       "lift ran"))]


SCENARIOS = {
    "run-config-install": scenarios_config,
    "run-build": scenarios_build,
    "run-env-append": scenarios_env_append,
    "run-password": lambda: _secret("password"),
    "run-token": lambda: _secret("token"),
    "run-source": scenarios_source,
    "run-migrate-daemon": scenarios_migrate,
    "run-readiness": scenarios_readiness,
    "run-verify": scenarios_verify,
    "run-anchor": scenarios_anchor,
    "run-shutdown": scenarios_shutdown,
    "run-systemd-stop": scenarios_systemd_stop,
    "run-systemd-status": scenarios_systemd_status,
    "run-restore-modes": scenarios_restore_modes,
    "run-drill-config": scenarios_drill_config,
    "run-fixture": scenarios_fixture,
    "run-grep-absence": scenarios_grep,
    "observe-stop-drill": scenarios_observe_drill,
}


# ---- runner -----------------------------------------------------------

def load(root):
    """[(doc, line, entry_or_None, text, error)] against the registry."""
    rows = []
    for doc in DEFAULT_DOCS:
        path = Path(root) / doc
        entries = REGISTRY[doc]
        try:
            found = list(blocks(path.read_text(encoding="utf-8")))
        except (OSError, ValueError) as exc:
            rows.append((doc, 0, None, "", f"unreadable: {exc}"))
            continue
        for index, (start, body) in enumerate(found):
            text = "\n".join(raw for _no, raw in body)
            if index >= len(entries):
                rows.append((doc, start, None, text,
                             "unregistered block; classify it in REGISTRY"))
            elif entries[index][1] not in text:
                rows.append((doc, start, entries[index], text,
                             f"anchor {entries[index][1]!r} for "
                             f"{entries[index][0]} not in this block"))
            else:
                rows.append((doc, start, entries[index], text, ""))
        for entry in entries[len(found):]:
            rows.append((doc, 0, entry, "", f"registered block "
                         f"{entry[0]} is missing"))
    return rows


def run_scenario(base, entry, text, scenario):
    block_id, _anchor, tools, _reason = entry
    ctx = Ctx(Path(tempfile.mkdtemp(dir=base, prefix=block_id + "-")))
    try:
        for tool in tools:
            real = shutil.which(tool)
            need(real, f"real {tool} not found")
            (ctx.bin / tool).symlink_to(real)
        scenario.setup(ctx)
        bash = shutil.which("bash")
        need(bash, "bash not found")
        result = subprocess.run(
            [bash, "--noprofile", "--norc", "-c", text], cwd=ctx.work,
            env=ctx.env, input=scenario.stdin, text=True,
            capture_output=True, timeout=30)
        if scenario.expect == "zero":
            need(result.returncode == 0,
                 f"rc={result.returncode} stderr={result.stderr!r}")
        else:
            need(result.returncode != 0,
                 f"rc=0 stdout={result.stdout!r} stderr={result.stderr!r}")
        need("exhausted" not in result.stderr
             and "unscripted" not in result.stderr,
             f"unscripted stub call: {result.stderr!r}")
        if scenario.check:
            scenario.check(ctx, result)
        return ""
    except (AssertionError, subprocess.TimeoutExpired, OSError) as exc:
        return str(exc)
    finally:
        for proc in ctx.procs:
            if proc.poll() is None:
                proc.terminate()
            proc.wait()


def run_harness(root, keep=False, list_only=False, emit=print):
    rows = load(root)
    failures = executed = refused = scenarios = passed = 0
    base = None
    if not list_only:
        parent = "/var/tmp" if Path("/var/tmp").is_dir() else None
        base = Path(tempfile.mkdtemp(dir=parent, prefix="vaos-docs-rc-"))
    try:
        for doc, line, entry, text, error in rows:
            where = f"{doc}:{line}" if line else doc
            if error:
                failures += 1
                emit(f"FAIL {where}: {error} (not run)")
                continue
            block_id, _anchor, tools, reason = entry
            if tools is None:
                refused += 1
                emit(f"REFUSED {where} {block_id}: {reason}")
                continue
            unsafe = safety_errors(block_id, text)
            if unsafe:
                failures += 1
                emit(f"FAIL {where} {block_id}: unsafe, not run: "
                     + "; ".join(unsafe))
                continue
            executed += 1
            if list_only:
                emit(f"EXECUTED {where} {block_id}: "
                     f"{len(SCENARIOS[block_id]())} scenario(s), "
                     f"real tools {list(tools) or 'none'}")
                continue
            for scenario in SCENARIOS[block_id]():
                scenarios += 1
                problem = run_scenario(base, entry, text, scenario)
                if problem:
                    failures += 1
                    emit(f"FAIL {where} {block_id}/{scenario.name}: {problem}")
                else:
                    passed += 1
                    emit(f"PASS {where} {block_id}/{scenario.name} "
                         f"(expect {scenario.expect})")
        emit(f"docs-exit-codes: {len(rows)} block(s), {executed} executed, "
             f"{refused} refused, {passed}/{scenarios} scenario(s) pass, "
             f"{failures} fail")
        if base is not None and keep:
            emit(f"kept disposable directory: {base}")
        return 1 if failures else 0
    finally:
        if base is not None and not keep:
            shutil.rmtree(base, ignore_errors=True)


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Run the key fenced operator recipes verbatim "
                    "against stubs in a disposable directory and judge "
                    "their exit codes; refuse every other block with a "
                    "reason. No daemon, Postgres, network, or GitHub.")
    parser.add_argument("--root", type=Path,
                        default=Path(__file__).resolve().parent.parent,
                        help="kit root holding the operator docs")
    parser.add_argument("--list", action="store_true",
                        help="print the registry and run nothing")
    parser.add_argument("--keep", action="store_true",
                        help="keep and name the disposable directory")
    args = parser.parse_args(argv)
    return run_harness(args.root, keep=args.keep, list_only=args.list)


if __name__ == "__main__":
    sys.exit(main())
