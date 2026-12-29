#!/usr/bin/env python3
"""Falsify dependency rules in disposable source trees, never the real app home."""
import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))
import affected_tests  # noqa: E402

spec = importlib.util.spec_from_file_location("module_dependencies", TOOLS / "check_module_dependencies.py")
rules = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rules)


class DependencyRules(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "app/macos").mkdir(parents=True)
        for name, deps in rules.ALLOWED.items():
            folder = self.root / "app/modules" / name
            folder.mkdir(parents=True)
            if deps:
                (folder / "dependencies").write_text("\n".join(sorted(deps)) + "\n")
            used = deps - rules.INTERFACE_ONLY.get(name, set())
            (folder / "Value.swift").write_text("import Foundation\n" + "".join("import " + dep + "\n" for dep in sorted(used)))

    def test_current_direction_and_interface_only_dependency(self):
        self.assertEqual(rules.check(self.root), [])

    def test_reverse_edge_even_when_declared(self):
        folder = self.root / "app/modules/AIRuntime"
        with (folder / "dependencies").open("a") as out:
            out.write("AIChat\n")
        with (folder / "Value.swift").open("a") as out:
            out.write("import AIChat\n")
        errors = rules.check(self.root)
        self.assertTrue(any("forbidden dependency AIChat" in e for e in errors), errors)
        self.assertTrue(any("dependency cycle" in e for e in errors), errors)

    def test_undeclared_import_in_supported_forms(self):
        file = self.root / "app/modules/AIAccounts/Value.swift"
        for form in ["import AIChat", "@_exported import AIChat", "@preconcurrency import AIChat",
                     "@_spi(Tests) import AIChat", "import struct AIChat.Conversation",
                     "#if canImport(AIChat)\nimport AIChat\n#endif"]:
            with self.subTest(form=form):
                file.write_text(form + "\n")
                self.assertTrue(any("undeclared import AIChat" in e for e in rules.check(self.root)))

    def test_unknown_and_unused_declarations(self):
        file = self.root / "app/modules/AIIntegrations/dependencies"
        file.write_text(file.read_text() + "AIMissing\n")
        self.assertTrue(any("forbidden dependency AIMissing" in e for e in rules.check(self.root)))
        file = self.root / "app/modules/AIWorkspace/Value.swift"
        file.write_text(file.read_text().replace("import AIRuntime\n", ""))
        self.assertTrue(any("unused dependencies ['AIRuntime']" in e for e in rules.check(self.root)))

    def test_comments_and_literals_are_not_imports(self):
        source = '/* nested /* import AIChat */ import AIRuntime */\n// import AIChat\n'
        source += 'let a = "import AIChat"\nlet b = #"import AIChat"#\n'
        source += 'let c = """\nimport AIChat\n"""\nimport Foundation\n'
        self.assertEqual(rules.imports(source), {"Foundation"})

    def test_map_and_duplicate_declarations(self):
        (self.root / "app/modules/AINew").mkdir()
        self.assertTrue(any("module map differs" in e for e in rules.check(self.root)))
        file = self.root / "app/modules/AIRuntime/dependencies"
        file.write_text(file.read_text() + "AIAccounts\n")
        self.assertTrue(any("repeated dependency" in e for e in rules.check(self.root)))

    def test_subfolder_forbidden_import_and_usage(self):
        sub = self.root / "app/modules/AIChat/Parts/SubPart.swift"
        sub.parent.mkdir(parents=True)
        sub.write_text("import AIIntegrations\n")
        errors = rules.check(self.root)
        self.assertTrue(any("app/modules/AIChat/Parts/SubPart.swift: undeclared import AIIntegrations" in e for e in errors), errors)
        self.assertTrue(any("app/modules/AIChat/Parts/SubPart.swift: forbidden import AIIntegrations" in e for e in errors), errors)
        sub.unlink()
        # Dot-prefixed hidden folders are skipped by both build_modules.sh (zsh glob) and Python checks.
        hidden = self.root / "app/modules/AIChat/.hidden/Ignored.swift"
        hidden.parent.mkdir(parents=True)
        hidden.write_text("import AIIntegrations\n")
        # A declared dependency used only inside a subfolder file counts as used.
        ws_top = self.root / "app/modules/AIWorkspace/Value.swift"
        ws_top.write_text(ws_top.read_text().replace("import AIRuntime\n", ""))
        ws_sub = self.root / "app/modules/AIWorkspace/Parts/Sub.swift"
        ws_sub.parent.mkdir(parents=True)
        ws_sub.write_text("import AIRuntime\n")
        self.assertEqual(rules.check(self.root), [])

    def test_build_modules_compiles_subfolder_swift(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tree = Path(tmpdir)
            (tree / "tools").mkdir()
            shutil.copy2(TOOLS / "build_modules.sh", tree / "tools/build_modules.sh")
            mod = tree / "app/modules/AIMini"
            (mod / "Parts").mkdir(parents=True)
            (mod / "dependencies").write_text("")
            (mod / "Top.swift").write_text("public func topValue() -> Int { partValue() }\n")
            (mod / "Parts/Sub.swift").write_text("func partValue() -> Int { 42 }\n")
            out = tree / "out"
            run = subprocess.run(
                ["zsh", str(tree / "tools/build_modules.sh"), str(out)],
                capture_output=True, text=True,
            )
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertTrue((out / "AIMini.swiftmodule").is_file())
            self.assertTrue((out / "libAIMini.a").is_file())

    def test_affected_tests_matches_module_subfolder(self):
        top = affected_tests.pick(["app/modules/AISpaces/Space.swift"])
        sub = affected_tests.pick(["app/modules/AISpaces/Parts/Sub.swift"])
        self.assertIsInstance(sub, list)
        self.assertEqual(sub, top)


if __name__ == "__main__":
    unittest.main()
