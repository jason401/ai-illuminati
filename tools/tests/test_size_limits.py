#!/usr/bin/env python3
"""Falsify the S3 size rule (tools/size_limits.txt) in disposable source trees, never the real app home."""
import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("check_modules", Path(__file__).resolve().parents[1] / "check_modules.py")
guards = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guards)

CAPS = "cap\tfile-lines\t10\tsmall for the test\n"


class SizeLimits(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "tools").mkdir()
        # AIB holds 60% of module lines (no module cap); Big.swift is over the file cap, so it has a ceiling.
        self.write("app/modules/AIA/A.swift", 8); self.write("app/modules/AIA/A2.swift", 8)
        self.write("app/modules/AIB/Big.swift", 14); self.write("app/modules/AIB/B.swift", 10)
        self.write("app/macos/App.swift", 10)
        self.limits(CAPS + "file\tapp/modules/AIB/Big.swift\t14\tone big file\n")

    def write(self, rel, lines):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("let x = 1\n" * lines)

    def limits(self, text):
        (self.root / "tools/size_limits.txt").write_text("# comment\n" + text)

    def failures(self):
        return guards.size_problems(self.root)[0]

    def test_at_caps_and_ceilings_passes(self):
        self.assertEqual(guards.size_problems(self.root), ([], []))

    def test_new_file_over_cap_fails(self):
        self.write("app/macos/Grown.swift", 11)
        self.assertTrue(any("app/macos/Grown.swift: 11 lines, over its cap 10" in f for f in self.failures()), self.failures())

    def test_subfolder_file_over_cap_fails(self):
        self.write("app/modules/AIB/Parts/TooBig.swift", 11)
        failed = self.failures()
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIB/Parts/TooBig.swift: 11 lines, over its cap 10", failed[0])

    def test_file_over_its_ceiling_fails(self):
        self.write("app/modules/AIB/Big.swift", 15)
        failed = self.failures()
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("Big.swift: 15 lines, over its ceiling 14", failed[0])

    def test_growing_module_never_fails(self):
        # A module may grow to any share of the code: its files only need to stay under the file cap.
        for n in range(20):
            self.write(f"app/modules/AIB/More{n}.swift", 10)
        self.assertEqual(self.failures(), [])

    def test_app_files_count_for_files(self):
        self.write("app/macos/App.swift", 1000)
        failed = self.failures()
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/macos/App.swift: 1000 lines, over its cap 10", failed[0])

    def test_bad_lines_fail(self):
        for text, want in [("file\tapp/macos/App.swift\t20\n", "needs cap|file"),
                           ("file\tapp/macos/App.swift\tmany\tr\n", "is not a number"),
                           ("file\tapp/modules/AIB/Big.swift\t14\tr\n", "listed twice"),
                           ("file\tapp/macos/Gone.swift\t20\tr\n", "Gone.swift is listed but missing"),
                           ("file\tapp/macos/App.swift\t9\tr\n", "is not over the cap"),
                           ("module\tAIB\t60\tr\n", "needs cap|file")]:
            with self.subTest(text=text):
                self.limits(CAPS + "file\tapp/modules/AIB/Big.swift\t14\tone big file\n" + text)
                self.assertTrue(any(want in f for f in self.failures()), self.failures())
        self.limits("file\tapp/modules/AIB/Big.swift\t14\tr\n")
        self.assertTrue(any("no `cap<TAB>file-lines` line" in f for f in self.failures()))

    def test_shrunk_code_warns_and_lower_only_lowers(self):
        self.write("app/modules/AIB/Big.swift", 12)
        failed, warned = guards.size_problems(self.root)
        self.assertEqual(failed, [])
        self.assertTrue(any("Big.swift: 12 lines, under its ceiling 14" in w for w in warned), warned)
        self.limits(CAPS + "file\tapp/modules/AIB/Big.swift\t14\tone big file\nfile\tapp/macos/Gone.swift\t30\tdeleted since\n")
        text = guards.lowered_limits(self.root)
        self.assertIn("file\tapp/modules/AIB/Big.swift\t12\tone big file\n", text)
        self.assertNotIn("Gone.swift", text)
        self.assertTrue(text.startswith("# comment\n" + CAPS))
        (self.root / "tools/size_limits.txt").write_text(text)
        self.assertEqual(guards.size_problems(self.root), ([], []))
        # Under the cap: the exception goes; grown back over it, nothing is raised.
        self.write("app/modules/AIB/Big.swift", 9)
        self.assertNotIn("Big.swift", guards.lowered_limits(self.root))
        self.write("app/modules/AIB/Big.swift", 13)
        self.assertIn("Big.swift\t12\t", guards.lowered_limits(self.root))


if __name__ == "__main__":
    unittest.main()
