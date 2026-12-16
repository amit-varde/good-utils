import subprocess
from pathlib import Path

import pytest

from release_mgt.errors import CommandError, WorkspaceError
from release_mgt.git import Git, Result
from release_mgt.workspace import Context, cmd_pr, cmd_pr_merge, load_workspace, main


def _git(path: Path, *args: str) -> str:
    proc = subprocess.run(  # noqa: S603
        ["git", *args],
        cwd=path,
        check=True,
        capture_output=True,
        text=True,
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
    _git(path, "config", "commit.gpgsign", "false")
    _git(path, "config", "tag.gpgsign", "false")
    _git(path, "add", "pyproject.toml")
    _git(path, "commit", "-m", "init")
    _git(path, "update-ref", "refs/remotes/origin/main", "HEAD")
    exclude = path / ".git" / "info" / "exclude"
    exclude.parent.mkdir(parents=True, exist_ok=True)
    exclude.write_text("workspace.yaml\n", encoding="utf-8")


def _workspace(root: Path, repos: list[tuple[str, str, bool]]) -> None:
    lines = [
        "default_branch: main",
        "minor_branch_prefix: minor/",
        "patch_branch_prefix: patch/",
        "major_branch_prefix: major/",
        "repos:",
    ]
    for name, path, product in repos:
        lines.extend(
            [
                f"  - name: {name}",
                f"    path: {path}",
                f"    product: {'true' if product else 'false'}",
                "    submodule: false",
                "    version_files:",
                "      - pyproject.toml",
            ]
        )
    (root / "workspace.yaml").write_text("\n".join(lines) + "\n", encoding="utf-8")


def _bare_remote(product: Path, remote: Path) -> None:
    remote.mkdir(parents=True)
    _git(remote, "init", "--bare", "-b", "main")
    _git(product, "remote", "add", "origin", str(remote))
    _git(product, "push", "-u", "origin", "main")


def test_repo_versions_exits_nonzero_when_majors_differ(tmp_path: Path, monkeypatch, capsys):
    _init(tmp_path, "1.0.0")
    _init(tmp_path / "libs" / "lib", "2.3.0")
    _workspace(tmp_path, [("product", ".", True), ("lib", "libs/lib", False)])
    monkeypatch.chdir(tmp_path)
    assert main(["repo-versions"]) == 1
    err = capsys.readouterr().err
    lines = [line for line in err.splitlines() if "[" in line]
    assert lines[0].startswith("product")
    assert lines[1].startswith("    |--- lib")
    assert len({line.index("[") for line in lines}) == 1
    assert "1.0.0" in err
    assert "2.3.0" in err
    assert "MM does not match" in err


def test_repo_versions_compares_the_branch_with_main(tmp_path: Path, monkeypatch, capsys):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.4.2"\n', encoding="utf-8"
    )
    _git(tmp_path, "commit", "-am", "feature")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)
    assert main(["repo-versions"]) == 0
    err = capsys.readouterr().err
    assert "minor/1-price  [1.4.2]  > main [1.4.0]" in err


def test_bump_versions_skips_a_branch_with_no_commits(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)
    assert main(["bump-versions"]) == 0
    assert "v1.5.0" not in _git(tmp_path, "tag", "--list")
    assert 'version = "1.4.0"' in (tmp_path / "pyproject.toml").read_text(encoding="utf-8")


def test_bump_versions_writes_and_tags_without_pushing(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.6.0")
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.4.2"\n', encoding="utf-8"
    )
    _git(tmp_path, "commit", "-am", "work")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)
    assert main(["bump-versions"]) == 0
    text = (tmp_path / "pyproject.toml").read_text(encoding="utf-8")
    assert 'version = "1.7.0"' in text
    assert "v1.7.0" in _git(tmp_path, "tag", "--list")
    assert _git(tmp_path, "remote") == ""


def test_start_minor_dry_run_pushes_nothing(tmp_path: Path, monkeypatch, capsys):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "-c", "tag.gpgsign=false", "tag", "-a", "v1.4.0", "-m", "v1.4.0")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)
    assert main(["--dry-run", "start-minor", "--name", "price", "--release", "1.4.0"]) == 0
    err = capsys.readouterr().err
    assert "minor/1-price" in err
    assert "push product minor/1-price" in err
    assert _git(tmp_path, "branch", "--show-current").strip() == "main"
    assert 'version = "1.4.0"' in (tmp_path / "pyproject.toml").read_text(encoding="utf-8")


def _tagged_product(root: Path) -> None:
    _init(root, "1.4.0")
    _git(root, "-c", "tag.gpgsign=false", "tag", "-a", "v1.4.0", "-m", "v1.4.0")
    _workspace(root, [("product", ".", True)])


