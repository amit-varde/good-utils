"""Subprocess git and gh. Tests pass a fake with the same ``run`` method."""

from __future__ import annotations

import subprocess
from dataclasses import dataclass
from pathlib import Path

from release_mgt.errors import WorkspaceError


@dataclass(frozen=True)
class Result:
    returncode: int
    stdout: str
    stderr: str


class Git:
    def run(self, *args: str, cwd: Path, check: bool = True) -> Result:
        return _run("git", args, cwd, check)


class Gh:
    def run(self, *args: str, cwd: Path, check: bool = True) -> Result:
        return _run("gh", args, cwd, check)


def _run(program: str, args: tuple[str, ...], cwd: Path, check: bool) -> Result:
    try:
        proc = subprocess.run(  # noqa: S603 - fixed argv, no shell
            [program, *args],
            cwd=cwd,
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError as exc:
        raise WorkspaceError(f"could not run {program}: {exc}") from exc
    result = Result(proc.returncode, proc.stdout, proc.stderr)
    if check and result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        raise WorkspaceError(f"{program} {' '.join(args)} failed in {cwd}: {detail}")
    return result
