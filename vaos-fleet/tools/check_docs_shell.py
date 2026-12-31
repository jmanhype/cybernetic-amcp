#!/usr/bin/env python3
"""Fresh-shell and exit-code lint for fenced recipes in the operator docs.

Stdlib only, reads files, runs nothing. Each fenced sh/bash/shell
block is judged alone, as if pasted into a fresh shell: every
variable it reads must be

- set earlier in the same block (assignment, for/read variable),
- guarded earlier in the block with ``: "${VAR:?where to set it}"``
  (the preferred form for carried state: a fresh shell then names
  the missing variable plainly instead of expanding it to
  nothing -- aborting a script or subshell, though an interactive
  shell refuses only that command, so a block that mutates by
  working directory should chain to its guard with &&), or
- named in a declaration comment in the block, before the read:
  ``# docs-lint: carried VAR ...`` or ``# docs-lint: sourced VAR ...``
  (for names a sourced file supplies, which this lint cannot see).
  A declared name the block never reads is itself a failure, so
  declarations cannot rot into blanket allowlists.

Self-safe expansions need no declaration: ``${VAR:-x}``, ``${VAR-x}``,
``${VAR:+x}``, ``${VAR+x}`` (``${VAR:=x}``/``${VAR=x}`` also set the
name). Special parameters ($$ $? $# $@ $* $! $- $0-$9) and a short
allowlist of variables bash or any ordinary login shell supplies
(HOME PATH PWD and bash's own) are always known; merely conventional
names that may be unset (TERM, LANG, TMPDIR, OLDPWD) are not.
Single-quoted text, comments, and quoted-heredoc bodies are not
reads; unquoted heredoc bodies are. An env prefix (``FOO=1 cmd``)
does not set FOO for later lines, and ``unset FOO`` forgets it.

Limits, plainly: this is a recipe lint, not a shell parser. It sees
fenced blocks only (inline code in prose is not checked), variable
names only (not the working directory, exported environment a
command needs but never names, functions, or aliases), and treats
a block as one scope (an assignment inside a subshell or a branch
counts for the rest of the block). Bare names in arithmetic
(``$((x + 1))``), indirect expansion targets, ``printf -v``,
``mapfile``, and names built by eval are not tracked. Sourcing a
file adds no names by itself -- declare the ones the block reads.
Exit codes are checked as shapes, not as shell semantics. A
fenced recipe's exit code should be its verdict, so the lint
bans the masking shapes the rehearsals actually found and
requires a multi-command block to be in a form whose exit code
means something:

- no ``grep -c``/``--count`` at all (a count of 0 exits 1, so
  the successful reading looks like failure; judge absence with
  ``grep -q`` in a condition and keep exit 2 a failure), no
  ``|| true``/``|| :``, no ``|| echo`` without ``false`` or a
  non-zero ``exit``, no pipeline without an earlier ``pipefail``
  in the block, no ``set -e`` outside a subshell (and a subshell
  must open with it), no command a comment calls expected
  non-zero/refused unless it is judged in a condition, and no
  block whose last word is an unconditional ``false`` or
  non-zero ``exit``;
- a failure message -- an ``echo`` to stderr, or one carrying a
  known failure marker (``NOT READY``, ``STILL RUNNING``,
  ``NO PID``, ``FAILED``, ``UNEXPECTED``, ``STILL ANSWERING``) --
  must be paired with ``false`` or a non-zero ``exit`` in the
  same branch, so text alone never carries a verdict;
- at the top level a block is one command, an ``&&`` chain, a
  ``set -e`` subshell, a control structure, an accumulator
  (``rc=0``, checks ``|| rc=1``, a final ``[ "$rc" -eq 0 ]``), or
  guards/plain assignments/handled captures (``x=$(...) || x=""``)
  plus one of those. Anything else must declare itself:
  ``# docs-lint: exit verdict`` (setup a final ``if``/``case``/
  test judges -- the lint checks that shape and the failure
  pairing, not that the verdict really catches every setup
  failure) or ``# docs-lint: exit last`` (exploratory; the exit
  code is the last command's only, and the prose must say so).
  A declaration a block does not need, or whose shape it does
  not have, fails.

Exit-code limits, plainly: this is not a proof of general shell
semantics. Sequences inside a control body, a command that
itself exits 0 on failure, ``set -e`` exemptions (conditions,
``&&``/``||`` lists, pipelines), a sourced file's last-command
exit code, a failure message worded around the markers and not
sent to stderr, and inline code in prose are all outside it.
It keeps known defect shapes from returning; a rehearsal still
has to run the recipes. Exit is non-zero on any failure.
"""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

