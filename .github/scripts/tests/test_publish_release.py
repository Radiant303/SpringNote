import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SCRIPTS = ROOT / ".github" / "scripts"


def git(cwd: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=cwd,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=30,
        check=False,
    )
    if result.returncode != 0:
        raise AssertionError(result.stderr)
    return result.stdout.strip()


class PublishReleaseTests(unittest.TestCase):
    def make_repo(self, base: Path) -> tuple[Path, Path]:
        root = base / "repo"
        remote = base / "origin.git"
        scripts = root / ".github" / "scripts"
        scripts.mkdir(parents=True)
        shutil.copy2(SCRIPTS / "prepare_release.py", scripts)
        shutil.copy2(SCRIPTS / "publish_release.py", scripts)
        (root / "spring_note").mkdir()
        (root / "spring_note" / "pubspec.yaml").write_text(
            "version: 1.2.3\n", encoding="utf-8"
        )
        (root / "CHANGELOG.md").write_text(
            "## v1.2.3 (2026-11-21)：测试发布\n\n* 验证一键发布。\n",
            encoding="utf-8",
        )
        git(base, "init", "--bare", "--initial-branch=main", str(remote))
        git(root, "init", "--initial-branch=main")
        git(root, "config", "user.name", "Release Test")
        git(root, "config", "user.email", "release@example.com")
        git(root, "add", ".")
        git(root, "commit", "-m", "prepare release")
        git(root, "remote", "add", "origin", remote.as_posix())
        git(root, "push", "--set-upstream", "origin", "main")
        return root, remote

    def run_release(self, root: Path, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(root / ".github" / "scripts" / "publish_release.py"), *args],
            cwd=root,
            text=True,
            encoding="utf-8",
            errors="replace",
            env={**os.environ, "PYTHONIOENCODING": "utf-8"},
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=30,
            check=False,
        )

    def test_dry_run_does_not_create_or_push_tag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root, _ = self.make_repo(Path(tmp))

            result = self.run_release(root, "--dry-run", "--skip-checks")

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("Dry run passed", result.stdout)
            self.assertEqual(git(root, "tag", "--list"), "")
            self.assertEqual(git(root, "ls-remote", "--tags", "origin"), "")

    def test_publish_pushes_only_the_release_tag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root, _ = self.make_repo(Path(tmp))

            result = self.run_release(root, "--skip-checks")

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(git(root, "tag", "--list"), "1.2.3")
            self.assertIn("refs/tags/1.2.3", git(root, "ls-remote", "--tags", "origin"))
            self.assertIn("GitHub Actions is now building the release", result.stdout)

    def test_dirty_worktree_aborts_before_tagging(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root, _ = self.make_repo(Path(tmp))
            (root / "dirty.txt").write_text("uncommitted\n", encoding="utf-8")

            result = self.run_release(root, "--skip-checks")

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("working tree must be clean", result.stderr)
            self.assertEqual(git(root, "tag", "--list"), "")
            self.assertEqual(git(root, "ls-remote", "--tags", "origin"), "")

    def test_requested_version_must_match_pubspec(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root, _ = self.make_repo(Path(tmp))

            result = self.run_release(root, "1.2.4", "--skip-checks")

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("does not match pubspec version", result.stderr)
            self.assertEqual(git(root, "tag", "--list"), "")

    def test_failed_preflight_does_not_create_tag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root, _ = self.make_repo(Path(tmp))

            result = self.run_release(root)

            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Release script tests failed", result.stderr)
            self.assertEqual(git(root, "tag", "--list"), "")
            self.assertEqual(git(root, "ls-remote", "--tags", "origin"), "")


if __name__ == "__main__":
    unittest.main()
