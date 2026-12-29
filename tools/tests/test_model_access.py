#!/usr/bin/env python3
"""Exercise the model access rules on disposable Swift files."""
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))
import check_modules as guards  # noqa: E402
from model_access import model_counts, model_report  # noqa: E402


class ModelAccess(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        (self.root / "tools").mkdir()
        (self.root / "tools/model_access.txt").write_bytes((TOOLS / "model_access.txt").read_bytes())

    def write(self, relative, source):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source)

    def test_code_only(self):
        cases = [
            ('let home = "~/.claude"', 0),
            (r'let label = "\(x.provider == .claude)"', 0),  # G5 masks interpolation too.
            ('let label = #"LocalModel .codex"#', 0),
            ('let s = """\nAnswerer .gemini\n"""', 0),
            ("// ScreenCloudPolicy .claude\n/* /* LocalChat */ Illuminati.models */", 0),
            ("paths.claude", 0),
            ("Account.Provider.claude", 1),
            ("x.provider == .claude", 1),
            ("Illuminati.id, Illuminati.name, Illuminati.models", 1),
            ("CloudPick.best(), CloudPick.best(), LocalModelStore.self", 2),
        ]
        for source, expected in cases:
            with self.subTest(source=source):
                self.write("app/modules/AIChat/Chat.swift", source)
                counts = dict(model_counts(self.root))
                self.assertEqual(counts["app/modules/AIChat"], {"Chat.swift": expected})

    def test_open_scopes_warn(self):
        self.write("tools/model_access.txt", "app/macos/Eye*.swift\t\\.claude\\b\twhy\n")  # every real scope is locked since C6
        self.write("app/macos/EyeApp.swift", ".claude")
        with patch.multiple(guards, ROOT=self.root, warnings=[], failures=[]):
            guards.g8_model_access()
            self.assertEqual(guards.failures, [])
            self.assertIn("G8 total: 1", guards.warnings)

    def test_locked_scopes_fail(self):
        locked = ["app/modules/AIChat/Chat.swift", "app/modules/AIProjects/Project.swift", "app/modules/AIWorkspace/Tools.swift",
                  "app/modules/AIChatRecords/Values.swift", "app/modules/AIMacControl/MacControl.swift", "app/macos/AssistantApp.swift",
                  "app/macos/ToolHub.swift"]
        for path in locked:
            with self.subTest(path=path):
                self.write(path, "let pick = CloudPick.best()")
                with patch.multiple(guards, ROOT=self.root, warnings=[], failures=[]):
                    guards.g8_model_access()
                    self.assertEqual(len(guards.failures), 1, guards.failures)
                    self.assertIn(f"{Path(path).name}=1", guards.failures[0])
                    self.assertIn("G8 total: 1", guards.warnings)
                self.write(path, "let pick = ModelHub.pick(.chatJudge, ask)")
        with patch.multiple(guards, ROOT=self.root, warnings=[], failures=[]):
            guards.g8_model_access()
            self.assertEqual(guards.failures, [])

    def test_fail_field(self):
        self.write("tools/model_access.txt", "app/modules/AIChat\tX\twhy\twarn\n")
        with self.assertRaisesRegex(ValueError, "model_access.txt:1:"):
            dict(model_counts(self.root))

    def test_bad_rules_preserve_other_failures(self):
        for row in ["missing fields", "app/modules/AIChat\t(\tbad regex"]:
            self.write("tools/model_access.txt", "# rules\n" + row)
            with patch.multiple(guards, ROOT=self.root, warnings=[], failures=["G7 changed"]):
                guards.g8_model_access()
                self.assertEqual(guards.failures[0], "G7 changed")
                self.assertTrue(guards.failures[1].startswith("G8 tools/model_access.txt:2:"))

    def test_scope_and_file_totals(self):
        files = ["app/modules/AIChat/Chat.swift", "app/modules/AIMacControl/MacControl.swift",
                 "app/modules/AIProjects/Project.swift", "app/modules/AIWorkspace/Tools.swift",
                 "app/modules/AIChatRecords/Values.swift", "app/macos/AssistantApp.swift", "app/macos/ToolHub.swift"]
        for path in files:
            self.write(path, "Answerer.self, .ollama, Illuminati.local")
        for path in ["app/modules/AIIntegrations/EyeOld.swift", "app/macos/EyeApp.swift", "app/macos/main.swift",
                     "app/macos/ModelsRoles.swift", "app/modules/AIChat/dependencies"]:
            self.write(path, "Answerer.self")
        counts = dict(model_counts(self.root))
        self.assertEqual(len(counts), len(files))
        self.assertEqual({name: n for group in counts.values() for name, n in group.items()},
                         {Path(path).name: 3 for path in files})
        self.write("app/modules/AIChat/More.swift", "Provider.gemini")
        self.write("app/macos/ToolHub.swift", "paths.claude")
        report, locked = model_report(self.root)
        self.assertIn("G8 app/modules/AIChat: 4 (Chat.swift=3, More.swift=1)", report)
        self.assertIn("G8 app/macos/ToolHub.swift: 0", report)
        self.assertEqual(report[-1], "G8 total: 19")
        self.assertEqual(len(locked), 6)  # every scope still matching; not ToolHub (now 0)

    def test_subfolder_files_scanned_without_name_collision(self):
        self.write("app/modules/AIChat/Chat.swift", "let pick = ModelHub.pick(.chatJudge, ask)")
        self.write("app/modules/AIChat/Parts/Chat.swift", "let pick = CloudPick.best()")
        with patch.multiple(guards, ROOT=self.root, warnings=[], failures=[]):
            guards.g8_model_access()
            self.assertEqual(len(guards.failures), 1, guards.failures)
            self.assertIn("Parts/Chat.swift=1", guards.failures[0])
            self.assertIn("G8 total: 1", guards.warnings)


if __name__ == "__main__":
    unittest.main()
