#!/usr/bin/env python3
"""Progress record and tree for /gu-wtf-implement.

State: <git common dir>/gu-implement/<name>.json, shared by every worktree of the
repo and never committed. One writer by convention: the coordination session.
Every write is locked and atomic, so a killed run leaves the last complete record.
Recovery: `show <name>` prints it; delete the file by hand to start over.
Rollback: none needed, the file only describes work; git holds the work itself.

Exit: 0 done; 1 bad usage or unknown name, step or status; 2 the record cannot be
read or written (nothing is changed).

Python 3.9+, standard library only.
"""

from __future__ import annotations

import argparse
import contextlib
import fcntl
import json
import os
import subprocess
import sys
import time
from pathlib import Path

NAME_CHARS = set("abcdefghijklmnopqrstuvwxyz0123456789-")
STATUSES = ("pending", "running", "done", "failed", "blocked")
SPEND_TIMEOUT_SECONDS = 200


class Refused(Exception):
    """A precondition is not met."""


def state_dir() -> Path:
    out = subprocess.run(
        ["git", "rev-parse", "--git-common-dir"], capture_output=True, text=True, check=False
    )
    if out.returncode != 0:
        raise Refused("not inside a git repository")
    return Path(out.stdout.strip()).resolve() / "gu-implement"


def path_of(name: str) -> Path:
    if not name or not set(name) <= NAME_CHARS:
        raise Refused(f"not a valid name: {name!r}")
    return state_dir() / f"{name}.json"


def load(name: str) -> dict:
    path = path_of(name)
    if not path.exists():
        raise Refused(f"no record for {name!r}; run init first")
    return json.loads(path.read_text(encoding="utf-8"))


def save(path: Path, data: dict) -> None:
    tmp = path.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, path)


@contextlib.contextmanager
def locked(name: str):
    path = path_of(name)
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path.with_suffix(".lock"), "w", encoding="utf-8") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        yield path


def stamp(item: dict, status: str, now: float) -> None:
    """Set a status and keep the start and end times that go with it."""
    if status == "running":
        item.setdefault("started", now)
        item.pop("ended", None)
    elif status in ("done", "failed"):
        item.setdefault("started", now)
        item["ended"] = now
    item["status"] = status


def init(args, now: float) -> str:
    with locked(args.name) as path:
        if path.exists():
            return f"resume: {path} already holds this run; nothing changed"
        save(
            path,
            {
                "name": args.name,
                "plan": args.plan,
                "created": now,
                "steps": [{"title": t, "status": "pending"} for t in args.titles],
                "sessions": {},
                "assumptions": [],
                "pauses": [],
            },
        )
    return f"created: {path}"


def update(args, now: float) -> str:
    with locked(args.name) as path:
        data = load(args.name)
        if args.command == "step":
            if not 1 <= args.number <= len(data["steps"]):
                raise Refused(f"no step {args.number}; the run has {len(data['steps'])}")
            step = data["steps"][args.number - 1]
            stamp(step, args.status, now)
            if args.detail is not None:
                step["detail"] = args.detail
        elif args.command == "session":
            row = data["sessions"].setdefault(args.key, {"kind": "session"})
            for field in ("title", "step", "kind", "id"):
                value = getattr(args, field)
                if value is not None:
                    row[field] = value
            stamp(row, args.status, now)
        elif args.command == "assume":
            if args.text not in data["assumptions"]:
                data["assumptions"].append(args.text)
        elif args.command == "pause":
            if not data["pauses"] or "ended" in data["pauses"][-1]:
                data["pauses"].append({"started": now, "reason": args.reason})
        elif args.command == "resume":
            if data["pauses"] and "ended" not in data["pauses"][-1]:
                data["pauses"][-1]["ended"] = now
        save(path, data)
    return "ok"


