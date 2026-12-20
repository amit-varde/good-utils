"""Read session logs and assign every API message to exactly one session.

A forked session's log repeats its parent's messages, so pricing the logs as
they are counts a message once but not always for the right session. This module
gives each message to the first session that holds it, parents first, and writes
a copy of the logs in which each message appears only under its owner.

The copy holds usage numbers, IDs, timestamps, model and working folder. It holds
no conversation text.

Failure: any log or record that cannot be read or parsed raises ``SpendError``.
The one exception is an unfinished last line, which a running session produces.
Nothing is written except the copy the caller asks for.
"""

from __future__ import annotations

import json
import os
from collections.abc import Iterator
from dataclasses import dataclass, field
from pathlib import Path

from spend.config import Config
from spend.errors import SpendError

_ROW_KEYS = (
    "type",
    "timestamp",
    "requestId",
    "sessionId",
    "isSidechain",
    "version",
    "cwd",
    "uuid",
    "isApiErrorMessage",
    "costUSD",
)
_MESSAGE_KEYS = ("id", "model", "usage", "role")
_TOKEN_KEYS = (
    "input_tokens",
    "output_tokens",
    "cache_creation_input_tokens",
    "cache_read_input_tokens",
)


@dataclass
class UsageRow:
    """One log line that carries token usage."""

    relpath: Path
    message_id: str | None
    tokens: int
    output_tokens: int
    data: dict


@dataclass
class Log:
    """One CLI session: its main log plus its subagent logs."""

    cli_id: str
    source: str
    created: float
    rows: list[UsageRow] = field(default_factory=list)
    requested_by: set[str] = field(default_factory=set)
    title: str = ""
    first: str = ""
    last: str = ""
    cost_state_usd: float | None = None
    cost_state_messages: set[str] | None = None
    cost_state_at: str = ""


@dataclass
class Session:
    """One session as the user knows it. It may span several CLI logs."""

    key: str
    logs: list[Log]
    title: str
    source: str
    created: float
    fork_of: str | None = None
    started_by: str | None = None
    owned: list[UsageRow] = field(default_factory=list)

    @property
    def cli_ids(self) -> list[str]:
        return [log.cli_id for log in self.logs]

    @property
    def parent(self) -> tuple[str | None, str | None]:
        """``(parent key, link kind)``; a fork link wins over a started link."""
        if self.fork_of:
            return self.fork_of, "fork"
        if self.started_by:
            return self.started_by, "started"
        return None, None

    @property
    def message_ids(self) -> set[str]:
        return {row.message_id for row in self.owned if row.message_id}

    def _best_rows(self) -> dict[str, UsageRow]:
        """One row per message: a streamed message is logged several times."""
        best: dict[str, UsageRow] = {}
        for index, row in enumerate(self.owned):
            key = row.message_id or f"line-{index}"
            if key not in best or row.tokens > best[key].tokens:
                best[key] = row
        return best

    @property
    def tokens(self) -> int:
        return sum(row.tokens for row in self._best_rows().values())

    @property
    def output_tokens(self) -> int:
        return sum(row.output_tokens for row in self._best_rows().values())

    @property
    def first(self) -> str:
        return min((log.first for log in self.logs if log.first), default="")

    @property
    def last(self) -> str:
        return max((log.last for log in self.logs if log.last), default="")

    @property
    def recorded_usd(self) -> float | None:
        """Claude Code's own figure, or None when it is not usable.

        Claude Code saves it when a run ends. It is unusable when there is none,
        when the log has messages newer than it, when the session spans several
        logs (the figures may overlap) and when it is zero although the session
        has work of its own.
        """
        if len(self.logs) != 1:
            return None
        log = self.logs[0]
        value = log.cost_state_usd
        # Subagent logs are read after the main log, so their rows are placed by
        # time: only one later than the save is work the figure does not cover.
        if log.cost_state_messages is not None and any(
            row.message_id
            and row.message_id not in log.cost_state_messages
            and str(row.data.get("timestamp", "")) > log.cost_state_at
            for row in log.rows
        ):
            return None
        if value is None or (value == 0 and self.output_tokens > 0):
            return None
        return value


def _lines(path: Path) -> Iterator[dict]:
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            for number, line in enumerate(handle, 1):
                if not line.strip():
                    continue
                try:
                    value = json.loads(line)
                except json.JSONDecodeError as exc:
                    if not line.endswith("\n"):
                        return  # a running session is still writing this line
                    raise SpendError(f"{path}:{number}: not valid JSON ({exc.msg})") from exc
                if isinstance(value, dict):
                    yield value
    except OSError as exc:
        raise SpendError(f"cannot read {path}: {exc}") from exc


def _token_count(usage: dict, keys: tuple[str, ...]) -> int:
    return sum(value for key in keys if isinstance(value := usage.get(key), int))


def _read_file(path: Path, relpath: Path, log: Log, main: bool) -> None:
    for entry in _lines(path):
        stamp = entry.get("timestamp")
        if isinstance(stamp, str):
            log.first = min(log.first, stamp) if log.first else stamp
            log.last = max(log.last, stamp)
        if main:
            kind = entry.get("type")
            if kind == "cost-state" and isinstance(entry.get("totalCostUSD"), int | float):
                log.cost_state_usd = float(entry["totalCostUSD"])
                log.cost_state_messages = {r.message_id for r in log.rows if r.message_id}
                log.cost_state_at = log.last
            elif kind == "custom-title" and entry.get("customTitle"):
                log.title = str(entry["customTitle"])
            elif kind == "ai-title" and entry.get("aiTitle") and not log.title:
                log.title = str(entry["aiTitle"])
            requester = entry.get("requestSessionId")
            if isinstance(requester, str) and requester != log.cli_id:
                log.requested_by.add(requester)
        message = entry.get("message")
        if not isinstance(message, dict) or not isinstance(message.get("usage"), dict):
            continue
        row = {key: entry[key] for key in _ROW_KEYS if key in entry}
        row["message"] = {key: message[key] for key in _MESSAGE_KEYS if key in message}
        log.rows.append(
            UsageRow(
                relpath=relpath,
                message_id=message.get("id"),
                tokens=_token_count(message["usage"], _TOKEN_KEYS),
                output_tokens=_token_count(message["usage"], ("output_tokens",)),
                data=row,
            )
        )


