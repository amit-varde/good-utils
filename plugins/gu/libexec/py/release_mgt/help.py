"""Colored help for the ``gu dev`` command."""

from __future__ import annotations

import os
import sys
from dataclasses import dataclass

PROG = "gu dev"
_SUMMARY = "Drive one product repo and the submodules named in its workspace.yaml."


@dataclass(frozen=True)
class Command:
    name: str
    summary: str
    group: str
    aliases: tuple[str, ...] = ()
    usage: str = ""
    options: tuple[tuple[str, str], ...] = ()


COMMANDS: tuple[Command, ...] = (
    Command(
        "start-minor",
        "branch minor/<MM>-<name> from a product tag",
        "Start",
        usage="--name <name> [--release <MM.NN.pp>]",
        options=(
            ("--name <name>", "branch title"),
            ("--release <MM.NN.pp>", "product tag to branch from"),
        ),
    ),
    Command(
        "start-bugfix",
        "branch patch/<MM>-<NN>-<name> from a product tag",
        "Start",
        aliases=("start-patch",),
        usage="--name <name> [--release <MM.NN.pp>]",
        options=(
            ("--name <name>", "branch title"),
            ("--release <MM.NN.pp>", "product tag to branch from"),
        ),
    ),
    Command(
        "start-feature",
        "branch major/<new MM>-<name> and set MM+1.0.0",
        "Start",
        aliases=("start-major",),
        usage="--name <name>",
        options=(("--name <name>", "branch title"),),
    ),
    Command(
        "sync",
        "move gitlinks to each tracked branch tip",
        "Workspace",
    ),
    Command(
        "finish",
        "point .gitmodules back at the default branch",
        "Workspace",
        usage="[--force]",
        options=(("--force", "run even when origin does not contain the merge"),),
    ),
    Command(
        "status",
        "show the branch and cleanliness of every repo",
        "Workspace",
    ),
    Command(
        "repo-versions",
        "report versions; write nothing",
        "Workspace",
    ),
    Command(
        "repo-versions-update",
        "check out the product tag named by pyproject.toml",
        "Workspace",
    ),
    Command(
        "bump-version",
        "write an explicit release and tag it",
        "Release",
        usage="[--major N] [--minor N] [--patch N]",
        options=(
            ("--major N", "set MM"),
            ("--minor N", "select the minor rule"),
            ("--patch N", "select the patch rule"),
        ),
    ),
    Command(
        "bump-versions",
        "increment from the branch name",
        "Release",
    ),
    Command(
        "ci",
        "push the work branch and annotated tags",
        "Release",
    ),
    Command(
        "pr",
        "open one pull request per repo ahead of the default branch",
        "Release",
    ),
    Command(
        "pr-merge",
        "merge every open pull request, or merge none",
        "Release",
    ),
)

_GLOBAL = (
    ("-h, --help", "show this help message and exit"),
    ("--dry-run", "print actions and write nothing"),
)

_GROUPS = ("Start", "Workspace", "Release")


class _Paint:
    def __init__(self, enabled: bool) -> None:
        self.enabled = enabled

    def __call__(self, text: str, *codes: str) -> str:
        if not self.enabled or not text or not codes:
            return text
        return f"\033[{';'.join(codes)}m{text}\033[0m"


def use_color(stream: object | None = None) -> bool:
    """Color when the stream is a terminal and ``NO_COLOR`` is unset.

    ``GU_COLOR=always|never`` (set by ``gu``, or by the user) decides first: on a terminal ``gu``
    pipes a command's output through its formatter, so the stream is not a terminal here.
    """
    if os.environ.get("NO_COLOR"):
        return False
    mode = os.environ.get("GU_COLOR", "auto")
    if mode == "always":
        return True
    if mode == "never":
        return False
    target = sys.stdout if stream is None else stream
    isatty = getattr(target, "isatty", None)
    return bool(isatty and isatty())


def canonical(name: str) -> str | None:
    for command in COMMANDS:
        if name == command.name or name in command.aliases:
            return command.name
    return None


def help_subject(argv: list[str]) -> str | None:
    """Return ``""`` for top-level help, a command name, or ``None`` when not asked."""
    if not any(arg in ("-h", "--help") for arg in argv):
        return None
    for arg in argv:
        if arg.startswith("-"):
            continue
        found = canonical(arg)
        if found is not None:
            return found
    return ""


def render_help(subject: str, *, color: bool) -> str:
    paint = _Paint(color)
    if subject:
        return _command_page(_command(subject), paint)
    return _main_page(paint)


def _command(name: str) -> Command:
    found = canonical(name)
    for command in COMMANDS:
        if command.name == found:
            return command
    raise KeyError(name)


def _main_page(paint: _Paint) -> str:
    width = max(len(command.name) for command in COMMANDS)
    lines = _banner(paint)
    lines.append("")
    lines.append(f"  {paint('Usage', '1', '33')}")
    lines.append(f"    {paint(PROG, '1', '96')} {paint('<command>', '36')} [options]")
    for group in _GROUPS:
        lines.append("")
        lines.append(f"  {paint(group, '1', '33')}")
        for command in COMMANDS:
            if command.group != group:
                continue
            lines.append(f"    {paint(command.name.ljust(width), '1', '32')}  {command.summary}")
    lines.append("")
    lines.append(f"  {paint('Aliases', '1', '33')}")
    alias_width = max(len(alias) for command in COMMANDS for alias in command.aliases)
    for command in COMMANDS:
        for alias in command.aliases:
            lines.append(f"    {paint(alias.ljust(alias_width), '2')}  {paint(command.name, '32')}")
    lines.extend(_options(paint, _GLOBAL, width))
    lines.append("")
    return "\n".join(lines)


def _command_page(command: Command, paint: _Paint) -> str:
    lines = [
        f"  {paint(PROG, '1', '96')} {paint(command.name, '1', '32')}",
        paint("  " + "─" * (len(PROG) + 1 + len(command.name)), "36"),
        "",
        f"  {command.summary}",
        "",
        f"  {paint('Usage', '1', '33')}",
        f"    {paint(PROG, '1', '96')} {paint(command.name, '32')}"
        + (f" {command.usage}" if command.usage else "")
        + " [--dry-run]",
    ]
    options = command.options + _GLOBAL
    width = max(len(label) for label, _summary in options)
    lines.extend(_options(paint, options, width))
    if command.aliases:
        lines.append("")
        lines.append(f"  {paint('Aliases', '1', '33')}")
        for alias in command.aliases:
            lines.append(f"    {paint(alias, '2')}")
    lines.append("")
    return "\n".join(lines)


def _banner(paint: _Paint) -> list[str]:
    return [
        f"  {paint(PROG, '1', '96')}",
        paint("  " + "─" * len(PROG), "36"),
        "",
        f"  {_SUMMARY}",
    ]


def _options(paint: _Paint, options: tuple[tuple[str, str], ...], width: int) -> list[str]:
    lines = ["", f"  {paint('Options', '1', '33')}"]
    for label, summary in options:
        lines.append(f"    {paint(label.ljust(width), '36')}  {summary}")
    return lines
