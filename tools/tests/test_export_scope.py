import subprocess
import tempfile
import unittest
from pathlib import Path

try:
    from tools.ci_export_scope import should_export
except ModuleNotFoundError:  # tools/ is on sys.path in the CI runner
    from ci_export_scope import should_export


def git(root: Path, *args: str) -> str:
    return subprocess.check_output(
        ["git", *args], cwd=root, text=True, stderr=subprocess.STDOUT
    )


class ExportScopeTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        git(self.root, "init", "-b", "main")
        git(self.root, "config", "user.email", "test@example.com")
        git(self.root, "config", "user.name", "test")
        (self.root / "docs").mkdir()
        (self.root / "docs" / "note.md").write_text("base\n", encoding="utf8")
        (self.root / "scripts").mkdir()
        (self.root / "scripts" / "bot.gd").write_text("base\n", encoding="utf8")
        git(self.root, "add", ".")
        git(self.root, "commit", "-m", "base")

    def tearDown(self):
        self.temporary.cleanup()

    def _branch_with_commits(self, runtime_first: bool) -> str:
        git(self.root, "checkout", "-b", "pr")
        if runtime_first:
            (self.root / "scripts" / "bot.gd").write_text("changed\n", encoding="utf8")
            git(self.root, "add", ".")
            git(self.root, "commit", "-m", "runtime")
        (self.root / "docs" / "note.md").write_text("docs only\n", encoding="utf8")
        git(self.root, "add", ".")
        git(self.root, "commit", "-m", "docs")
        return git(self.root, "rev-parse", "HEAD").strip()

    def test_runtime_then_docs_still_exports(self):
        head = self._branch_with_commits(runtime_first=True)
        decision, reason = should_export("pull_request", "main", head, self.root)
        self.assertTrue(decision, reason)
        self.assertEqual(reason, "pr-runtime-change")

    def test_docs_only_skips(self):
        head = self._branch_with_commits(runtime_first=False)
        decision, reason = should_export("pull_request", "main", head, self.root)
        self.assertFalse(decision, reason)
        self.assertEqual(reason, "pr-nonruntime-only")

    def test_runtime_file_moved_out_still_exports(self):
        git(self.root, "checkout", "-b", "pr")
        (self.root / "tools").mkdir()
        git(self.root, "mv", "scripts/bot.gd", "tools/bot.gd")
        git(self.root, "commit", "-m", "move runtime file")
        head = git(self.root, "rev-parse", "HEAD").strip()
        decision, reason = should_export("pull_request", "main", head, self.root)
        self.assertTrue(decision, reason)
        self.assertEqual(reason, "pr-runtime-change")

    def test_push_and_dispatch_always_export(self):
        head = git(self.root, "rev-parse", "HEAD").strip()
        for event in ("push", "workflow_dispatch"):
            decision, reason = should_export(event, "main", head, self.root)
            self.assertTrue(decision)
            self.assertEqual(reason, event)


if __name__ == "__main__":
    unittest.main()
