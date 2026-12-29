#!/usr/bin/env python3
"""RunHost (app/modules/AIChat/ChatRun.swift) stays narrow: at most 25 requirements (docs/AICHAT_INTERNAL_PLAN.md 7)."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LIMIT = 25


def requirements(source):
    body = re.search(r"^protocol RunHost\b[^{]*\{(.*?)^\}", source, re.M | re.S)
    assert body, "protocol RunHost not found"
    code = re.sub(r"//[^\n]*", "", body.group(1))
    return re.findall(r"^\s*(?:static\s+)?(?:func|var)\s+(\w+)", code, re.M)


class RunHostSize(unittest.TestCase):
    def test_counts_functions_and_properties(self):
        self.assertEqual(requirements("protocol RunHost: AnyObject {\n    var a: Int { get }\n    // func no()\n    func b(_ x: Int,\n           y: Int)\n}\n"), ["a", "b"])

    def test_run_host_within_limit(self):
        names = requirements((ROOT / "app/modules/AIChat/ChatRun.swift").read_text())
        self.assertLessEqual(len(names), LIMIT, f"RunHost has {len(names)} requirements: {names}")


if __name__ == "__main__":
    unittest.main()
