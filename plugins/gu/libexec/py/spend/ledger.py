"""Per-session totals that outlive the logs.

Claude Code deletes old logs. The ledger keeps one JSON line per session with its
total and the IDs of the messages it was charged for. The IDs stop a fork from
being charged again for its parent's messages once the parent's log is gone.

State: ``<state_dir>/ledger.jsonl``, written only by this module, under an
exclusive lock, by writing a new file and renaming it into place. The previous
file is kept as ``ledger.jsonl.bak``. A killed run leaves the old file. To roll
back, copy the ``.bak`` over the ledger.
"""

from __future__ import annotations

import contextlib
import fcntl
import json
import os
import shutil
from collections.abc import Iterator
from dataclasses import asdict, dataclass, field
from pathlib import Path

from spend.errors import SpendError

SCHEMA = 1


@dataclass
class Row:
    """One session's totals, as stored and as reported."""

    key: str
    cli_ids: list[str]
    title: str
    source: str
    parent: str | None
    link: str | None
    own_usd: float
    tokens: int
    unpriced: bool
    recorded_usd: float | None
    first: str
    last: str
    message_ids: list[str] = field(default_factory=list)
    recorded_tokens: int | None = None
    schema: int = SCHEMA


@contextlib.contextmanager
def locked(state_dir: Path) -> Iterator[None]:
    """Hold the ledger's lock, so two sessions cannot mix their writes."""
    state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (state_dir / "ledger.lock").open("w") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield


def load(state_dir: Path) -> dict[str, Row]:
    """Read the ledger.

    Raises:
        SpendError: a line is damaged or written by a newer version.
    """
    path = state_dir / "ledger.jsonl"
    if not path.exists():
        return {}
    rows: dict[str, Row] = {}
    try:
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            data = json.loads(line)
            if data.get("schema") != SCHEMA:
                raise SpendError(f"{path}:{number}: schema {data.get('schema')}, not {SCHEMA}")
            rows[data["key"]] = Row(**data)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        raise SpendError(f"{path} is damaged ({exc}); restore {path}.bak or delete it") from exc
    return rows


def save(state_dir: Path, rows: dict[str, Row]) -> None:
    """Replace the ledger atomically. Call only while holding ``locked``."""
    path = state_dir / "ledger.jsonl"
    new = state_dir / "ledger.jsonl.new"
    with new.open("w", encoding="utf-8") as handle:
        for key in sorted(rows):
            handle.write(json.dumps(asdict(rows[key]), sort_keys=True) + "\n")
        handle.flush()
        os.fsync(handle.fileno())
    os.chmod(new, 0o600)
    if path.exists():
        shutil.copyfile(path, state_dir / "ledger.jsonl.bak")
    os.replace(new, path)


def matches(stored: dict[str, Row], current: dict[str, list[str]]) -> dict[str, str | None]:
    """Pair each stored session with a current one.

    Args:
        stored: the ledger's rows.
        current: CLI session IDs of each session found in the logs, by key.

    Returns:
        For each stored key, the current key that is the same session (same key,
        or a shared CLI ID), or None when its logs are gone.
    """
    owner = {cli_id: key for key, cli_ids in current.items() for cli_id in cli_ids}
    pairs: dict[str, str | None] = {}
    for key, row in stored.items():
        if key in current:
            pairs[key] = key
        else:
            pairs[key] = next((owner[i] for i in row.cli_ids if i in owner), None)
    return pairs


def merge(old: dict[str, Row], fresh: dict[str, Row]) -> dict[str, Row]:
    """Combine what the ledger holds with what the logs show now.

    The logs win, except when they now show fewer tokens than the ledger (part
    of them was deleted): then the stored totals stay. A stored session with no
    logs left is kept as it is. A parent link the logs no longer show is kept.
    """
    merged = dict(fresh)
    pairs = matches(old, {key: row.cli_ids for key, row in fresh.items()})
    for key, stored in old.items():
        match = pairs[key]
        if match is None:
            merged[key] = stored
            continue
        row = merged[match]
        # A stored figure still holds only if the session has not grown since.
        if (
            row.recorded_usd is None
            and stored.recorded_tokens is not None
            and row.tokens <= stored.recorded_tokens
        ):
            row.recorded_usd = stored.recorded_usd
            row.recorded_tokens = stored.recorded_tokens
        if row.parent is None:
            row.parent, row.link = stored.parent, stored.link
        if row.tokens < stored.tokens:
            row.own_usd = stored.own_usd
            row.tokens = stored.tokens
            row.unpriced = stored.unpriced
            row.message_ids = stored.message_ids
            row.recorded_usd = stored.recorded_usd
            row.recorded_tokens = stored.recorded_tokens
            row.cli_ids = sorted(set(row.cli_ids) | set(stored.cli_ids))
            row.first = min(filter(None, (row.first, stored.first)), default="")
    return merged
