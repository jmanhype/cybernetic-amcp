#!/usr/bin/env python3
"""Offline tests for check_docs_shell.py: fixture docs only."""
from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import check_docs_shell as lint  # noqa: E402


def check(body, fence="sh"):
    text = f"prose `$INLINE_NOT_CHECKED`\n\n```{fence}\n{body}\n```\n"
    errors = []
    for _start, lines in lint.blocks(text):
        errors += lint.Block("FIXTURE.md").run(lines)
    return errors


class CheckDocsShellTest(unittest.TestCase):
    def assertPass(self, body, **kw):
        self.assertEqual([], check(body, **kw))

    def assertFails(self, body, *names, **kw):
        errors = check(body, **kw)
        self.assertEqual(len(names), len(errors), errors)
        for name, error in zip(names, errors):
            self.assertIn(name, error)

    def test_unset_read_fails_once_per_name(self):
        # The rehearsal-10 shape: a restore block that never sets it.
        self.assertFails('(cd "$BACKUP" && sha256sum -c SHA256SUMS) &&\n'
                         'tar -xpf "$BACKUP/state.tar"', "$BACKUP")

    def test_set_guarded_and_declared_pass(self):
        self.assertPass('BACKUP=/path/to/backup\necho "$BACKUP"')
        self.assertPass(': "${REL:?set REL first (section 4)}"\n'
                        '$REL/bin/fleet-control status')
        self.assertPass('# docs-lint: sourced PGHOST PGPORT\n'
                        '(\nset -e\nset -a; . ./vaos-fleet.env; set +a\n'
                        'pg_isready -h "$PGHOST" -p "$PGPORT"\n)')
        self.assertPass('# docs-lint: carried KIT\necho "$KIT"')

    def test_guard_after_the_read_is_too_late(self):
        # The pre-fix backup shape: REL derived before the guard.
        self.assertFails('REL=$KIT/fleet/_build/prod/rel/cybernetic\n'
                         ': "${KIT:?set KIT}"\necho "$REL"', "$KIT")

    def test_unused_or_malformed_declaration_fails(self):
        self.assertFails('# docs-lint: carried REL KIT\necho "$REL"',
                         "$KIT")
        self.assertFails('# docs-lint: everything\necho hi',
                         "malformed")

    def test_sourcing_alone_adds_no_names(self):
        self.assertFails('(\nset -e\nset -a; . ./vaos-fleet.env; set +a\n'
                         'echo "$PGHOST"\n)', "$PGHOST")

    def test_rhs_judged_before_assignment_and_env_prefix(self):
        self.assertFails('X=$X/again', "$X")
        self.assertFails('MIX_ENV=prod mix release\necho "$MIX_ENV"',
                         "$MIX_ENV")
        self.assertPass('A=1 B=$A\necho "$B"')

    def test_loops_read_and_unset(self):
        self.assertPass('for i in $(seq 1 3); do echo "$i"; done')
        self.assertPass("(\nset -e\nread -rsp 'Password: ' PW; echo\n"
                        'printf %s "$PW"\n)')
        self.assertFails('for x in $x; do echo "$x"; done', "$x")
        self.assertFails('PW=secret\nunset PW && echo "$PW"', "$PW")

    def test_quotes_comments_heredocs_and_escapes(self):
        self.assertPass("awk '{print $3}' /proc/self/stat &&  # not $A_READ\n"
                        'echo \\$ALSO_NOT')
        self.assertPass("cat >> f.env <<'EOF'\nPGHOST=$UNSET_OK\nEOF")
        self.assertFails('cat > f <<EOF\nroot=$MISSING\nEOF', "$MISSING")

    def test_special_ambient_and_self_safe(self):
        self.assertPass('echo "$$ $? $# $@ $1 $HOME $PWD $PATH '
                        '${OPT:-d} ${OPT2:+y}"')
        self.assertPass('echo "${FILLED:=d} $FILLED"')
        # Merely conventional names may be unset; length is a read.
        self.assertFails('echo "$TMPDIR"', "$TMPDIR")
        self.assertFails('[ "${#HASH}" -eq 64 ]', "$HASH")
        self.assertFails('echo "${OUT:-$MISSING}"', "$MISSING")

    def test_recipe_shapes_from_the_docs(self):
        self.assertPass(
            '(\nset -e\nline=$(sha256sum f)\nhash=${line%% *}\n'
            '[ "${#hash}" -eq 64 ] || { echo bad >&2; exit 1; }\n'
            'status=""\nfor i in $(seq 1 3); do\n'
            '  if status=$(cmd status 2>/dev/null); then break; fi\n'
            '  status=""; sleep 1\ndone\necho "$status"\n)')
        self.assertPass('pid=$(set -o pipefail; cmd |\n'
                        "  python3 -c 'import sys' 2>/dev/null) || pid=\"\"\n"
                        'echo "$pid"')

    def test_indented_fence_unclosed_and_cli(self):
        text = "- item\n\n  ```sh\n  echo \"$REL\"\n  ```\n"
        found = list(lint.blocks(text))
        self.assertEqual(1, len(found))
        self.assertTrue(lint.Block("F.md").run(found[0][1]))
        with self.assertRaises(ValueError):
            list(lint.blocks("```sh\necho hi\n"))
        with tempfile.TemporaryDirectory() as tmp:
            good = Path(tmp) / "GOOD.md"
            bad = Path(tmp) / "BAD.md"
            good.write_text("```sh\nX=1\necho \"$X\"\n```\n")
            bad.write_text("```bash\necho \"$NOPE\"\n```\n")
            run = lambda *p: subprocess.run(  # noqa: E731
                [sys.executable, str(HERE / "check_docs_shell.py"),
                 *map(str, p)], capture_output=True, text=True)
            ok = run(good)
            self.assertEqual(0, ok.returncode, ok.stdout)
            self.assertIn("1 shell block(s), 0 fail", ok.stdout)
            no = run(good, bad)
            self.assertEqual(1, no.returncode)
            self.assertIn("$NOPE", no.stdout)
            self.assertEqual(1, run(Path(tmp) / "MISSING.md").returncode)

    def test_failure_text_alone_fails_and_verdict_passes(self):
        # The rehearsal-11 readiness shape: NOT READY, then a tail
        # that succeeds, so the block exited 0.
        body = ('# docs-lint: exit verdict\nstatus=""\n'
                'for i in $(seq 1 3); do status=$(cmd) || status=""; done\n'
                'if [ -n "$status" ]; then echo "$status"; else\n'
                '  echo "NOT READY — read the log:"; tail -n 5 log\n')
        self.assertFails(body + 'fi', "failure message")
        self.assertPass(body + '  false\nfi')
        # Stderr is the convention even without a known marker.
        self.assertFails('if cmd; then echo ok; else\n'
                         '  echo "bad" >&2\nfi', "failure message")
        self.assertPass('if cmd; then echo ok; else\n'
                        '  echo "bad" >&2; false\nfi')

    def test_expected_failure_and_grep_count(self):
        # Rehearsal-11 shutdown: success ended on a silent socket.
        self.assertFails('cmd status   # expected now: not answering, non-zero',
                         "expected to fail")
        self.assertFails('cmd fixture  # expected: refused, non-zero',
                         "expected to fail")
        self.assertPass('if cmd status; then\n'
                        '  echo "STILL ANSWERING" >&2; false\n'
                        'else echo silent; fi')
        self.assertFails('grep -c belief_state_restored audit.jsonl',
                         "grep -c")
        self.assertFails('grep --count x f', "grep -c")
        # Absence as a verdict: 1 is success, 2 stays failure.
        self.assertPass('if grep -q x f; then\n'
                        '  echo "UNEXPECTED" >&2; false\n'
                        'else rc=$?; [ "$rc" -eq 1 ]; fi')

    def test_masking_shapes(self):
        self.assertFails('[ -n "$HOME" ] || echo missing', "|| echo")
        self.assertFails('cmd || true', "masks")
        self.assertFails('cmd | cat', "pipeline without pipefail")
        self.assertPass('x=$(set -o pipefail; cmd | cat) || x=""\n'
                        'echo "$x"')
        self.assertFails('false', "unconditional")
        self.assertFails('set -e\ncmd', "outside a subshell")
        self.assertFails('(\ncmd\n)', "must open with set -e")
        # A case pattern's | is not a pipeline.
        self.assertPass('case "$HOME" in\n  a|b) echo x ;;\n'
                        '  *) echo y ;;\nesac')

    def test_sequence_forms_and_declarations(self):
        self.assertFails('validate\ninstall', "a sequence")
        self.assertFails('validate; install', "a sequence")
        self.assertPass('validate &&\n  install')
        self.assertPass('(\nset -eu\nvalidate\ninstall\n)')
        self.assertPass('rc=0\nverify || rc=1\nverify-chain || rc=1\n'
                        '[ "$rc" -eq 0 ]')
        # An accumulator missing its final test is a sequence again.
        self.assertFails('rc=0\nverify || rc=1\necho done', "a sequence")
        self.assertPass('# docs-lint: exit last\n'
                        'grep -h x audit.jsonl\ncmd status')
        self.assertFails('# docs-lint: exit verdict\na\nb',
                         "does not end")
        self.assertFails('# docs-lint: exit last\ncmd', "does not need")
        self.assertFails('# docs-lint: exit everything\ncmd', "malformed")
        # Guards, plain assignments, and handled captures are setup.
        self.assertPass(': "${REL:?set REL}"\ngone=""\n$REL/bin/cmd')

    def test_shipped_operator_docs_pass(self):
        root = HERE.parent
        for name in lint.DEFAULT_DOCS:
            errors, count = lint.check_file(root / name)
            self.assertEqual([], errors, name)
            if name != "SETUP.md":   # SETUP.md has no fenced recipes
                self.assertGreater(count, 0, name)


if __name__ == "__main__":
    unittest.main()
