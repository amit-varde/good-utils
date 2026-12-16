"""Shared setup for the release_mgt tests (``gu dev`` and ``gu pins``).

Run from the repo root: ``python3 -m pytest tests/py``. Needs Python 3.11+, pyyaml and pytest.
The package lives in ``plugins/gu/libexec/py``, which is put first on ``sys.path`` here.
"""

from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "plugins" / "gu" / "libexec" / "py"))


@pytest.fixture(autouse=True)
def _hermetic_env(tmp_path_factory, monkeypatch):
    """Keep the user's git config (signing, hooks) and environment inputs out of the tests."""
    home = tmp_path_factory.mktemp("git-home")
    empty = home / "gitconfig"
    empty.write_text("", encoding="utf-8")
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(empty))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    for name in (
        "GU_COLOR",
        "NO_COLOR",
        "DRY_RUN",
        "NAME",
        "Name",
        "release",
        "major",
        "minor",
        "patch",
    ):
        monkeypatch.delenv(name, raising=False)