DEFAULT_DOCS = ("RUN.md", "SETUP.md", "OBSERVE.md", "TOOLCHAIN.md")
# Supplied by bash itself or any ordinary login shell. Deliberately
# short: TERM/LANG/TMPDIR/OLDPWD/USER can all be unset.
AMBIENT = frozenset(
    "HOME PATH PWD IFS RANDOM SECONDS LINENO PPID UID EUID BASHPID "
    "BASH_VERSION HOSTNAME SHLVL OSTYPE MACHTYPE".split())
SPECIAL = set("$?#@*!-0123456789")
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
FENCE = re.compile(r"^\s*```(sh|bash|shell)\s*$")
CLOSE = re.compile(r"^\s*```\s*$")
DECL = re.compile(r"docs-lint:\s*(carried|sourced)\b(.*)$")
EXIT_DECL = re.compile(r"docs-lint:\s*exit\s+(verdict|last)\s*$")
FAILURE_MARKER = re.compile(
    r"NOT READY|STILL RUNNING|NO PID|FAILED|UNEXPECTED|STILL ANSWERING")
EXPECTED_FAILURE = re.compile(
    r"expected[^.]*\b(non-zero|nonzero|refused)\b", re.I)
NONZERO = re.compile(r"(?:^|[;{]|&&|\|\|)\s*"
                     r"(?:false\b|(?:exit|return)\s+[1-9][0-9]*\b)")
HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
KEYWORDS = ("if", "then", "else", "elif", "while", "until", "do",
            "time", "!", "{", "}", "(", ")")


def blocks(text):
    """Yield (start_line, [(line_no, raw), ...]); raise on no close."""
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        if FENCE.match(lines[i]):
            start = i + 1
            i += 1
            body = []
            while i < len(lines) and not CLOSE.match(lines[i]):
                body.append((i + 1, lines[i]))
                i += 1
            if i >= len(lines):
                raise ValueError(f"unclosed shell fence at line {start}")
            yield start, body
        i += 1


def strip_quoted(line):
    """Drop comments and single-quoted text; blank escaped chars.

    Single-quoted spans become '' so token shape survives. A # starts
    a comment only at a word boundary, so ${#VAR} is untouched.
    """
    out, i, double = [], 0, False
    while i < len(line):
        c = line[i]
        if c == "\\" and i + 1 < len(line):
            out.append("  ")
            i += 2
        elif c == '"':
            double = not double
            out.append(c)
            i += 1
        elif c == "'" and not double:
            j = line.find("'", i + 1)
            j = len(line) - 1 if j < 0 else j
            out.append("''")
            i = j + 1
        elif (c == "#" and not double
              and (i == 0 or line[i - 1] in " \t;|&()")):
            break
        else:
            out.append(c)
            i += 1
    return "".join(out)


def split_segments(code):
    """Split on ; && || | & outside quotes and $( )/${ } nesting."""
    parts, cur, i, double, depth = [], [], 0, False, 0
    while i < len(code):
        c = code[i]
        if c == '"':
            double = not double
        elif not double and c in "({":
            depth += 1
        elif not double and c in ")}":
            depth = max(0, depth - 1)
        if not double and depth == 0 and (
                c in ";|&" or code[i:i + 2] in ("&&", "||")):
            parts.append("".join(cur))
            cur = []
            i += 2 if code[i:i + 2] in ("&&", "||") else 1
            continue
        cur.append(c)
        i += 1
    parts.append("".join(cur))
    return parts


