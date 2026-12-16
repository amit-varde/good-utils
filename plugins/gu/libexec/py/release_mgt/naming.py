"""Work-branch names. ``NAME`` is a slug or a ticket ID, never a version number.

The branch prefixes come from ``workspace.yaml`` (``major_branch_prefix``,
``minor_branch_prefix``, ``patch_branch_prefix``); nothing here assumes their values.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any

from release_mgt.errors import CommandError

_NAME = re.compile(r"^[A-Za-z][A-Za-z0-9._-]*$")


@dataclass(frozen=True)
class WorkBranch:
    kind: str
    major: int
    minor: int | None
    name: str
    full: str


def validate_name(name: str) -> str:
    """Accept a slug, a ticket ID such as ``ABC-123``, or a title. Spaces become hyphens."""
    slug = "-".join(name.split())
    if not _NAME.fullmatch(slug):
        raise CommandError(
            f"NAME must be a slug or a ticket ID starting with a letter, not {name!r}"
        )
    return slug


def minor_branch(prefix: str, major: int, name: str) -> str:
    return f"{prefix}{major}-{validate_name(name)}"


def patch_branch(prefix: str, major: int, minor: int, name: str) -> str:
    return f"{prefix}{major}-{minor}-{validate_name(name)}"


def major_branch(prefix: str, major: int, name: str) -> str:
    return f"{prefix}{major}-{validate_name(name)}"


def parse_work_branch(full: str, ws: dict[str, Any]) -> WorkBranch | None:
    """Return the work branch, or ``None`` when ``full`` is not one of the three shapes."""
    patterns = (
        ("major", ws["major_branch_prefix"], re.compile(r"^(\d+)-(.+)$")),
        ("minor", ws["minor_branch_prefix"], re.compile(r"^(\d+)-(.+)$")),
        ("patch", ws["patch_branch_prefix"], re.compile(r"^(\d+)-(\d+)-(.+)$")),
    )
    for kind, prefix, pattern in patterns:
        if not full.startswith(prefix):
            continue
        match = pattern.fullmatch(full[len(prefix) :])
        if match is None:
            return None
        if kind == "patch":
            return WorkBranch(kind, int(match.group(1)), int(match.group(2)), match.group(3), full)
        return WorkBranch(kind, int(match.group(1)), None, match.group(2), full)
    return None