def _created(path: Path) -> float:
    info = path.stat()
    return getattr(info, "st_birthtime", info.st_mtime)


def _read_projects(projects: Path, source: str, logs: dict[str, Log]) -> None:
    """Add every session log under one ``projects`` folder to ``logs``."""
    if not projects.is_dir():
        return
    for path in sorted(projects.glob("*/*.jsonl")):
        cli_id = path.stem
        log = logs.get(cli_id) or Log(cli_id=cli_id, source=source, created=_created(path))
        logs[cli_id] = log
        _read_file(path, path.relative_to(projects), log, main=True)
        for sub in sorted((path.parent / cli_id / "subagents").rglob("*.jsonl")):
            _read_file(sub, sub.relative_to(projects), log, main=False)


def _records(root: Path) -> list[dict]:
    records = []
    if not root.is_dir():
        return records
    for path in sorted(root.glob("*/*/local_*.json")):
        try:
            record = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise SpendError(f"cannot read desktop record {path}: {exc}") from exc
        if isinstance(record, dict) and record.get("sessionId"):
            records.append(record)
    return records


def read_sessions(config: Config) -> list[Session]:
    """Return every session found, with its links, but no messages assigned yet.

    Raises:
        SpendError: a log or record is unreadable, or logs exist but none holds
            token usage (the log format has changed).
    """
    logs: dict[str, Log] = {}
    _read_projects(config.claude_dir / "projects", "code", logs)
    cowork = config.cowork_sessions_dir
    if cowork.is_dir():
        for projects in sorted(cowork.glob("*/*/local_*/.claude/projects")):
            _read_projects(projects, "cowork", logs)
    if logs and not any(log.rows for log in logs.values()):
        raise SpendError("no token usage found in any log; the log format may have changed")

    records = _records(config.desktop_sessions_dir) + _records(cowork)
    sessions: dict[str, Session] = {}
    by_cli: dict[str, str] = {}
    for record in sorted(records, key=lambda r: r.get("createdAt") or 0):
        ids = [*(record.get("priorCliSessionIds") or []), record.get("cliSessionId")]
        found = [logs[i] for i in dict.fromkeys(ids) if i in logs and i not in by_cli]
        if not found:
            continue
        key = record["sessionId"]
        created = (record.get("createdAt") or 0) / 1000 or min(log.created for log in found)
        sessions[key] = Session(
            key=key,
            logs=sorted(found, key=lambda log: log.created),
            title=record.get("title") or found[-1].title,
            source=found[-1].source,
            created=created,
        )
        by_cli.update({log.cli_id: key for log in found})
    for cli_id, log in logs.items():
        if cli_id not in by_cli:
            sessions[cli_id] = Session(
                key=cli_id, logs=[log], title=log.title, source=log.source, created=log.created
            )
            by_cli[cli_id] = cli_id

    for record in records:
        session = sessions.get(record["sessionId"])
        if session is None:
            continue
        fork = record.get("forkedFromSessionId")
        spawned = record.get("spawnedFrom")
        if fork in sessions and fork != session.key:
            session.fork_of = fork
        if isinstance(spawned, dict) and spawned.get("sessionId") in sessions:
            if spawned["sessionId"] != session.key:
                session.started_by = spawned["sessionId"]
    for session in sessions.values():  # forks made in the terminal have no record
        if session.fork_of:
            continue
        for log in session.logs:
            parents = sorted(by_cli[i] for i in log.requested_by if i in by_cli)
            parents = [key for key in parents if key != session.key]
            if parents:
                session.fork_of = parents[0]
                break
    return list(sessions.values())


def assign(sessions: list[Session], claimed: set[str]) -> None:
    """Give each message to one session, parents before children.

    Args:
        sessions: from ``read_sessions``; their ``owned`` lists are filled.
        claimed: message IDs already counted for a session whose log is gone
            (from the ledger). No remaining session may take them again.
    """
    by_key = {session.key: session for session in sessions}
    order: list[Session] = []
    visiting: set[str] = set()

    def visit(session: Session) -> None:
        if session.key in visiting:
            return
        visiting.add(session.key)
        for parent in (session.fork_of, session.started_by):
            if parent in by_key:
                visit(by_key[parent])
        order.append(session)

    for session in sorted(sessions, key=lambda s: (s.created, s.key)):
        visit(session)

    seen = set(claimed)
    for session in order:
        taken: set[str] = set()
        session.owned = []
        for log in session.logs:
            for row in log.rows:
                if row.message_id is None:
                    session.owned.append(row)
                elif row.message_id not in seen:
                    session.owned.append(row)
                    taken.add(row.message_id)
        seen |= taken


def write_split(sessions: list[Session], target: Path) -> None:
    """Write the owned rows as a Claude config folder that ``ccusage`` can read."""
    files: dict[Path, list[str]] = {}
    for session in sessions:
        for row in session.owned:
            files.setdefault(row.relpath, []).append(json.dumps(row.data))
    os.makedirs(target / "projects", mode=0o700, exist_ok=True)
    for relpath, lines in files.items():
        path = target / "projects" / relpath
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        path.write_text("\n".join(lines) + "\n", encoding="utf-8")