def duration(seconds: float) -> str:
    minutes = int(seconds // 60)
    if minutes >= 60:
        return f"{minutes // 60}h{minutes % 60:02d}m"
    return f"{minutes}m" if minutes else f"{int(seconds)}s"


def elapsed(item: dict, now: float) -> str:
    if "started" not in item:
        return "-"
    return duration(item.get("ended", now) - item["started"])


def walk(nodes: list):
    for node in nodes:
        yield node
        yield from walk(node.get("children", []))


def read_costs(cost_id: str | None) -> tuple[float | None, dict, str]:
    """Return (subtree total, {session id: subtree total}, why unknown) from `gu spend`."""
    if not cost_id:
        return None, {}, "no session id given"
    try:
        out = subprocess.run(
            ["gu", "spend", "--session", cost_id, "--json"],
            capture_output=True,
            text=True,
            check=False,
            timeout=SPEND_TIMEOUT_SECONDS,
        )
        if out.returncode != 0:
            return None, {}, (out.stderr.strip().splitlines() or ["gu spend failed"])[-1]
        nodes = list(walk(json.loads(out.stdout)))
    except (OSError, subprocess.TimeoutExpired, ValueError) as exc:
        return None, {}, str(exc)
    by_id = {}
    for node in nodes:
        for key in [node.get("key"), *node.get("cli_ids", [])]:
            by_id[key] = node.get("total_usd")
    if cost_id not in by_id:
        return None, {}, "this session is not in the spend report yet"
    return by_id[cost_id], by_id, ""


def session_line(key: str, row: dict, costs: dict, now: float) -> str:
    if row.get("kind") == "agent":
        money = "(in session cost)"
    else:
        value = costs.get(row.get("id"))
        money = "$?" if value is None else f"${value:,.2f}"
    title = row.get("title") or key
    return f"{row.get('kind', 'session')} {title}  {row['status']}  {elapsed(row, now)}  {money}"


def branch(lines: list[str], lead: str = "") -> list[str]:
    return [lead + ("└─ " if i == len(lines) - 1 else "├─ ") + text for i, text in enumerate(lines)]


def render(data: dict, total: float | None, costs: dict, why: str, now: float) -> str:
    steps = data["steps"]
    paused = sum(p.get("ended", now) - p["started"] for p in data["pauses"])
    done = sum(s["status"] == "done" for s in steps)
    money = f"est $? ({why})" if total is None else f"est ${total:,.2f}"
    head = (
        f"{data['name']}: {done} of {len(steps)} steps done  "
        f"elapsed {duration(now - data['created'])} (paused {duration(paused)})  {money}"
    )
    out = [head]
    loose = [
        (k, r) for k, r in data["sessions"].items() if not 1 <= (r.get("step") or 0) <= len(steps)
    ]
    total_rows = len(steps) + len(loose)
    for number, step in enumerate(steps, 1):
        last = number == total_rows
        text = f"Step ({number} of {len(steps)})  {step['status']}  {elapsed(step, now)}  "
        text += step["title"] + (f": {step['detail']}" if step.get("detail") else "")
        out.append(("└─ " if last else "├─ ") + text)
        own = [
            session_line(k, r, costs, now)
            for k, r in data["sessions"].items()
            if r.get("step") == number
        ]
        out += branch(own, "   " if last else "│  ")
    out += branch([session_line(k, r, costs, now) for k, r in loose])
    if data["pauses"] and "ended" not in data["pauses"][-1]:
        out.append(f"PAUSED: {data['pauses'][-1]['reason']}")
    return "\n".join(out)


def show(args, now: float) -> str:
    data = load(args.name)
    total, costs, why = read_costs(args.cost_id)
    return render(data, total, costs, why, now)


def assumptions(args, now: float) -> str:
    rows = load(args.name)["assumptions"]
    return "\n".join(f"{i}. {text}" for i, text in enumerate(rows, 1)) or "none recorded"


def parser() -> argparse.ArgumentParser:
    top = argparse.ArgumentParser(prog="implement-progress.py", description=__doc__.split("\n")[0])
    sub = top.add_subparsers(dest="command", required=True)

    def add(command: str, handler, text: str) -> argparse.ArgumentParser:
        item = sub.add_parser(command, help=text)
        item.add_argument("name")
        item.set_defaults(handler=handler)
        return item

    p = add("init", init, "create the record, or keep an existing one")
    p.add_argument("--plan", required=True)
    p.add_argument("titles", nargs="+", metavar="step-title")
    p = add("step", update, "set the status of step N")
    p.add_argument("number", type=int)
    p.add_argument("status", choices=STATUSES)
    p.add_argument("--detail")
    p = add("session", update, "record a child session or subagent")
    p.add_argument("key")
    p.add_argument("status", choices=STATUSES)
    p.add_argument("--title")
    p.add_argument("--step", type=int)
    p.add_argument("--kind", choices=("session", "agent"))
    p.add_argument("--id", help="session id, to look up its cost")
    add("assume", update, "record an assumption").add_argument("text")
    add("pause", update, "start a pause").add_argument("reason")
    add("resume", update, "end a pause")
    add("show", show, "print the tree").add_argument("--cost-id", help="this session's id")
    add("assumptions", assumptions, "list the assumptions")
    return top


def main(argv: list[str]) -> int:
    try:
        args = parser().parse_args(argv)
    except SystemExit as exc:
        return 0 if exc.code == 0 else 1
    try:
        sys.stdout.write(args.handler(args, time.time()) + "\n")
    except Refused as exc:
        sys.stderr.write(f"implement: {exc}\n")
        return 1
    except (OSError, ValueError, KeyError) as exc:
        sys.stderr.write(f"implement: cannot read or write the record: {exc!r}\n")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
