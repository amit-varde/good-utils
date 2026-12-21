"""Price the split copy of the logs with ``ccusage``, and install ``ccusage``.

``ccusage`` runs with ``--offline`` and its telemetry switched off, and reads
only the text-free copy that ``collect`` wrote.

State: ``setup`` writes ``<state_dir>/ccusage``. It installs into a temporary
folder beside it and renames that into place, so a killed install leaves the
previous one working. Nothing else here writes outside the temporary copy.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

from spend.collect import Session, write_split
from spend.config import Config
from spend.errors import SetupError, SpendError

PACKAGE_DIR = Path(__file__).resolve().parent / "ccusage"
SPLIT_PREFIX = "gu-spend-"
_STALE_SECONDS = 3600


def pinned_version() -> str:
    data = json.loads((PACKAGE_DIR / "package.json").read_text(encoding="utf-8"))
    return data["dependencies"]["ccusage"]


def binary(config: Config) -> Path:
    """The ``ccusage`` to run: ``$GU_SPEND_CCUSAGE``, else the one ``setup`` installed.

    Raises:
        SetupError: it is not installed, or the installed version is not the pinned one.
    """
    override = os.environ.get("GU_SPEND_CCUSAGE")
    if override:
        if not os.access(override, os.X_OK):
            raise SetupError(f"GU_SPEND_CCUSAGE names {override}, which cannot be run")
        return Path(override)
    root = config.state_dir / "ccusage" / "node_modules"
    try:
        found = json.loads((root / "ccusage" / "package.json").read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise SetupError("ccusage is not installed; run: gu spend setup") from exc
    if found.get("version") != pinned_version():
        raise SetupError(
            f"ccusage {found.get('version')} is installed and {pinned_version()} is pinned; "
            "run: gu spend setup"
        )
    return root / ".bin" / "ccusage"


def setup(config: Config) -> Path:
    """Install the pinned ``ccusage`` from the lock file with ``npm ci``."""
    npm = shutil.which("npm")
    if not npm:
        raise SetupError("npm is needed to install ccusage; install Node.js, then run again")
    target = config.state_dir / "ccusage"
    config.state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    for leftover in config.state_dir.glob("ccusage.new-*"):
        shutil.rmtree(leftover, ignore_errors=True)
    staging = Path(tempfile.mkdtemp(prefix="ccusage.new-", dir=config.state_dir))
    try:
        for name in ("package.json", "package-lock.json"):
            shutil.copyfile(PACKAGE_DIR / name, staging / name)
        result = subprocess.run(
            [npm, "ci", "--ignore-scripts", "--no-audit", "--no-fund"],
            cwd=staging,
            check=False,
        )
        if result.returncode != 0:
            raise SetupError("npm ci failed; the previous install, if any, is unchanged")
        shutil.rmtree(target, ignore_errors=True)
        staging.rename(target)
    finally:
        shutil.rmtree(staging, ignore_errors=True)
    return target


def _remove_stale_copies() -> None:
    """Delete copies a killed run left behind."""
    cutoff = time.time() - _STALE_SECONDS
    for path in Path(tempfile.gettempdir()).glob(SPLIT_PREFIX + "*"):
        try:
            if path.is_dir() and path.stat().st_mtime < cutoff:
                shutil.rmtree(path, ignore_errors=True)
        except OSError:
            continue


def price(config: Config, sessions: list[Session]) -> dict[str, float]:
    """Return the cost in US dollars of each CLI session's owned messages.

    Raises:
        SetupError: ``ccusage`` is not installed.
        SpendError: ``ccusage`` failed, its output is not as expected, or it left
            out a session that has tokens.
    """
    if not any(session.owned for session in sessions):
        return {}
    exe = binary(config)
    _remove_stale_copies()
    with tempfile.TemporaryDirectory(prefix=SPLIT_PREFIX) as tmp:
        write_split(sessions, Path(tmp))
        env = dict(
            os.environ,
            CLAUDE_CONFIG_DIR=tmp,
            CCUSAGE_TELEMETRY_DISABLED="1",
            DO_NOT_TRACK="1",
        )
        try:
            result = subprocess.run(
                [str(exe), "claude", "session", "--json", "--offline"],
                capture_output=True,
                text=True,
                env=env,
                timeout=config.ccusage_timeout_seconds,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise SpendError(f"ccusage did not finish: {exc}") from exc
    if result.returncode != 0:
        raise SpendError(f"ccusage failed ({result.returncode}): {result.stderr.strip()[:400]}")
    try:
        data = json.loads(result.stdout)
        rows = data["sessions"] if "sessions" in data else data["session"]
        costs = {
            str(row["sessionId"] if "sessionId" in row else row["period"]): float(row["totalCost"])
            for row in rows
        }
    except (ValueError, KeyError, TypeError) as exc:
        raise SpendError(f"ccusage output is not in the expected form: {exc!r}") from exc
    needed = {
        log.cli_id
        for session in sessions
        for log in session.logs
        if any(row.tokens for row in session.owned if row.data.get("sessionId") == log.cli_id)
    }
    missing = sorted(needed - set(costs))
    if missing:
        raise SpendError(f"ccusage returned no cost for session(s): {', '.join(missing[:5])}")
    return costs
