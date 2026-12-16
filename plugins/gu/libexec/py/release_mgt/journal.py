"""Resume journal for the ``gu dev`` commands that write to several repos.

``start-*`` and ``bump-version(s)`` change several repos one after another: branches,
version files, commits, a tag, pushes. A run that is killed halfway leaves some repos done
and others not. Before its first write, such a command records its plan here; after its last
step it removes the record. When the command finds a record on its next run, it carries out
the recorded plan instead of planning again, skipping every step that is already done, so a
re-run finishes the work and never does it twice (a second version bump, say).

Where the state lives: one JSON file, ``<git dir of the product repo>/gu/dev-journal.json``
(``git rev-parse --git-path``, so a linked worktree has its own). It is never committed or
pushed. Who mutates it: only this package. Rollback: delete the file to abandon an
unfinished run; the repos then hold whatever that run had already written, which ``gu dev
status`` and ``git log`` show.

Writes go to a temporary file in the same directory and are moved into place with
``os.replace``, so a kill leaves either the old file or the new one, never half of one.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path
from typing import Any, Protocol

from release_mgt.errors import WorkspaceError

JOURNAL = "gu/dev-journal.json"
SCHEMA = 1


class _Runner(Protocol):
    def run(self, *args: str, cwd: Path, check: bool = True) -> Any: ...


def path_for(git: _Runner, repo: Path) -> Path:
    """The journal file of the product repo checked out at ``repo``."""
    out = git.run("rev-parse", "--git-path", JOURNAL, cwd=repo).stdout.strip()
    path = Path(out)
    return path if path.is_absolute() else repo / path


def load(path: Path) -> dict[str, Any] | None:
    """The recorded plan, or ``None`` when no run is unfinished."""
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except OSError as exc:
        raise WorkspaceError(f"cannot read {path}: {exc}") from exc
    try:
        data = json.loads(text)
    except ValueError as exc:
        raise WorkspaceError(
            f"{path} is not valid JSON ({exc}); delete it after checking the repos by hand"
        ) from exc
    if not isinstance(data, dict) or data.get("schema") != SCHEMA:
        raise WorkspaceError(
            f"{path} was not written by this version of gu dev; delete it after checking "
            "the repos by hand"
        )
    return data


def save(path: Path, record: dict[str, Any]) -> None:
    """Record ``record`` as the unfinished run's plan."""
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        write_atomic(path, json.dumps({"schema": SCHEMA, **record}, indent=2) + "\n")
    except OSError as exc:
        raise WorkspaceError(f"cannot write {path}: {exc}") from exc


def clear(path: Path) -> None:
    """Forget the plan: the run finished."""
    try:
        path.unlink()
    except FileNotFoundError:
        pass
    except OSError as exc:
        raise WorkspaceError(f"cannot remove {path}: {exc}") from exc


def write_atomic(path: Path, text: str) -> None:
    """Replace ``path`` with ``text`` in one step, keeping its permission bits."""
    mode = None
    try:
        mode = path.stat().st_mode & 0o7777
    except FileNotFoundError:
        pass
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as handle:
            handle.write(text)
        if mode is not None:
            os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except FileNotFoundError:
            pass
        raise
