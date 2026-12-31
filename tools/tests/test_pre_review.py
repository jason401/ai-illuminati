"""Test the pre-review selector in disposable worktrees."""
from pathlib import Path
import subprocess
import tempfile
import unittest
import pre_review


class PreReviewTests(unittest.TestCase):
    def test_scope(self):
        ui = "app/modules/AIChat/ChatWindow.swift"
        self.assertEqual(pre_review.scope({"README.md"}), "readme")
        self.assertEqual(pre_review.scope({ui, "README.md"}), "screens")
        self.assertEqual(pre_review.scope(set()), "general")
        for name in ("ChatRun", "DeviceSync", "ConversationStore", "ChatWindowOther"):
            self.assertEqual(pre_review.scope({ui, f"app/modules/AIChat/{name}.swift"}), "general")
        self.assertEqual(pre_review.scope({ui, "app/modules/AIWorkspace/Workspace.swift"}), "general")

    def test_worktree(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            def git(*args):
                subprocess.run(["git", *args], cwd=root, check=True)

            git("init", "-q")
            readme = root / "README.md"
            readme.write_text("first\n")
            git("add", "README.md")
            git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
                "-c", "commit.gpgsign=false", "commit", "-qm", "fixture")
            self.assertFalse(pre_review.changed(root))
            readme.write_text("edited\n")
            self.assertEqual(pre_review.changed(root), {"README.md"})
            git("add", "README.md")
            self.assertEqual(pre_review.changed(root), {"README.md"})
            git("mv", "README.md", "old name.md")
            (root / "new\nfile.swift").touch()
            self.assertEqual(pre_review.changed(root), {"README.md", "old name.md", "new\nfile.swift"})


if __name__ == "__main__":
    unittest.main()
