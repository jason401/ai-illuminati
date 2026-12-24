#!/usr/bin/env python3
"""Exercise the model access rules on disposable Swift files."""
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))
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
            ("// EyeCloud .claude\n/* /* LocalChat */ Illuminati.models */", 0),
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

    def test_scope_and_file_totals(self):
        files = ["app/modules/AIChat/Chat.swift", "app/modules/AIIntegrations/EyeRun.swift",
                 "app/modules/AIProjects/Project.swift", "app/modules/AIWorkspace/Tools.swift",
                 "app/modules/AIChatRecords/Values.swift", "app/macos/EyeApp.swift",
                 "app/macos/AssistantApp.swift", "app/macos/ToolHub.swift"]
        for path in files:
            self.write(path, "Answerer.self, .ollama, Illuminati.local")
        for path in ["app/modules/AIIntegrations/Other.swift", "app/macos/main.swift",
                     "app/macos/ModelsRoles.swift", "app/modules/AIChat/dependencies"]:
            self.write(path, "Answerer.self")
        counts = dict(model_counts(self.root))
        self.assertEqual(len(counts), len(files))
        self.assertEqual({name: n for group in counts.values() for name, n in group.items()},
                         {Path(path).name: 3 for path in files})
        self.write("app/modules/AIChat/More.swift", "Provider.gemini")
        self.write("app/macos/ToolHub.swift", "paths.claude")
        report = list(model_report(self.root))
        self.assertIn("G8 app/modules/AIChat: 4 (Chat.swift=3, More.swift=1)", report)
        self.assertIn("G8 app/macos/ToolHub.swift: 0", report)


if __name__ == "__main__":
    unittest.main()
