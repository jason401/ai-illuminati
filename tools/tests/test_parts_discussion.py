#!/usr/bin/env python3
"""Falsify the G9 AIChat Parts Discussion-reference ratchet (tools/parts_discussion.txt) and no-SwiftUI rule in disposable trees."""
import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("check_modules", Path(__file__).resolve().parents[1] / "check_modules.py")
guards = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guards)


class PartsDiscussionRatchet(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "tools").mkdir()
        self.write_list("")

    def write(self, rel, source):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source)

    def write_list(self, text):
        (self.root / "tools/parts_discussion.txt").write_text("# comment\n" + text)

    def test_empty_list_without_parts_dir_passes(self):
        self.assertEqual(guards.parts_discussion_problems(self.root), [])

    def test_exact_count_passes(self):
        # Case 4: actual count == listed count (both non-zero and zero) passes.
        self.write(
            "app/modules/AIChat/Parts/Drafts.swift",
            "struct DraftsPart {\n"
            "    func bind(_ d: Discussion) -> Discussion { d }\n"
            "}\n",
        )
        self.write("app/modules/AIChat/Parts/Unread.swift", "struct UnreadPart {}\n")
        self.write_list(
            "app/modules/AIChat/Parts/Drafts.swift\t2\tdraft state\n"
            "app/modules/AIChat/Parts/Unread.swift\t0\tclean part\n"
        )
        self.assertEqual(guards.parts_discussion_problems(self.root), [])

    def test_unlisted_part_file_fails(self):
        # Case 1: part file outside the list fails ("add it to tools/parts_discussion.txt").
        self.write("app/modules/AIChat/Parts/NewPart.swift", "struct NewPart { var d: Discussion? }\n")
        failed = guards.parts_discussion_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Parts/NewPart.swift", failed[0])
        self.assertIn("unlisted part file (1 Discussion); add it to tools/parts_discussion.txt", failed[0])

    def test_increased_count_fails(self):
        # Case 2: actual count > listed count fails.
        self.write(
            "app/modules/AIChat/Parts/Drafts.swift",
            "func a(_ x: Discussion, _ y: Discussion) {}\n"
            "func b(_ z: Discussion) {}\n",
        )
        self.write_list("app/modules/AIChat/Parts/Drafts.swift\t2\tdraft state\n")
        failed = guards.parts_discussion_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Parts/Drafts.swift: 3 Discussion references, over allowed 2", failed[0])

    def test_decreased_count_without_updating_list_fails(self):
        # Case 3: actual count < listed count fails (ratchet: must lower the number).
        self.write("app/modules/AIChat/Parts/Drafts.swift", "func a(_ x: Discussion) {}\n")
        self.write_list("app/modules/AIChat/Parts/Drafts.swift\t2\tdraft state\n")
        failed = guards.parts_discussion_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Parts/Drafts.swift: 1 Discussion references, under allowed 2", failed[0])
        self.assertIn("lower the number to 1", failed[0])

    def test_listed_missing_file_fails(self):
        self.write_list("app/modules/AIChat/Parts/Gone.swift\t1\tremoved part\n")
        failed = guards.parts_discussion_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Parts/Gone.swift is listed but missing; remove its line", failed[0])

    def test_comments_strings_similar_names_and_non_parts_ignored(self):
        self.write(
            "app/modules/AIChat/Parts/Sub/Clean.swift",
            "// Discussion in line comment\n"
            "/* Discussion /* nested Discussion */ Discussion */\n"
            'let a = "Discussion"\n'
            'let b = #"Discussion"#\n'
            'let c = """\nDiscussion\n"""\n'
            "struct DiscussionHelper {}\n"
            "let myDiscussion = DiscussionHelper()\n"
            "let actual: Discussion? = nil // trailing Discussion\n",
        )
        # Files outside app/modules/AIChat/Parts/ are not part files.
        self.write("app/modules/AIChat/Outside.swift", "let d: Discussion? = nil\n")
        self.write_list("app/modules/AIChat/Parts/Sub/Clean.swift\t1\tnested part\n")
        self.assertEqual(guards.parts_discussion_problems(self.root), [])

    def test_bad_rows_and_missing_list_fail(self):
        for bad, want in [
            ("app/modules/AIChat/Parts/Drafts.swift\t1\n", "needs file<TAB>count<TAB>memo"),
            ("app/modules/AIChat/Outside.swift\t1\tmemo\n", "is not a Swift file under app/modules/AIChat/Parts/"),
            ("app/modules/AIChat/Parts/../Outside.swift\t1\tmemo\n", "is not a Swift file under app/modules/AIChat/Parts/"),
            ("app/modules/AIChat/Parts/Drafts.swift\t-1\tmemo\n", "is not a non-negative integer"),
            ("app/modules/AIChat/Parts/Drafts.swift\ttwo\tmemo\n", "is not a non-negative integer"),
            ("app/modules/AIChat/Parts/Drafts.swift\t1\ta\n"
             "app/modules/AIChat/Parts/Drafts.swift\t1\tb\n", "listed twice"),
        ]:
            with self.subTest(bad=bad):
                self.write_list(bad)
                failed = guards.parts_discussion_problems(self.root)
                self.assertTrue(any(want in f for f in failed), failed)
        (self.root / "tools/parts_discussion.txt").unlink()
        failed = guards.parts_discussion_problems(self.root)
        self.assertEqual(failed, ["G9 tools/parts_discussion.txt: missing"])

    def test_swiftui_import_fails(self):
        # ChatParts.swift rule (d): parts in layers 1-3 must not import SwiftUI, in any import form.
        for source in [
            "import SwiftUI\n",
            "import Foundation\n@preconcurrency import SwiftUI\n",
            "import struct SwiftUI.Color\n",
            "internal import `SwiftUI`\n",
        ]:
            with self.subTest(source=source):
                self.write("app/modules/AIChat/Parts/Sub/View.swift", source)
                self.write_list("app/modules/AIChat/Parts/Sub/View.swift\t0\tpart\n")
                failed = guards.parts_discussion_problems(self.root)
                self.assertEqual(failed, ["G9 app/modules/AIChat/Parts/Sub/View.swift: imports SwiftUI; "
                                          "parts in layers 1-3 must not (ChatParts.swift rule (d))"])

    def test_swiftui_in_comments_strings_other_imports_and_non_parts_passes(self):
        self.write(
            "app/modules/AIChat/Parts/Clean.swift",
            "import Foundation\n"
            "import AppKit\n"
            "// import SwiftUI\n"
            "/* import SwiftUI */\n"
            'let note = "import SwiftUI"\n'
            "import SwiftUIExtras\n"
            "struct SwiftUIFree {}\n",
        )
        self.write("app/modules/AIChat/Parts/Plain.swift", "import Foundation\n")
        # Screens live outside Parts/ and may import SwiftUI.
        self.write("app/modules/AIChat/Screen.swift", "import SwiftUI\n")
        self.write_list("app/modules/AIChat/Parts/Clean.swift\t0\tpart\n"
                        "app/modules/AIChat/Parts/Plain.swift\t0\tpart\n")
        self.assertEqual(guards.parts_discussion_problems(self.root), [])

    def test_g9_reports_failure_not_warning(self):
        self.write("app/modules/AIChat/Parts/Extra.swift", "let d: Discussion? = nil\n")
        with patch.multiple(guards, ROOT=self.root, warnings=[], failures=[]):
            guards.g9_parts_discussion()
            self.assertEqual(guards.warnings, [])
            self.assertEqual(len(guards.failures), 1, guards.failures)
            self.assertIn("app/modules/AIChat/Parts/Extra.swift", guards.failures[0])


if __name__ == "__main__":
    unittest.main()
