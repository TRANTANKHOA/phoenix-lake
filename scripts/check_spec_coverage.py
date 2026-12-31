#!/usr/bin/env python3
# Vendored from agent-dotfiles skills/spec-driven/coverage.py
# (upstream is canonical — re-vendor on change; only SUITE/EXCLUDE differ).
"""Coverage gate: every test anchor must be linked from specs/spec.yml.

One engine for every anchor mechanism — the mechanism tracks the platform,
the semantics do not. Configure SUITE (and optionally EXCLUDE) below, vendor
as scripts/check_spec_coverage.py, run unchanged in CI:

  SUITE = "yaml-ids:tests/batch-*.yml"     # anchors = `- id: X` lines (YAML suites)
  SUITE = "comment-ids:tests/test_*.py"    # anchors = `# id: X` comments (pytest)
  SUITE = "files:app/src/test/**/*.kt"     # anchor = the file itself (JUnit/Kotlin)

Hybrid suites (e.g. Kotlin classes + scripted YAML batches + probe scripts)
list several entries. Each suite is scoped to its own glob: a link only
counts for the suite whose files it points at, so bare-path and anchored
links coexist without cross-talk.

Id suites: a test is covered only by a `path#id` link; a bare `path` link is
not coverage. File suites: a bare `path` link covers the whole file. In both
cases a linked key that no longer exists is stale and fails the gate.

Exit 0 prints one OK line per suite; exit 1 lists every missing and stale key.
"""
import fnmatch
import pathlib
import re
import sys

if any(a in ("-h", "--help") for a in sys.argv[1:]):
    print(__doc__)
    raise SystemExit(0)

SUITE = [
    "comment-ids:tests/test_*.py",
]
EXCLUDE = ""

root = pathlib.Path(__file__).resolve().parent.parent
spec_text = (root / "specs" / "spec.yml").read_text()


def excluded(p):
    return bool(EXCLUDE) and fnmatch.fnmatch(p.name, EXCLUDE)


def glob_regex(pattern):
    """Translate a path glob (with ** and *) to an anchored regex."""
    parts = []
    for seg in pattern.split("/"):
        if seg == "**":
            parts.append(".*")
        else:
            parts.append(re.escape(seg).replace(r"\*", "[^/]*").replace(r"\?", "[^/]"))
    return re.compile("^" + "/".join(parts) + "$")


def file_universe(pattern):
    return {
        str(p.relative_to(root))
        for p in sorted(root.glob(pattern)) if p.is_file() and not excluded(p)
    }


# tests: entries are list-item lines: `- path` optionally `#anchor`
LINK_RX = re.compile(r"^\s*-\s+([\w./-]+\.[A-Za-z0-9]+)(?:#(\S+))?\s*$", re.M)

if isinstance(SUITE, str):
    SUITE = [SUITE]

failed = False
for suite in SUITE:
    mode, _, pattern = suite.partition(":")
    scoped = glob_regex(pattern)

    if mode == "files":
        universe = file_universe(pattern)
        linked = {path for path, _ in LINK_RX.findall(spec_text) if scoped.match(path)}
        noun = "test file"
    elif mode in ("yaml-ids", "comment-ids"):
        id_rx = (r"^\s*-\s*id:\s*(\S+)\s*$" if mode == "yaml-ids"
                 else r"^\s*#\s*id:\s*(\S+)\s*$")
        universe = set()
        for f in sorted(root.glob(pattern)):
            if not excluded(f):
                universe |= set(re.findall(id_rx, f.read_text(), re.M))
        linked = {anchor for path, anchor in LINK_RX.findall(spec_text)
                  if anchor and scoped.match(path)}
        noun = "test"
    else:
        sys.exit(f"FAIL unknown SUITE mode {mode!r} (yaml-ids | comment-ids | files)")

    missing = sorted(universe - linked)
    stale = sorted(linked - universe)
    for tid in missing:
        print(f"FAIL {noun} {tid} has no spec linking it (add a spec with tests: ...#{tid})")
    for tid in stale:
        print(f"FAIL spec links unknown {noun} {tid} (removed or renamed?)")
    if missing or stale:
        print(f"FAIL {suite}: {len(missing)} uncovered {noun}(s), {len(stale)} stale link(s)")
        failed = True
    else:
        print(f"OK: all {len(universe)} {noun}s are spec-linked, no stale links (suite: {suite})")

if failed:
    sys.exit(1)
