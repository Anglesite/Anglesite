#!/usr/bin/env python3
"""Unit tests for scripts/carry-forward-swift-attribution-overrides.py (#2337).

Run directly (`python3 scripts/test-carry-forward-swift-attribution-overrides.py`) or via CI's
Template lane, beside the npm carry-forward tests. Stdlib only (plus git, for the history test).
The script's filename has hyphens, so it is loaded by path.
"""
import importlib.util
import json
import os
import subprocess
import sys

sys.dont_write_bytecode = True  # keep scripts/__pycache__ out of the worktree
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("cfs", HERE / "carry-forward-swift-attribution-overrides.py")
cfs = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(cfs)


def pin(name, version=None, branch=None, revision="0123456789abcdef"):
    state = {"revision": revision}
    if version:
        state["version"] = version
    if branch:
        state["branch"] = branch
    return {"identity": name.lower(), "location": f"https://github.com/example/{name}.git", "state": state}


def plan(pins, overrides, *, licensed=(), changed=None):
    return cfs.plan_carry_forward(
        pins, overrides, "/checkouts",
        has_license=lambda d: os.path.basename(d) in licensed,
        changed_files=lambda checkout, ref: (changed or {}).get((os.path.basename(checkout), ref)),
    )


class PlanTests(unittest.TestCase):
    def test_carries_when_no_declaring_file_changed(self):
        carried, unresolved = plan([pin("Kit", "1.3.0")], {"Kit@1.2.0": {"licenseText": "t"}, "Kit@1.10.0-pre": {}},
                                   changed={("Kit", "1.10.0-pre"): ["Sources/Kit/A.swift"]})
        # 1.10.0-pre sorts above 1.2.0 numerically, so it is the earlier override compared against.
        self.assertEqual(carried, [{"key": "Kit@1.3.0", "from": "Kit@1.10.0-pre"}])
        self.assertEqual(unresolved, [])

    def test_declaring_file_change_stays_unresolved(self):
        for path in ["README.md", "docs/NOTICE", "Kit.podspec", "Package@swift-6.0.swift", "LICENSES/x/COPYING"]:
            carried, unresolved = plan([pin("Kit", "2.0.0")], {"Kit@1.0.0": {}},
                                       changed={("Kit", "1.0.0"): ["Sources/a.swift", path]})
            self.assertEqual(carried, [], path)
            self.assertIn("license-declaring files changed", unresolved[0]["reason"], path)

    def test_missing_tag_prior_or_version_stays_unresolved(self):
        carried, unresolved = plan(
            [pin("NoTag", "2.0.0"), pin("NoPrior", "1.0.0"), pin("Branchy", branch="main")],
            {"NoTag@1.0.0": {}, "Branchy@1.0.0": {}},
        )
        self.assertEqual(carried, [])
        self.assertEqual([u["key"] for u in unresolved], ["NoTag@2.0.0", "NoPrior@1.0.0", "Branchy@main"])

    def test_licensed_or_overridden_pins_are_skipped(self):
        carried, unresolved = plan([pin("HasFile", "2.0.0"), pin("HasKey", "2.0.0"), pin("HasName", "2.0.0")],
                                   {"HasFile@1.0.0": {}, "HasKey@2.0.0": {"x": 1}, "HasName": {"x": 1}},
                                   licensed=("HasFile",))
        self.assertEqual((carried, unresolved), ([], []))


class GitHistoryTests(unittest.TestCase):
    def test_changed_files_between_a_tag_and_head(self):
        with tempfile.TemporaryDirectory() as repo:
            def git(*args):
                subprocess.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t", *args],
                               check=True, capture_output=True)
            Path(repo, "README.md").write_text("one\n")
            git("init", "-q")
            git("add", "-A")
            git("commit", "-qm", "one")
            git("tag", "v1.0.0")
            Path(repo, "Sources.swift").write_text("let x = 1\n")
            git("add", "-A")
            git("commit", "-qm", "two")
            self.assertEqual(cfs.git_changed_files(repo, "1.0.0"), ["Sources.swift"])  # found as v1.0.0
            self.assertIsNone(cfs.git_changed_files(repo, "0.9.0"))


class SerializeTests(unittest.TestCase):
    def test_round_trips_the_committed_overrides_file(self):
        text = (HERE / "attributions-overrides.json").read_text(encoding="utf-8")
        self.assertEqual(cfs.serialize_overrides(json.loads(text)), text)


if __name__ == "__main__":
    unittest.main()
