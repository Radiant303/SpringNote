#!/usr/bin/env python3
"""Run local release preflight checks and push the tag that starts GitHub Actions."""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

sys.dont_write_bytecode = True

from prepare_release import (
    VERSION_RE,
    extract_release_notes,
    normalize_title_suffix,
    read_pubspec_version,
)


class ReleaseError(RuntimeError):
    pass


@dataclass(frozen=True)
class ReleasePlan:
    version: str
    release_name: str


def load_release_plan(root: Path, requested_version: str | None) -> ReleasePlan:
    pubspec_version = read_pubspec_version(root / "spring_note" / "pubspec.yaml")
    version = requested_version or pubspec_version
    if not VERSION_RE.fullmatch(version):
        raise ReleaseError(f"Version must use X.Y.Z format: {version}")
    if version != pubspec_version:
        raise ReleaseError(
            f"Release version {version} does not match pubspec version {pubspec_version}"
        )

    _, title = extract_release_notes(root / "CHANGELOG.md", version)
    title = normalize_title_suffix(title or "", "CHANGELOG heading")
    if not title:
        raise ReleaseError(
            "Missing release title. Add it to the CHANGELOG heading as "
            "`## vX.Y.Z (YYYY-MM-DD)：标题`."
        )
    return ReleasePlan(version, f"SpringNote v{version}：{title}")


def git(root: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=root,
        text=True,
        encoding="utf-8",
        errors="replace",
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if result.returncode != 0:
        message = result.stderr.strip() or result.stdout.strip()
        raise ReleaseError(f"git {' '.join(args)} failed: {message}")
    return result.stdout.strip()


def ensure_clean_worktree(root: Path) -> None:
    if git(root, "status", "--porcelain"):
        raise ReleaseError(
            "The working tree must be clean. Commit or stash all changes before releasing."
        )


def verify_git_ready(root: Path, version: str) -> None:
    branch = git(root, "rev-parse", "--abbrev-ref", "HEAD")
    if branch != "main":
        raise ReleaseError(f"Releases must start from main; current branch is {branch}.")
    ensure_clean_worktree(root)

    print("Fetching the latest main and tags...")
    git(root, "fetch", "origin", "--prune", "--tags")
    counts = git(root, "rev-list", "--left-right", "--count", "HEAD...origin/main")
    ahead, behind = (int(value) for value in counts.split())
    if ahead or behind:
        raise ReleaseError(
            f"Local main is ahead by {ahead} and behind by {behind} commits. "
            "Push or integrate changes before releasing."
        )
    if git(root, "tag", "--list", version):
        raise ReleaseError(f"Tag {version} already exists locally or on origin.")

    released_versions = []
    for tag in git(root, "tag", "--list").splitlines():
        if VERSION_RE.fullmatch(tag):
            released_versions.append(tuple(int(part) for part in tag.split(".")))
    current = tuple(int(part) for part in version.split("."))
    if released_versions and current <= max(released_versions):
        raise ReleaseError(f"Version {version} is not newer than the latest release tag.")


def run_preflight_checks(root: Path) -> None:
    checks = [
        (
            "Release script tests",
            [sys.executable, "-m", "unittest", "discover", ".github/scripts/tests"],
            root,
        ),
        ("Flutter analyze", ["flutter", "analyze"], root / "spring_note"),
        ("Flutter test", ["flutter", "test"], root / "spring_note"),
        ("Rust test", ["cargo", "test"], root / "spring_note" / "rust"),
    ]
    for name, command, cwd in checks:
        print(f"\n==> {name}", flush=True)
        try:
            result = subprocess.run(
                command,
                cwd=cwd,
                env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"},
                check=False,
            )
        except FileNotFoundError as error:
            raise ReleaseError(f"Required executable not found: {command[0]}") from error
        if result.returncode != 0:
            raise ReleaseError(f"{name} failed with exit code {result.returncode}.")
    ensure_clean_worktree(root)


def push_release_tag(root: Path, plan: ReleasePlan) -> None:
    git(root, "tag", "--annotate", plan.version, "--message", plan.release_name)
    try:
        git(root, "push", "origin", f"refs/tags/{plan.version}")
    except ReleaseError:
        subprocess.run(
            ["git", "tag", "--delete", plan.version],
            cwd=root,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        raise


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Validate, tag, and trigger the SpringNote GitHub Actions release."
    )
    parser.add_argument(
        "version",
        nargs="?",
        help="Version to release; defaults to the version in spring_note/pubspec.yaml.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Run all validation without creating or pushing a tag.",
    )
    parser.add_argument(
        "--skip-checks",
        action="store_true",
        help="Skip local test suites; GitHub Actions will still run all release checks.",
    )
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]

    try:
        plan = load_release_plan(root, args.version)
        print(f"Preparing {plan.release_name}")
        verify_git_ready(root, plan.version)
        if not args.skip_checks:
            run_preflight_checks(root)
        if args.dry_run:
            print(f"\nDry run passed. No tag was created for {plan.version}.")
            return 0
        push_release_tag(root, plan)
    except ReleaseError as error:
        print(f"Release aborted: {error}", file=sys.stderr)
        return 1

    print(f"\nTag {plan.version} pushed. GitHub Actions is now building the release.")
    print("Watch: https://github.com/Radiant303/SpringNote/actions/workflows/release.yml")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