@pytest.mark.parametrize("variable", ["NAME", "Name"])
def test_the_name_is_not_read_from_the_environment(
    tmp_path: Path, monkeypatch, capsys, variable: str
):
    _tagged_product(tmp_path)
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv(variable, "stray")
    assert main(["--dry-run", "start-minor"]) == 1
    err = capsys.readouterr().err
    assert "start-minor needs --name NAME" in err
    assert "stray" not in err


def test_the_release_is_not_read_from_the_environment(tmp_path: Path, monkeypatch, capsys):
    _tagged_product(tmp_path)
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("release", "9.9.9")  # no such tag: reading it would fail the command
    assert main(["--dry-run", "start-minor", "--name", "price"]) == 0
    assert "minor/1-price" in capsys.readouterr().err


@pytest.mark.parametrize("variable", ["major", "minor", "patch"])
def test_version_numbers_are_not_read_from_the_environment(
    tmp_path: Path, monkeypatch, capsys, variable: str
):
    _tagged_product(tmp_path)
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    monkeypatch.chdir(tmp_path)
    baseline = main(["--dry-run", "bump-version"])
    without = capsys.readouterr().err
    monkeypatch.setenv(variable, "not-a-number")
    assert main(["--dry-run", "bump-version"]) == baseline
    assert capsys.readouterr().err == without


@pytest.mark.parametrize("command", ["start-feature", "start-major"])
def test_start_feature_pushes_the_branch_and_does_not_tag(
    tmp_path: Path, monkeypatch, command: str
):
    remote = tmp_path / "origin.git"
    product = tmp_path / "product"
    _init(product, "1.4.0")
    _git(product, "-c", "tag.gpgsign=false", "tag", "-a", "v1.4.0", "-m", "v1.4.0")
    _bare_remote(product, remote)
    _workspace(product, [("product", ".", True)])
    monkeypatch.chdir(product)
    assert main([command, "--name", "reprice"]) == 0
    assert _git(product, "branch", "--show-current").strip() == "major/2-reprice"
    assert 'version = "2.0.0"' in (product / "pyproject.toml").read_text(encoding="utf-8")
    assert "v2.0.0" not in _git(product, "tag", "--list")
    assert "major/2-reprice" in _git(remote, "branch")


def test_pr_dry_run_does_not_call_gh(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    (tmp_path / "note").write_text("work\n", encoding="utf-8")
    _git(tmp_path, "add", "note")
    _git(tmp_path, "commit", "-m", "work")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)

    class Boom:
        def run(self, *args, cwd, check=True):
            raise AssertionError(args)

    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), Boom(), True)
    assert cmd_pr(ctx) == 0
    assert any("open pull request" in line for line in ctx.lines)


def test_pr_merge_merges_none_when_one_is_blocked(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "patch/1-4-ABC-123")
    (tmp_path / "note").write_text("fix\n", encoding="utf-8")
    _git(tmp_path, "add", "note")
    _git(tmp_path, "commit", "-m", "fix")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)

    class FakeGh:
        def __init__(self):
            self.merged = False

        def run(self, *args, cwd, check=True):
            if args[:2] == ("pr", "merge"):
                self.merged = True
            return Result(
                0,
                '[{"number": 4, "mergeable": "CONFLICTING", "mergeStateStatus": "DIRTY", '
                '"isDraft": false, "title": "x"}]',
                "",
            )

    gh = FakeGh()
    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), gh, False)
    with pytest.raises(CommandError, match="mergeable"):
        cmd_pr_merge(ctx)
    assert gh.merged is False


def test_load_workspace_fills_release_defaults(tmp_path: Path):
    _init(tmp_path, "1.0.0")
    _workspace(tmp_path, [("product", ".", True)])
    ws = load_workspace(tmp_path)
    assert ws["release"]["tag_prefix"] == "v"
    assert ws["release"]["merge_strategy"] == "squash"
    assert ws["release"]["version_assignment"]["variable_names"] == ["__version__", "version"]
    assert ws["release"]["pr"]["title_template"] == "{version} {branch}"
    assert ws["release"]["commit_messages"]["bump_version"] == "Bump version to {version}."


def test_load_workspace_rejects_invalid_merge_strategy(tmp_path: Path):
    _init(tmp_path, "1.0.0")
    _workspace(tmp_path, [("product", ".", True)])
    path = tmp_path / "workspace.yaml"
    path.write_text(path.read_text(encoding="utf-8") + "release:\n  merge_strategy: rewrite\n")
    with pytest.raises(WorkspaceError, match="merge_strategy"):
        load_workspace(tmp_path)


