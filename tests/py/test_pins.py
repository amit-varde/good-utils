import subprocess
from pathlib import Path

from release_mgt.pins import check_branch, check_pinned, check_reachable


def _git(path: Path, *args: str) -> str:
    proc = subprocess.run(  # noqa: S603
        ["git", *args], cwd=path, check=True, capture_output=True, text=True
    )
    return proc.stdout


def test_branch_guard_points_at_finish():
    message = check_branch([{"path": "libs/lib", "branch": "feat/old"}], "main")[0]
    assert "gu dev finish" in message
    assert "feature-finish" not in message


def test_pinned_guard_rejects_a_branch_key():
    assert check_pinned([{"path": "libs/lib", "branch": "main"}])
    assert check_pinned([{"path": "libs/lib", "branch": ""}]) == []


def test_check_reachable_passes_the_configured_timeout_through(tmp_path: Path, monkeypatch):
    sub = tmp_path / "libs" / "lib"
    sub.mkdir(parents=True)
    _git(sub, "init", "-b", "main")
    _git(sub, "config", "user.email", "user@example.invalid")
    _git(sub, "config", "user.name", "Dev")
    (sub / "f").write_text("x\n", encoding="utf-8")
    _git(sub, "add", "f")
    _git(sub, "commit", "-m", "init")
    sha = _git(sub, "rev-parse", "HEAD").strip()

    captured: dict[str, int] = {}

    def fake_remote_has(path: Path, sha: str, *, fetch_timeout: int) -> bool:
        captured["fetch_timeout"] = fetch_timeout
        return True

    monkeypatch.setattr("release_mgt.pins._remote_has", fake_remote_has)
    resolved = [{"path": "libs/lib", "branch": "", "sha": sha, "describe": "x"}]
    assert check_reachable(tmp_path, resolved, fetch_timeout=7) == []
    assert captured["fetch_timeout"] == 7
