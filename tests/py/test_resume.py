"""An interrupted ``gu dev`` run is finished by running it again, never done twice."""

import json
import subprocess
from pathlib import Path

import pytest

from release_mgt import help as help_mod
from release_mgt import journal
from release_mgt import workspace as ws_mod
from release_mgt.errors import CommandError, WorkspaceError
from release_mgt.git import Git, Result
from release_mgt.workspace import Context, cmd_pr_merge, load_workspace, main


class Interrupted(BaseException):
    """Stands in for a kill: not an Exception, so nothing in the tool catches it."""


def _git(path: Path, *args: str) -> str:
    proc = subprocess.run(  # noqa: S603
        ["git", *args], cwd=path, check=True, capture_output=True, text=True
    )
    return proc.stdout


def _init(path: Path, version: str) -> None:
    path.mkdir(parents=True, exist_ok=True)
    (path / "pyproject.toml").write_text(
        f'[project]\nname = "demo"\nversion = "{version}"\n', encoding="utf-8"
    )
    _git(path, "init", "-b", "main")
    _git(path, "config", "user.email", "user@example.invalid")
    _git(path, "config", "user.name", "Dev")
    _git(path, "add", "pyproject.toml")
    _git(path, "commit", "-m", "init")
    _git(path, "update-ref", "refs/remotes/origin/main", "HEAD")
    exclude = path / ".git" / "info" / "exclude"
    exclude.write_text("workspace.yaml\n", encoding="utf-8")


def _workspace(root: Path) -> None:
    (root / "workspace.yaml").write_text(
        "default_branch: main\n"
        "minor_branch_prefix: minor/\n"
        "patch_branch_prefix: patch/\n"
        "major_branch_prefix: major/\n"
        "repos:\n"
        "  - name: product\n"
        "    path: .\n"
        "    product: true\n"
        "    submodule: false\n"
        "    version_files:\n"
        "      - pyproject.toml\n",
        encoding="utf-8",
    )


def _journal(root: Path) -> Path:
    return journal.path_for(Git(), root)


def _minor_branch_with_work(root: Path, version: str = "1.6.0") -> None:
    _init(root, version)
    _git(root, "checkout", "-b", "minor/1-price")
    (root / "note").write_text("work\n", encoding="utf-8")
    _git(root, "add", "note")
    _git(root, "commit", "-m", "work")
    _workspace(root)


def test_bump_interrupted_before_the_tag_is_tagged_on_rerun_not_bumped_again(
    tmp_path: Path, monkeypatch
):
    _minor_branch_with_work(tmp_path)
    monkeypatch.chdir(tmp_path)
    real_tag = ws_mod._tag_product

    def killed(*args, **kwargs):
        raise Interrupted

    monkeypatch.setattr(ws_mod, "_tag_product", killed)
    with pytest.raises(Interrupted):
        main(["bump-versions"])
    assert _journal(tmp_path).is_file()
    assert json.loads(_journal(tmp_path).read_text())["tag"] == "1.7.0"
    assert "v1.7.0" not in _git(tmp_path, "tag", "--list")

    monkeypatch.setattr(ws_mod, "_tag_product", real_tag)
    assert main(["bump-versions"]) == 0
    assert 'version = "1.7.0"' in (tmp_path / "pyproject.toml").read_text(encoding="utf-8")
    assert "v1.7.0" in _git(tmp_path, "tag", "--list")
    assert "v1.8.0" not in _git(tmp_path, "tag", "--list")
    assert not _journal(tmp_path).exists()
    assert _git(tmp_path, "log", "--format=%s", "-1").strip() == "Bump version to 1.7.0."


def test_bump_interrupted_between_write_and_commit_commits_on_rerun(tmp_path: Path, monkeypatch):
    _minor_branch_with_work(tmp_path)
    monkeypatch.chdir(tmp_path)
    real_commit = ws_mod._commit

    def killed(*args, **kwargs):
        raise Interrupted

    monkeypatch.setattr(ws_mod, "_commit", killed)
    with pytest.raises(Interrupted):
        main(["bump-version", "--patch", "1"])
    assert "pyproject.toml" in _git(tmp_path, "status", "--porcelain")

    monkeypatch.setattr(ws_mod, "_commit", real_commit)
    # A plain bump-versions finds the recorded plan and carries it out instead of its own.
    assert main(["bump-versions"]) == 0
    assert 'version = "1.6.1"' in (tmp_path / "pyproject.toml").read_text(encoding="utf-8")
    assert "v1.6.1" in _git(tmp_path, "tag", "--list")
    assert _git(tmp_path, "status", "--porcelain") == ""
    assert not _journal(tmp_path).exists()


def test_resume_still_refuses_a_change_the_tool_did_not_make(tmp_path: Path, monkeypatch):
    _minor_branch_with_work(tmp_path)
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(ws_mod, "_tag_product", lambda *a, **k: (_ for _ in ()).throw(Interrupted))
    with pytest.raises(Interrupted):
        main(["bump-versions"])
    (tmp_path / "note").write_text("someone else's edit\n", encoding="utf-8")
    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), None, False)
    with pytest.raises(CommandError, match="dirty worktree in product \\(note\\)"):
        ws_mod.cmd_bump_versions(ctx)


