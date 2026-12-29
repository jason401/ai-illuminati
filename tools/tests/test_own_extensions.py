#!/usr/bin/env python3
"""Falsify the E2 own-module extension ratchet (tools/module_extensions.txt `own` rows) in disposable trees."""
import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("check_modules", Path(__file__).resolve().parents[1] / "check_modules.py")
guards = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guards)


class OwnExtensions(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "tools").mkdir()
        self.write("app/modules/AIChat/Discussion.swift", "public final class Discussion {}\n")
        self.write("app/modules/AIChat/Allowed.swift", "extension Discussion {\n    func ok() {}\n}\n")
        self.allowlist(
            "app/macos/ToolHub.swift\tFaceLink\texisting outside-module G4 row\n"
            "own\tapp/modules/AIChat/Allowed.swift\tDiscussion\tallowlisted for test\n"
        )

    def write(self, rel, source):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source)

    def allowlist(self, text):
        (self.root / "tools/module_extensions.txt").write_text("# comment\n" + text)

    def test_allowlisted_file_passes(self):
        self.assertEqual(guards.own_extension_problems(self.root), [])

    def test_unlisted_plain_extension_fails(self):
        # (a) Unlisted file with `extension Discussion {`
        self.write("app/modules/AIChat/NewFeature.swift", "extension Discussion {\n    func extra() {}\n}\n")
        failed = guards.own_extension_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/NewFeature.swift:1: extension Discussion in AIChat", failed[0])

    def test_unlisted_protocol_conformance_fails(self):
        # (b) Unlisted file with `extension Discussion: Proto`
        self.write("app/modules/AIChat/Proto.swift", "protocol Proto {}\nextension Discussion: Proto {}\n")
        failed = guards.own_extension_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Proto.swift:2: extension Discussion in AIChat", failed[0])

    def test_unlisted_where_multiline_generic_and_modifiers_fail(self):
        # (c) `extension  Discussion where ...`, newlines, generics, attributes, module qualification, comments
        cases = [
            ("where_spaces", "extension  Discussion where Self: AnyObject {\n}\n"),
            ("multiline", "extension\n    Discussion\n    where Self: AnyObject {\n}\n"),
            ("generic", "extension Discussion<Int> where Self: AnyObject {\n}\n"),
            ("attributes_and_module", "@MainActor\n@available(macOS 14, *)\npublic extension\n    AIChat.Discussion: Sendable {\n}\n"),
            ("inline_comment", "extension /* split */ Discussion {\n}\n"),
        ]
        for name, source in cases:
            with self.subTest(case=name):
                rel = f"app/modules/AIChat/Case_{name}.swift"
                self.write(rel, source)
                failed = guards.own_extension_problems(self.root)
                self.assertTrue(any(rel in f and "extension Discussion" in f for f in failed), failed)
                (self.root / rel).unlink()

    def test_stale_allowlist_entry_fails(self):
        # (d) Listed file that no longer contains `extension Discussion` (and deleted file)
        self.write("app/modules/AIChat/Allowed.swift", "struct MovedHelper {}\n")
        failed = guards.own_extension_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Allowed.swift no longer has extension Discussion; remove its line", failed[0])

        (self.root / "app/modules/AIChat/Allowed.swift").unlink()
        failed = guards.own_extension_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("app/modules/AIChat/Allowed.swift (Discussion) is listed but missing; remove its line", failed[0])

    def test_comments_strings_similar_names_and_other_modules_ignored(self):
        self.write(
            "app/modules/AIChat/Clean.swift",
            '// extension Discussion {}\n'
            '/* nested /* extension Discussion {} */ extension Discussion: Proto {} */\n'
            'let a = "extension Discussion {}"\n'
            'let b = #"extension Discussion where Self: AnyObject"#\n'
            'let c = """\nextension\nDiscussion\n"""\n'
            'struct DiscussionHelper {}\n'
            'extension DiscussionHelper {}\n'
            'extension Discussion.Inner {}\n'
        )
        self.write("app/modules/AIOther/Discussion.swift", "class Discussion {}\nextension Discussion {}\n")
        self.assertEqual(guards.own_extension_problems(self.root), [])

    def test_empty_own_list_still_guards_discussion(self):
        self.write("app/modules/AIChat/Allowed.swift", "struct Clean {}\n")
        self.allowlist("")
        self.assertEqual(guards.own_extension_problems(self.root), [])
        self.write("app/modules/AIChat/Sneaky.swift", "extension Discussion {}\n")
        failed = guards.own_extension_problems(self.root)
        self.assertEqual(len(failed), 1, failed)
        self.assertIn("Sneaky.swift", failed[0])

    def test_bad_own_rows_fail(self):
        for bad, want in [
            ("own\tapp/modules/AIChat/Allowed.swift\tDiscussion\n", "needs own<TAB>file<TAB>type<TAB>reason"),
            ("own\tapp/macos/App.swift\tDiscussion\treason\n", "is not a module Swift file"),
            ("own\tapp/modules/AIChat/Allowed.swift\tDiscussion\ta\n"
             "own\tapp/modules/AIChat/Allowed.swift\tDiscussion\tb\n", "listed twice"),
        ]:
            with self.subTest(bad=bad):
                self.allowlist(bad)
                failed = guards.own_extension_problems(self.root)
                self.assertTrue(any(want in f for f in failed), failed)

    def test_g4_reports_own_violation_as_failure_not_warning(self):
        self.write("app/modules/AIChat/Extra.swift", "extension Discussion {}\n")
        with patch.multiple(guards, ROOT=self.root, MODULES=self.root / "app/modules", warnings=[], failures=[]):
            guards.g4_extensions()
            self.assertEqual(guards.warnings, [])
            self.assertEqual(len(guards.failures), 1, guards.failures)
            self.assertIn("app/modules/AIChat/Extra.swift:1: extension Discussion in AIChat", guards.failures[0])

    def test_g4_scans_module_subfolders(self):
        self.write("app/modules/AIOther/Parts/SubType.swift", "public struct SubType {}\n")
        self.write("app/modules/AIChat/Parts/UseSub.swift", "extension SubType {}\n")
        self.write("app/modules/AIChat/Parts/BadOwn.swift", "extension Discussion {}\n")
        with patch.multiple(guards, ROOT=self.root, MODULES=self.root / "app/modules", warnings=[], failures=[]):
            guards.g4_extensions()
            self.assertTrue(any("app/modules/AIChat/Parts/UseSub.swift:1: extension of SubType (AIOther)" in w
                                for w in guards.warnings), guards.warnings)
            self.assertTrue(any("app/modules/AIChat/Parts/BadOwn.swift:1: extension Discussion in AIChat" in f
                                for f in guards.failures), guards.failures)


if __name__ == "__main__":
    unittest.main()
