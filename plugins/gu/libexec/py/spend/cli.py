"""The ``gu spend`` command line.

Exit codes: 0 done; 1 a precondition is not met (bad argument, ``ccusage`` not
installed); 2 the logs, ledger or settings could not be read or priced. On 1 or 2
nothing is printed as a total and the ledger is unchanged.
"""

from __future__ import annotations

import argparse
import datetime
import json
import sys

from spend import config as settings
from spend import pricing, report
from spend.errors import SetupError, SpendError


def _date(text: str) -> str:
    try:
        return datetime.date.fromisoformat(text).isoformat()
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"not a date (YYYY-MM-DD): {text}") from exc


def _live(text: str) -> tuple[str, float]:
    session, sep, value = text.partition("=")
    try:
        if not (session and sep):
            raise ValueError
        return session, float(value)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"expected SESSION_ID=DOLLARS, got {text}") from exc


class _Parser(argparse.ArgumentParser):
    def error(self, message: str):
        sys.stderr.write(f"gu: spend: {message}\n")
        raise SystemExit(1)


def parser() -> argparse.ArgumentParser:
    top = _Parser(
        prog="gu spend",
        description="Estimated cost per Claude Code session, at API list price.",
    )
    top.add_argument("action", nargs="?", default="report", choices=("report", "setup"))
    top.add_argument("--session", help="show only the tree that holds this session")
    top.add_argument("--all", action="store_true", help="show every tree, even with --session")
    top.add_argument("--since", type=_date, help="trees active since this date (whole cost shown)")
    top.add_argument(
        "--live",
        type=_live,
        action="append",
        default=[],
        metavar="SESSION_ID=DOLLARS",
        help="Claude Code's current figure for a running session",
    )
    top.add_argument("--json", action="store_true", help="print the tree as JSON")
    top.add_argument("--quiet", action="store_true", help="update the ledger and print nothing")
    return top


def main(argv: list[str]) -> int:
    args = parser().parse_args(argv)
    try:
        config = settings.load()
        if args.action == "setup":
            target = pricing.setup(config)
            sys.stdout.write(f"ccusage {pricing.pinned_version()} installed in {target}\n")
            return 0
        rows = report.refresh(config, dict(args.live))
        if args.quiet:
            return 0
        roots = report.build_tree(rows, config.tree_links)
        only = None if args.all or args.since else args.session
        roots = report.select(roots, only, args.since)
        if args.json:
            sys.stdout.write(json.dumps(report.as_json(roots), indent=2) + "\n")
        else:
            sys.stdout.write(report.render(roots, config, args.session, args.since) + "\n")
        return 0
    except SetupError as exc:
        sys.stderr.write(f"gu: spend: {exc}\n")
        return 1
    except (SpendError, OSError) as exc:
        sys.stderr.write(f"gu: spend: {exc}\n")
        return 2