def test_dry_run_writes_no_journal(tmp_path: Path, monkeypatch):
    _minor_branch_with_work(tmp_path)
    monkeypatch.chdir(tmp_path)
    assert main(["--dry-run", "bump-versions"]) == 0
    assert not _journal(tmp_path).exists()
    assert "v1.7.0" not in _git(tmp_path, "tag", "--list")


def test_start_interrupted_before_push_pushes_on_rerun(tmp_path: Path, monkeypatch):
    remote = tmp_path / "origin.git"
    product = tmp_path / "product"
    _init(product, "1.4.0")
    _git(product, "tag", "-a", "v1.4.0", "-m", "v1.4.0")
    remote.mkdir()
    _git(remote, "init", "--bare", "-b", "main")
    _git(product, "remote", "add", "origin", str(remote))
    _git(product, "push", "-u", "origin", "main")
    _workspace(product)
    monkeypatch.chdir(product)
    real_push = ws_mod._push_branch

    def killed(*args, **kwargs):
        raise Interrupted

    monkeypatch.setattr(ws_mod, "_push_branch", killed)
    with pytest.raises(Interrupted):
        main(["start-minor", "--name", "price", "--release", "1.4.0"])
    assert _git(product, "branch", "--show-current").strip() == "minor/1-price"
    assert "minor/1-price" not in _git(remote, "branch")

    # Another start while this one is unfinished is refused, and names the way out.
    with pytest.raises(CommandError, match="unfinished start of minor/1-price"):
        ctx = Context(product, load_workspace(product), Git(), None, False)
        ws_mod.cmd_start(ctx, "minor", "other", "1.4.0")

    monkeypatch.setattr(ws_mod, "_push_branch", real_push)
    assert main(["start-minor", "--name", "price", "--release", "1.4.0"]) == 0
    assert "minor/1-price" in _git(remote, "branch")
    assert not _journal(product).exists()


def test_an_unreadable_journal_stops_the_command(tmp_path: Path, monkeypatch):
    _minor_branch_with_work(tmp_path)
    monkeypatch.chdir(tmp_path)
    path = _journal(tmp_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("{not json", encoding="utf-8")
    assert main(["bump-versions"]) == 2
    assert "v1.7.0" not in _git(tmp_path, "tag", "--list")


def test_pr_merge_rerun_counts_an_already_merged_repo_as_done(tmp_path: Path, monkeypatch):
    _minor_branch_with_work(tmp_path)
    head = _git(tmp_path, "rev-parse", "HEAD").strip()

    class FakeGh:
        def __init__(self):
            self.calls: list[tuple] = []

        def run(self, *args, cwd, check=True):
            self.calls.append(args)
            if args[:2] == ("pr", "list") and "merged" in args:
                return Result(0, json.dumps([{"number": 9, "headRefOid": head}]), "")
            return Result(0, "[]", "")

    gh = FakeGh()
    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), gh, False)
    assert cmd_pr_merge(ctx) == 0
    assert any("#9 already merged" in line for line in ctx.lines)
    assert not [c for c in gh.calls if c[:2] == ("pr", "merge")]


def test_pr_merge_does_not_count_a_merged_pr_of_another_commit(tmp_path: Path):
    _minor_branch_with_work(tmp_path)

    class FakeGh:
        def run(self, *args, cwd, check=True):
            if "merged" in args:
                return Result(0, json.dumps([{"number": 3, "headRefOid": "0" * 40}]), "")
            return Result(0, "[]", "")

    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), FakeGh(), False)
    with pytest.raises(CommandError, match="merged none"):
        cmd_pr_merge(ctx)


def test_missing_pyyaml_is_reported_before_anything_runs(tmp_path: Path, monkeypatch, capsys):
    _minor_branch_with_work(tmp_path)
    monkeypatch.chdir(tmp_path)
    monkeypatch.setattr(ws_mod, "yaml", None)
    with pytest.raises(WorkspaceError, match="pyyaml is not installed"):
        load_workspace(tmp_path)
    assert main(["bump-versions"]) == 2
    assert "Nothing was changed" in capsys.readouterr().err
    assert "v1.7.0" not in _git(tmp_path, "tag", "--list")


def test_gu_color_decides_before_the_terminal_check(monkeypatch):
    monkeypatch.setenv("GU_COLOR", "always")
    assert help_mod.use_color() is True
    monkeypatch.setenv("GU_COLOR", "never")
    assert help_mod.use_color() is False
    monkeypatch.setenv("NO_COLOR", "1")
    monkeypatch.setenv("GU_COLOR", "always")
    assert help_mod.use_color() is False


def test_version_files_are_replaced_whole(tmp_path: Path):
    target = tmp_path / "pyproject.toml"
    target.write_text('version = "1.0.0"\n', encoding="utf-8")
    target.chmod(0o640)
    journal.write_atomic(target, 'version = "1.1.0"\n')
    assert target.read_text(encoding="utf-8") == 'version = "1.1.0"\n'
    assert target.stat().st_mode & 0o777 == 0o640
    assert [p.name for p in tmp_path.iterdir()] == ["pyproject.toml"]
