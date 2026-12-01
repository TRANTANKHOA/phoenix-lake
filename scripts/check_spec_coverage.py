#!/usr/bin/env python3
"""Fail if any API test is not linked from at least one spec.

Enforces the spec-driven convention: tests/test_*.py carry stable anchors as
`# id: API-NNN` comments; specs/spec.yml must reference every anchor via a
`tests/...#API-NNN` link, and every linked anchor must still exist (no stale
links). Run in CI (.github/workflows/specs.yml) and before committing new
tests. Vendored/adapted from livepoll's check_spec_coverage.py (YAML-anchored
suite) 2026-12-01.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent

test_ids = set()
for f in sorted((root / "tests").glob("test_*.py")):
    test_ids |= set(re.findall(r"^\s*#\s*id:\s*(\S+)\s*$", f.read_text(), re.M))

spec_text = (root / "specs" / "spec.yml").read_text()
linked = set(re.findall(r"tests/[\w.-]+\.py#([A-Za-z0-9_-]+)", spec_text))

missing = sorted(test_ids - linked)
stale = sorted(linked - test_ids)
for tid in missing:
    print(f"FAIL test {tid} has no spec linking it (add a spec with tests: ...#{tid})")
for tid in stale:
    print(f"FAIL spec links unknown test {tid} (removed or renamed in tests/?)")
if missing or stale:
    print(f"\nFAIL: {len(missing)} uncovered test(s), {len(stale)} stale link(s)")
    sys.exit(1)
print(f"OK: all {len(test_ids)} API tests are spec-linked, no stale links")