class Block:
    def __init__(self, where):
        self.where = where
        self.known = set(AMBIENT)
        self.declared = {}          # name -> line, until read
        self.errors = []

    def fail(self, line, message):
        self.errors.append(f"FAIL {self.where}:{line}: {message}")

    def read(self, name, line):
        self.declared.pop(name, None)
        if name not in self.known:
            self.fail(line, f"${name} is read but never set, guarded, "
                            "or declared carried/sourced in this block")
            self.known.add(name)    # one failure per name per block

    def scan_reads(self, code, line):
        i = 0
        while i < len(code):
            if code[i] != "$" or i + 1 >= len(code):
                i += 1
                continue
            nxt = code[i + 1]
            if nxt in SPECIAL:
                i += 2
            elif nxt == "{":
                i = self.scan_braced(code, i + 2, line)
            else:
                match = NAME.match(code, i + 1)
                if match:
                    self.read(match.group(), line)
                    i = match.end()
                else:               # $(, $((, lone $: scan inside
                    i += 1

    def scan_braced(self, code, i, line):
        """Handle ${...} starting just after the brace.

        Returns where to resume: just after the name, so nested
        expansions in a default or guard message are still scanned.
        """
        if i < len(code) and code[i] in "#!":
            i += 1                  # ${#VAR}, ${!VAR}: still a read
        if i < len(code) and code[i] in SPECIAL:
            return i + 1
        match = NAME.match(code, i)
        if not match:
            return i
        name, rest = match.group(), code[match.end():]
        if rest.startswith((":-", ":+", "-", "+")):
            self.declared.pop(name, None)   # self-safe, sets nothing
        elif rest.startswith((":=", "=")):
            self.declared.pop(name, None)
            self.known.add(name)
        elif rest.startswith((":?", "?")):
            # The guard itself: carried state, fail-closed.
            self.declared.pop(name, None)
            self.known.add(name)
        else:
            self.read(name, line)
        return match.end()

    def declare(self, raw, line):
        if "docs-lint:" not in raw or "docs-lint: exit" in raw:
            return        # exit declarations are judged in check_exit
        match = DECL.search(raw)
        names = match.group(2).split() if match else []
        if not match or not names or not all(
                NAME.fullmatch(n) for n in names):
            self.fail(line, "malformed declaration; want "
                            "'# docs-lint: carried|sourced VAR ...'")
            return
        for name in names:
            self.known.add(name)
            self.declared[name] = line

    def assignments(self, segment):
        """Leading NAME=value chain -> ([(name, value)], remainder)."""
        names, rest = [], segment.lstrip()
        while True:
            match = re.match(r"([A-Za-z_][A-Za-z0-9_]*)(?:\[[^]]*\])?\+?=",
                             rest)
            if not match:
                return names, rest
            name = match.group(1)
            rest = rest[match.end():]
            i, double, depth = 0, False, 0
            while i < len(rest):    # one value: quotes/$( )/${ } aware
                c = rest[i]
                if c == '"':
                    double = not double
                elif not double and c in "({":
                    depth += 1
                elif not double and c in ")}":
                    if depth == 0:
                        break
                    depth -= 1
                elif not double and depth == 0 and c in " \t":
                    break
                i += 1
            names.append((name, rest[:i]))
            rest = rest[i:].lstrip()
            if not rest:
                return names, rest

    def segment(self, segment, line):
        seg = segment.strip()
        changed = True
        while changed:              # if/then/do/{/( prefixes
            changed = False
            for word in KEYWORDS:
                if seg == word or seg.startswith((word + " ", word + "\t")):
                    seg = seg[len(word):].strip()
                    changed = True
            if seg.startswith("(") and not seg.startswith("$(("):
                seg = seg[1:].strip()
                changed = True
        if not seg:
            return
        match = re.match(r"(?:for|select)\s+([A-Za-z_][A-Za-z0-9_]*)\b(.*)",
                         seg, re.S)
        if match:
            self.scan_reads(match.group(2), line)
            self.known.add(match.group(1))
            return
        if re.match(r"read\b", seg):
            self.scan_reads(seg, line)
            words = [w for w in seg.split()[1:]
                     if NAME.fullmatch(w)]
            self.known.update(words)
            return
        if re.match(r"unset\b", seg):
            for word in seg.split()[1:]:
                if NAME.fullmatch(word):
                    self.known.discard(word)
            return
        export = re.match(r"(?:export|local|declare|readonly|typeset)"
                          r"(?:\s+-\w+)*\s+(.*)", seg, re.S)
        if export:
            names, _ = self.assignments(export.group(1))
            # export/local expand every value before setting any.
            self.scan_reads(seg, line)
            self.known.update(name for name, _value in names)
            return
        names, rest = self.assignments(seg)
        if names and not rest:
            # Assignment-only, left to right as bash runs it: each
            # value is judged before its own name is set.
            for name, value in names:
                self.scan_reads(value, line)
                self.known.add(name)
        else:
            # A command after the chain makes it an env prefix: the
            # names are set for that command, not for later lines,
            # and the command's own expansions see the old values.
            self.scan_reads(seg, line)

    # ---- exit-code shapes (see the module docstring for limits) ----

    @staticmethod
    def _structural(code):
        """Code with double-quoted text blanked, for shape checks."""
        return re.sub(r'"[^"]*"', '""', code)

    @staticmethod
    def _semicolons(code):
        """Semicolons outside ( ) / { } nesting."""
        depth = count = 0
        for c in code:
            if c in "({":
                depth += 1
            elif c in ")}":
                depth = max(0, depth - 1)
            elif c == ";" and depth == 0:
                count += 1
        return count

    def check_exit(self):
        # Joined lines: a trailing && / || / | continues the command.
        joined = []                 # [line, raw, code]
        for line_no, raw in self.logical:
            code = strip_quoted(raw).strip()
            if joined and joined[-1][2].endswith(("&&", "||")) or \
                    joined and re.search(r"(?<![|])\|$", joined[-1][2]):
                joined[-1][1] += " " + raw.strip()
                joined[-1][2] += " " + code
            else:
                joined.append([line_no, raw, code])
        declared = None
        for line_no, raw, _code in joined:
            if "docs-lint: exit" in raw:
                match = EXIT_DECL.search(raw.strip())
                if not match or declared:
                    self.fail(line_no, "malformed or duplicate exit "
                              "declaration; want '# docs-lint: exit "
                              "verdict|last', once")
                elif match:
                    declared = (match.group(1), line_no)
        code_lines = [(n, r, c) for n, r, c in joined if c]
        if not code_lines:
            return
        self._exit_patterns(joined, code_lines)
        self._exit_sequence(code_lines, declared)

    def _exit_patterns(self, joined, code_lines):
        pipefail = False
        for index, (line_no, raw, code) in enumerate(joined):
            shape = self._structural(code)
            if "pipefail" in shape:
                pipefail = True
            if re.search(r"\bgrep\b[^;|&]*(?:\s-[A-Za-z]*c[A-Za-z]*\b|"
                         r"\s--count\b)", shape):
                self.fail(line_no, "grep -c exits 1 on a count of 0; "
                          "judge absence with grep -q in a condition")
            if re.search(r"\|\|\s*(?:true\b|:)", shape):
                self.fail(line_no, "'|| true' masks a failure; judge "
                          "the exit code instead")
            if re.search(r"\|\|\s*\{?\s*echo\b", shape) and \
                    not NONZERO.search(shape):
                self.fail(line_no, "'|| echo' without false or a "
                          "non-zero exit turns failure into success")
            bare_pipe = shape.replace("||", "")
            if "|" in bare_pipe and not pipefail and not re.match(
                    r"[^\s]*\)", shape):       # not a case pattern
                self.fail(line_no, "pipeline without pipefail: an "
                          "early failure can be masked by the last stage")
            comment = raw[raw.find("#"):] if "#" in raw else ""
            if EXPECTED_FAILURE.search(comment):
                judged = code
                if not judged:      # comment line: the next command
                    later = [c for _n, _r, c in joined[index + 1:] if c]
                    judged = later[0] if later else ""
                if not re.search(r"\b(if|elif|while|until)\b|^!\s|"
                                 r"&&\s*(if|!)\b",
                                 self._structural(judged)):
                    self.fail(line_no, "a command expected to fail "
                              "must be judged in a condition, not "
                              "left to carry the block's exit code")
        # Failure messages pair with false / non-zero exit per branch.
        for index, (line_no, _raw, code) in enumerate(code_lines):
            if not re.search(r"\becho\b", code):
                continue
            if ">&2" not in code and not FAILURE_MARKER.search(code):
                continue
            paired = bool(NONZERO.search(self._structural(code)))
            for _n, _r, later in code_lines[index + 1:]:
                if paired:
                    break
                shape = self._structural(later)
                if re.match(r"(;;|else\b|elif\b|fi\b|esac\b|done\b|"
                            r"\)|\})", shape):
                    break
                paired = bool(NONZERO.search(shape)
                              or re.match(r"(false\b|exit\s+[1-9])", shape))
            if not paired:
                self.fail(line_no, "failure message without false or "
                          "a non-zero exit in the same branch: text "
                          "alone does not carry the verdict")
        last_no, _raw, last = code_lines[-1]
        if re.match(r"(false|(?:exit|return)\s+[1-9][0-9]*)\s*$",
                    self._structural(last)):
            self.fail(last_no, "block ends in an unconditional "
                      "non-zero exit: success would read as failure")

    def _exit_sequence(self, code_lines, declared):
        # An accumulator, if the whole shape is present.
        text = "\n".join(c for _n, _r, c in code_lines)
        accumulator = None
        for name in re.findall(r"(?m)^([A-Za-z_]\w*)=0\s*$", text):
            if re.search(r"\|\|\s*" + name + r"=1\b", text) and \
                    re.search(r'(?m)^\[ "\$' + name + r'" -eq 0 \]\s*$',
                              text):
                accumulator = name
        commands, depth, subshell = [], 0, None
        for line_no, _raw, code in code_lines:
            shape = self._structural(code)
            if re.match(r"set\s+-[A-Za-z]*e[A-Za-z]*\b", shape):
                if subshell is None:
                    self.fail(line_no, "set -e outside a subshell "
                              "changes the operator's shell")
                else:
                    subshell = False    # the subshell opened with it
                continue
            if subshell:                # first line in a subshell
                self.fail(line_no, "a subshell recipe must open with "
                          "set -e, or its sequence masks failures")
                subshell = False
            if depth:
                if shape == ")":
                    depth -= 1
                else:
                    depth += self._control_delta(shape)
                continue
            if shape == "(":
                commands.append((line_no, code))
                depth, subshell = 1, True
                continue
            if shape.startswith(": "):          # a ${VAR:?} guard
                continue
            if accumulator and (re.search(r"\|\|\s*" + accumulator
                                          + r"=1\s*$", shape)):
                continue
            if re.match(r"[A-Za-z_]\w*=", shape) and \
                    ("$(" not in shape or re.search(
                        r"\|\|\s*[A-Za-z_]\w*=", shape)):
                continue    # plain assignment, or a handled capture
            commands.append((line_no, code))
            if self._semicolons(shape) and not re.search(
                    r"\b(if|for|while|until|case)\b", shape):
                commands.append((line_no, code))   # a; b is a sequence
            depth += self._control_delta(shape)
        if len(commands) <= 1:
            if declared:
                self.fail(declared[1], "exit declaration a "
                          "single-command block does not need; drop it")
            return
        if declared and declared[0] == "last":
            return
        if declared and declared[0] == "verdict":
            last = self._structural(code_lines[-1][2])
            if re.match(r"(fi|esac|\[ )", last):
                return
            self.fail(declared[1], "exit verdict declared, but the "
                      "block does not end in an if/case/test")
            return
        self.fail(commands[1][0], "a sequence whose exit code is "
                  "only its last command's: use a set -e subshell, "
                  "an && chain, an accumulator, or declare "
                  "'# docs-lint: exit verdict|last'")

    @staticmethod
    def _control_delta(shape):
        opens = len(re.findall(r"(?:^|[;|&]\s*|\bthen\s+|\bdo\s+|"
                               r"\belse\s+)(?:if|for|while|until|case)\b",
                               shape))
        closes = len(re.findall(r"\b(?:fi|done|esac)\b", shape))
        return opens - closes

    def run(self, body):
        self.logical = []           # (line, raw), heredoc bodies out
        i = 0
        while i < len(body):
            line_no, raw = body[i]
            i += 1
            while raw.endswith("\\") and i < len(body):
                raw = raw[:-1] + " " + body[i][1].strip()
                i += 1
            self.declare(raw, line_no)
            self.logical.append((line_no, raw))
            heredoc = HEREDOC.search(raw)
            for segment in split_segments(strip_quoted(raw)):
                self.segment(segment, line_no)
            if heredoc:
                quoted, delim = heredoc.group(1), heredoc.group(2)
                while i < len(body) and body[i][1].strip() != delim:
                    if not quoted:
                        self.scan_reads(body[i][1], body[i][0])
                    i += 1
                i += 1              # the delimiter line
        self.check_exit()
        for name, line in sorted(self.declared.items()):
            self.fail(line, f"${name} is declared carried/sourced but "
                            "never read in this block; drop the name")
        return self.errors


def check_file(path):
    errors, count = [], 0
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        return [f"FAIL {path}: {exc.strerror or exc}"], 0
    try:
        found = list(blocks(text))
    except ValueError as exc:
        return [f"FAIL {path}: {exc}"], 0
    for _start, body in found:
        count += 1
        errors += Block(path).run(body)
    return errors, count


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Lint fenced shell recipes in the operator docs: "
                    "each block must set, guard, or declare every "
                    "variable it reads, and its exit code must be its "
                    "verdict or declared otherwise. Reads files, "
                    "runs nothing.")
    parser.add_argument("docs", nargs="*", type=Path,
                        help="docs to check (default: RUN.md SETUP.md "
                             "OBSERVE.md TOOLCHAIN.md in the kit root)")
    args = parser.parse_args(argv)
    root = Path(__file__).resolve().parent.parent
    docs = args.docs or [root / name for name in DEFAULT_DOCS]
    failures = total = 0
    for path in docs:
        errors, count = check_file(path)
        total += count
        failures += len(errors)
        for error in errors:
            print(error)
        if not errors:
            print(f"PASS {path.name}: {count} shell block(s)")
    print(f"docs-lint: {len(docs)} file(s), {total} shell block(s), "
          f"{failures} fail")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
