"""The shipped workspace.example.yaml loads, and its release block is the defaults."""

import shutil
from pathlib import Path

from release_mgt.workspace import _RELEASE_DEFAULTS, load_workspace

EXAMPLE = (
    Path(__file__).resolve().parents[2]
    / "plugins"
    / "gu"
    / "libexec"
    / "py"
    / "workspace.example.yaml"
)


def test_the_example_loads_and_documents_the_defaults(tmp_path: Path):
    shutil.copy(EXAMPLE, tmp_path / "workspace.yaml")
    ws = load_workspace(tmp_path)
    assert [repo["name"] for repo in ws["repos"] if repo.get("product")] == ["product"]
    assert ws["release"] == _RELEASE_DEFAULTS
