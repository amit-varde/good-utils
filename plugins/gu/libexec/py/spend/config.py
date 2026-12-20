"""Settings for ``gu spend``.

Each key is taken from the first file that defines it:

1. the file named by ``$GU_SPEND_CONFIG``,
2. ``~/.claude/spend/spend.yaml``,
3. ``config/spend.yaml`` in the plugin.

``$CLAUDE_CONFIG_DIR``, when set, replaces ``claude_dir``. An unknown key is an
error, so a misspelt setting is never silently ignored.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

import yaml

from spend.errors import SpendError

SHIPPED = Path(__file__).resolve().parents[3] / "config" / "spend.yaml"
LINK_KINDS = ("fork", "started")


@dataclass(frozen=True)
class Config:
    """Resolved settings. Every path is absolute or relative to the caller."""

    claude_dir: Path
    desktop_sessions_dir: Path
    cowork_sessions_dir: Path
    state_dir: Path
    tree_links: tuple[str, ...]
    title_width: int
    ccusage_timeout_seconds: int


def _read(path: Path) -> dict:
    try:
        data = yaml.safe_load(path.read_text(encoding="utf-8")) or {}
    except (OSError, yaml.YAMLError) as exc:
        raise SpendError(f"cannot read {path}: {exc}") from exc
    if not isinstance(data, dict):
        raise SpendError(f"{path}: expected 'key: value' lines")
    return data


def load(shipped: Path = SHIPPED) -> Config:
    """Merge the settings files and return them.

    Raises:
        SpendError: a file is unreadable, has an unknown key or a bad value.
    """
    merged = _read(shipped)
    known = set(merged)
    override = os.environ.get("GU_SPEND_CONFIG")
    extra = [Path.home() / ".claude" / "spend" / "spend.yaml"]
    if override:
        if not Path(override).is_file():
            raise SpendError(f"GU_SPEND_CONFIG names {override}, which is not a file")
        extra.append(Path(override))
    for path in extra:  # later files win
        if not path.is_file():
            continue
        data = _read(path)
        unknown = sorted(set(data) - known)
        if unknown:
            raise SpendError(f"{path}: unknown setting(s): {', '.join(unknown)}")
        merged.update(data)

    def path_of(key: str) -> Path:
        return Path(os.path.expanduser(str(merged[key])))

    links = merged["tree_links"]
    if not isinstance(links, list) or not set(links) <= set(LINK_KINDS):
        raise SpendError(f"tree_links must be a list drawn from: {', '.join(LINK_KINDS)}")
    try:
        width = int(merged["title_width"])
        timeout = int(merged["ccusage_timeout_seconds"])
    except (TypeError, ValueError) as exc:
        raise SpendError("title_width and ccusage_timeout_seconds must be numbers") from exc
    claude_env = os.environ.get("CLAUDE_CONFIG_DIR")
    return Config(
        claude_dir=Path(claude_env) if claude_env else path_of("claude_dir"),
        desktop_sessions_dir=path_of("desktop_sessions_dir"),
        cowork_sessions_dir=path_of("cowork_sessions_dir"),
        state_dir=path_of("state_dir"),
        tree_links=tuple(links),
        title_width=max(width, 16),
        ccusage_timeout_seconds=max(timeout, 1),
    )