def test_load_workspace_rejects_unknown_template_placeholder(tmp_path: Path):
    _init(tmp_path, "1.0.0")
    _workspace(tmp_path, [("product", ".", True)])
    path = tmp_path / "workspace.yaml"
    path.write_text(
        path.read_text(encoding="utf-8")
        + 'release:\n  pr:\n    title_template: "{unknown_field}"\n'
    )
    with pytest.raises(WorkspaceError, match="title_template"):
        load_workspace(tmp_path)


def test_pr_uses_configured_title_and_body_templates(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    (tmp_path / "note").write_text("work\n", encoding="utf-8")
    _git(tmp_path, "add", "note")
    _git(tmp_path, "commit", "-m", "work")
    _workspace(tmp_path, [("product", ".", True)])
    path = tmp_path / "workspace.yaml"
    path.write_text(
        path.read_text(encoding="utf-8")
        + "release:\n"
        + "  pr:\n"
        + '    title_template: "Release {version} ({branch})"\n'
        + '    body_template: "Custom body for {version}."\n'
    )
    monkeypatch.chdir(tmp_path)

    class FakeGh:
        def __init__(self):
            self.calls: list[tuple] = []

        def run(self, *args, cwd, check=True):
            self.calls.append(args)
            return Result(0, "[]", "")

    gh = FakeGh()
    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), gh, False)
    assert cmd_pr(ctx) == 0
    create_calls = [c for c in gh.calls if c[:2] == ("pr", "create")]
    assert create_calls
    args = create_calls[0]
    title = args[args.index("--title") + 1]
    body = args[args.index("--body") + 1]
    assert title == "Release 1.4.0 (minor/1-price)"
    assert body == "Custom body for 1.4.0."


def test_pr_merge_uses_squash_by_default(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "patch/1-4-ABC-123")
    (tmp_path / "note").write_text("fix\n", encoding="utf-8")
    _git(tmp_path, "add", "note")
    _git(tmp_path, "commit", "-m", "fix")
    _workspace(tmp_path, [("product", ".", True)])
    monkeypatch.chdir(tmp_path)

    class FakeGh:
        def __init__(self):
            self.calls: list[tuple] = []

        def run(self, *args, cwd, check=True):
            self.calls.append(args)
            if args[:2] == ("pr", "list"):
                return Result(
                    0,
                    '[{"number": 7, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", '
                    '"isDraft": false, "title": "x"}]',
                    "",
                )
            return Result(0, "", "")

    gh = FakeGh()
    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), gh, False)
    assert cmd_pr_merge(ctx) == 0
    merge_calls = [c for c in gh.calls if c[:2] == ("pr", "merge")]
    assert merge_calls == [("pr", "merge", "7", "--squash")]


def test_pr_merge_uses_configured_merge_strategy(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.4.0")
    _git(tmp_path, "checkout", "-b", "patch/1-4-ABC-123")
    (tmp_path / "note").write_text("fix\n", encoding="utf-8")
    _git(tmp_path, "add", "note")
    _git(tmp_path, "commit", "-m", "fix")
    _workspace(tmp_path, [("product", ".", True)])
    path = tmp_path / "workspace.yaml"
    path.write_text(path.read_text(encoding="utf-8") + "release:\n  merge_strategy: merge\n")
    monkeypatch.chdir(tmp_path)

    class FakeGh:
        def __init__(self):
            self.calls: list[tuple] = []

        def run(self, *args, cwd, check=True):
            self.calls.append(args)
            if args[:2] == ("pr", "list"):
                return Result(
                    0,
                    '[{"number": 7, "mergeable": "MERGEABLE", "mergeStateStatus": "CLEAN", '
                    '"isDraft": false, "title": "x"}]',
                    "",
                )
            return Result(0, "", "")

    gh = FakeGh()
    ctx = Context(tmp_path, load_workspace(tmp_path), Git(), gh, False)
    assert cmd_pr_merge(ctx) == 0
    merge_calls = [c for c in gh.calls if c[:2] == ("pr", "merge")]
    assert merge_calls == [("pr", "merge", "7", "--merge")]


def test_bump_versions_respects_custom_tag_prefix(tmp_path: Path, monkeypatch):
    _init(tmp_path, "1.6.0")
    _git(tmp_path, "checkout", "-b", "minor/1-price")
    (tmp_path / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.4.2"\n', encoding="utf-8"
    )
    _git(tmp_path, "commit", "-am", "work")
    _workspace(tmp_path, [("product", ".", True)])
    path = tmp_path / "workspace.yaml"
    path.write_text(path.read_text(encoding="utf-8") + 'release:\n  tag_prefix: "release-"\n')
    monkeypatch.chdir(tmp_path)
    assert main(["bump-versions"]) == 0
    tags = _git(tmp_path, "tag", "--list")
    assert "release-1.7.0" in tags
    assert "v1.7.0" not in tags
