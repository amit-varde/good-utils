#!/usr/bin/env python3
"""Audit the vendored submodule pointers (``gu pins``).

Three checks, each selectable so CI can apply the right ones per trigger:

``--report``
    Print the resolved SHA and tracking mode of each submodule.

``--require-reachable``
    Fail when a recorded gitlink is not reachable from the remote.

``--require-pinned``
    Fail when ``.gitmodules`` names a ``branch`` for any submodule.

``--require-branch NAME``
    Fail when any submodule tracks a branch other than NAME (or tracks none at all).

Exit codes: 0 all requested checks passed; 1 a check failed; 2 the repository could not be
inspected.
"""

from __future__ import annotations

import argparse
import configparser
import subprocess
import sys
from pathlib import Path

from release_mgt.errors import WorkspaceError

_DEFAULT_FETCH_TIMEOUT_SECONDS = 30


def find_root(start: Path | None = None) -> Path:
    cur = (start or Path.cwd()).resolve()
    for candidate in [cur, *cur.parents]:
        if (candidate / ".gitmodules").is_file():
            return candidate
    raise WorkspaceError(".gitmodules not found from the working directory")


def _git(*args: str, cwd: Path) -> str:
    try:
        proc = subprocess.run(  # noqa: S603 - fixed argv, no shell
            ["git", *args],
            cwd=cwd,
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError as exc:
        raise WorkspaceError(f"could not run git: {exc}") from exc
    if proc.returncode != 0:
        raise WorkspaceError(f"git {' '.join(args)} failed: {proc.stderr.strip()}")
    return proc.stdout.strip()


def read_submodules(root: Path) -> list[dict[str, str]]:
    gitmodules = root / ".gitmodules"
    if not gitmodules.is_file():
        raise WorkspaceError(f"{gitmodules} not found")
    parser = configparser.ConfigParser()
    parser.read_string(gitmodules.read_text(encoding="utf-8"))
    records: list[dict[str, str]] = []
    for section in parser.sections():
        if not section.startswith("submodule "):
            continue
        name = section.split(" ", 1)[1].strip('"')
        records.append(
            {
                "name": name,
                "path": parser.get(section, "path", fallback=name),
                "url": parser.get(section, "url", fallback=""),
                "branch": parser.get(section, "branch", fallback=""),
            }
        )
    if not records:
        raise WorkspaceError(f"no submodules declared in {gitmodules}")
    return records


def resolve(root: Path, record: dict[str, str]) -> dict[str, str]:
    path = root / record["path"]
    if not path.is_dir():
        raise WorkspaceError(
            f"submodule path missing: {record['path']} (run: git submodule update --init)"
        )
    entry = _git("ls-tree", "HEAD", record["path"], cwd=root)
    if not entry:
        raise WorkspaceError(f"{record['path']} is not tracked in HEAD")
    sha = entry.split()[2]
    try:
        describe = _git("describe", "--tags", "--always", sha, cwd=path)
    except WorkspaceError:
        describe = "(not described)"
    return {**record, "sha": sha, "describe": describe}


def _remote_has(path: Path, sha: str, *, fetch_timeout: int) -> bool | None:
    try:
        proc = subprocess.run(  # noqa: S603 - fixed argv, no shell
            ["git", "fetch", "--quiet", "--depth=1", "origin", sha],
            cwd=path,
            capture_output=True,
            text=True,
            check=False,
            timeout=fetch_timeout,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode == 0:
        return True
    stderr = proc.stderr.lower()
    if "not our ref" in stderr or "no such ref" in stderr or "did not send all" in stderr:
        return False
    return None


def check_reachable(
    root: Path,
    resolved: list[dict[str, str]],
    *,
    fetch_timeout: int = _DEFAULT_FETCH_TIMEOUT_SECONDS,
) -> list[str]:
    failures: list[str] = []
    for rec in resolved:
        path = root / rec["path"]
        if _git("branch", "-r", "--contains", rec["sha"], cwd=path).strip():
            continue
        present = _remote_has(path, rec["sha"], fetch_timeout=fetch_timeout)
        if present is True:
            continue
        if present is None:
            sys.stderr.write(
                f"warning: {rec['path']}: could not reach origin to verify gitlink "
                f"{rec['sha'][:10]}; skipping the check rather than failing on a network "
                "problem.\n"
            )
            continue
        failures.append(
            f"{rec['path']}: gitlink {rec['sha'][:10]} is not on the origin remote. A "
            "fresh clone and CI will both fail to check it out. Push the submodule "
            "commit, then re-commit the pointer."
        )
    return failures


def check_pinned(resolved: list[dict[str, str]]) -> list[str]:
    return [
        f"{rec['path']}: .gitmodules tracks branch '{rec['branch']}'. Builds are not "
        "reproducible in this mode. Check out an immutable tag, drop the 'branch' key, and "
        f"'git add {rec['path']}' before releasing."
        for rec in resolved
        if rec["branch"]
    ]


def check_branch(resolved: list[dict[str, str]], expected: str) -> list[str]:
    failures: list[str] = []
    for rec in resolved:
        if rec["branch"] == expected:
            continue
        found = f"branch '{rec['branch']}'" if rec["branch"] else "no 'branch' key"
        failures.append(
            f"{rec['path']}: .gitmodules declares {found}, expected branch '{expected}'. "
            f"A feature lands by merging all repos and returning the workspace to "
            f"'{expected}' — run 'gu dev finish' (or set branch = {expected} and "
            "'git submodule update --remote'), then commit the moved gitlinks."
        )
    return failures


def report(resolved: list[dict[str, str]]) -> None:
    width = max(len(r["path"]) for r in resolved)
    sys.stderr.write("Vendored submodule pointers (as recorded in HEAD):\n")
    for rec in resolved:
        mode = f"branch:{rec['branch']}" if rec["branch"] else "pinned"
        sys.stderr.write(f"  {rec['path']:<{width}}  {rec['sha']}  {rec['describe']:<24}  {mode}\n")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="gu pins", description=__doc__.splitlines()[0])
    ap.add_argument("--report", action="store_true", help="print resolved SHAs and tracking mode")
    ap.add_argument(
        "--require-reachable",
        action="store_true",
        help="fail if a gitlink is not reachable from a remote branch",
    )
    ap.add_argument(
        "--require-pinned",
        action="store_true",
        help="fail if .gitmodules tracks a branch",
    )
    ap.add_argument(
        "--require-branch",
        metavar="NAME",
        help="fail if any submodule tracks a branch other than NAME",
    )
    ap.add_argument(
        "--fetch-timeout",
        type=int,
        default=_DEFAULT_FETCH_TIMEOUT_SECONDS,
        metavar="SECONDS",
        help=f"timeout for the reachability fetch probe (default {_DEFAULT_FETCH_TIMEOUT_SECONDS})",
    )
    args = ap.parse_args(argv)
    if args.require_pinned and args.require_branch:
        ap.error("--require-pinned and --require-branch are mutually exclusive")
    if not (args.report or args.require_reachable or args.require_pinned or args.require_branch):
        args.report = True
    try:
        root = find_root()
        resolved = [resolve(root, rec) for rec in read_submodules(root)]
    except WorkspaceError as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 2
    if args.report:
        report(resolved)
    failures: list[str] = []
    try:
        if args.require_reachable:
            failures += check_reachable(root, resolved, fetch_timeout=args.fetch_timeout)
    except WorkspaceError as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 2
    if args.require_pinned:
        failures += check_pinned(resolved)
    if args.require_branch:
        failures += check_branch(resolved, args.require_branch)
    for msg in failures:
        sys.stderr.write(f"error: {msg}\n")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
