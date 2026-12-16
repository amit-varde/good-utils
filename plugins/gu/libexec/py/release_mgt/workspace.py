"""Drive one product repo and the submodules named in its ``workspace.yaml``.

This is ``gu dev``. The product repo is the nearest directory, from the working directory up,
that contains ``workspace.yaml``. Nothing in this module hardcodes a repository name, branch
prefix or tag shape: they all come from ``workspace.yaml``. Diagnostics go to stderr.

Exit codes: 0 success, 1 a precondition failed, 2 the workspace could not be inspected
(including a missing ``pyyaml``).

State written: branches, commits, annotated tags and pushes in the repos ``workspace.yaml``
lists, ``.gitmodules`` and the version files in them, pull requests and merges on GitHub
(through ``gh``), and while ``start-*`` or ``bump-version(s)`` runs, a resume journal in the
product repo's git directory (see ``release_mgt.journal``). An interrupted ``start-*`` or
``bump-version(s)`` resumes from that journal when it is run again.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

try:
    import yaml
except ImportError:  # reported by load_workspace, before anything is written
    yaml = None

from release_mgt import journal
from release_mgt.errors import CommandError, WorkspaceError
from release_mgt.git import Gh, Git, Result
from release_mgt.help import COMMANDS, PROG, help_subject, render_help, use_color
from release_mgt.naming import (
    major_branch,
    minor_branch,
    parse_work_branch,
    patch_branch,
    validate_name,
)
from release_mgt.versions import (
    RepoVersion,
    Version,
    parse_tag,
    parse_version,
    plan_bump_version,
    plan_increment,
    plan_major_tag,
    plan_start_major,
    read_assignment,
    relation,
    tag_name,
    write_assignment,
)


@dataclass
class Context:
    root: Path
    ws: dict[str, Any]
    git: Git
    gh: Gh
    dry: bool
    lines: list[str] = field(default_factory=list)

    def log(self, message: str) -> None:
        self.lines.append(message)
        sys.stderr.write(f"{message}\n")


def find_root(start: Path | None = None) -> Path:
    cur = (start or Path.cwd()).resolve()
    for candidate in [cur, *cur.parents]:
        if (candidate / "workspace.yaml").is_file():
            return candidate
    raise WorkspaceError("workspace.yaml not found from the working directory")


# Every key here is optional in workspace.yaml; an absent `release:` block (or any missing
# key within it) falls back to the value shown. merge_strategy defaults to "squash", for
# repositories that allow squash merges only; set release.merge_strategy: merge (or rebase)
# in workspace.yaml for a repository that requires another merge method.
_RELEASE_DEFAULTS: dict[str, Any] = {
    "tag_prefix": "v",
    "version_assignment": {"variable_names": ["__version__", "version"]},
    "merge_strategy": "squash",
    "pr": {
        "title_template": "{version} {branch}",
        "body_template": "Release {version} {branch}.",
    },
    "commit_messages": {
        "set_version": "Set version to {version}.",
        "bump_version": "Bump version to {version}.",
        "track_branch": "Track {branch}.",
    },
}

_MERGE_STRATEGIES = ("squash", "merge", "rebase")
_MERGE_FLAGS = {"squash": "--squash", "merge": "--merge", "rebase": "--rebase"}


def _deep_merge(defaults: dict[str, Any], overrides: dict[str, Any]) -> dict[str, Any]:
    merged = dict(defaults)
    for key, value in overrides.items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = _deep_merge(merged[key], value)
        else:
            merged[key] = value
    return merged


def _with_release_defaults(data: dict[str, Any], *, path: Path) -> dict[str, Any]:
    """Merge ``data['release']`` over ``_RELEASE_DEFAULTS`` and validate the result."""
    raw = data.get("release", {})
    if not isinstance(raw, dict):
        raise WorkspaceError(f"{path}: 'release' must be a mapping")
    release = _deep_merge(_RELEASE_DEFAULTS, raw)

    if release["merge_strategy"] not in _MERGE_STRATEGIES:
        raise WorkspaceError(
            f"{path}: release.merge_strategy must be one of {_MERGE_STRATEGIES}, "
            f"got {release['merge_strategy']!r}"
        )
    names = release["version_assignment"]["variable_names"]
    if not isinstance(names, list) or not names or not all(isinstance(n, str) for n in names):
        raise WorkspaceError(
            f"{path}: release.version_assignment.variable_names must be a non-empty list of strings"
        )
    if not isinstance(release["tag_prefix"], str):
        raise WorkspaceError(f"{path}: release.tag_prefix must be a string")

    probe = {"version": "0.0.0", "branch": "probe"}
    templates = (
        ("release.pr.title_template", release["pr"]["title_template"]),
        ("release.pr.body_template", release["pr"]["body_template"]),
        ("release.commit_messages.set_version", release["commit_messages"]["set_version"]),
        ("release.commit_messages.bump_version", release["commit_messages"]["bump_version"]),
        ("release.commit_messages.track_branch", release["commit_messages"]["track_branch"]),
    )
    for key, value in templates:
        if not isinstance(value, str):
            raise WorkspaceError(f"{path}: {key} must be a string")
        try:
            value.format(**probe)
        except (KeyError, IndexError, ValueError) as exc:
            raise WorkspaceError(f"{path}: {key} is not a valid template: {exc}") from exc

    merged = dict(data)
    merged["release"] = release
    return merged


PYYAML_MISSING = (
    "pyyaml is not installed for {python}. Install it (for example "
    "`{python} -m pip install --user pyyaml`, `brew install pyyaml` or "
    "`sudo apt-get install python3-yaml`) and run the command again. Nothing was changed."
)


def load_workspace(root: Path) -> dict[str, Any]:
    path = root / "workspace.yaml"
    if yaml is None:
        raise WorkspaceError(PYYAML_MISSING.format(python=sys.executable or "python3"))
    try:
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
    except yaml.YAMLError as exc:
        raise WorkspaceError(f"{path}: not valid YAML: {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("repos"), list):
        raise WorkspaceError(f"{path}: expected a mapping with a 'repos' list")
    for key in (
        "default_branch",
        "minor_branch_prefix",
        "patch_branch_prefix",
        "major_branch_prefix",
    ):
        if not data.get(key):
            raise WorkspaceError(f"{path}: missing '{key}'")
    products = [repo for repo in data["repos"] if repo.get("product")]
    if len(products) != 1:
        raise WorkspaceError(f"{path}: expected exactly one repo with product: true")
    for repo in data["repos"]:
        for key in ("name", "path", "version_files"):
            if key not in repo:
                raise WorkspaceError(f"{path}: repo missing '{key}'")
        if not isinstance(repo["version_files"], list) or not repo["version_files"]:
            raise WorkspaceError(f"{path}: {repo['name']} needs version_files")
    return _with_release_defaults(data, path=path)


def open_context(
    *,
    start: Path | None = None,
    git: Git | None = None,
    gh: Gh | None = None,
    dry: bool | None = None,
) -> Context:
    root = find_root(start)
    if dry is None:
        dry = os.environ.get("DRY_RUN", "") == "1"
    return Context(root, load_workspace(root), git or Git(), gh or Gh(), dry)


def _repo_path(ctx: Context, repo: dict[str, Any]) -> Path:
    return ctx.root if repo["path"] == "." else ctx.root / repo["path"]


def _product(ctx: Context) -> dict[str, Any]:
    return next(repo for repo in ctx.ws["repos"] if repo.get("product"))


def _ordered(ctx: Context) -> list[dict[str, Any]]:
    repos = ctx.ws["repos"]
    subs = [repo for repo in repos if repo.get("submodule")]
    rest = [repo for repo in repos if not repo.get("submodule") and not repo.get("product")]
    return subs + rest + [_product(ctx)]


def _tag_prefix(ctx: Context) -> str:
    return ctx.ws["release"]["tag_prefix"]


def _variable_names(ctx: Context) -> tuple[str, ...]:
    return tuple(ctx.ws["release"]["version_assignment"]["variable_names"])


def _run(ctx: Context, *args: str, cwd: Path, check: bool = True) -> Result:
    return ctx.git.run(*args, cwd=cwd, check=check)


def _step(ctx: Context, message: str, fn: Callable[[], None]) -> None:
    ctx.log(message)
    if ctx.dry:
        return
    fn()


def _dirty(ctx: Context, path: Path) -> bool:
    return bool(_run(ctx, "status", "--porcelain", cwd=path).stdout.strip())


def _dirty_paths(ctx: Context, path: Path) -> list[str]:
    """Paths ``git status`` reports in ``path``, renames as their new name."""
    out = _run(ctx, "status", "--porcelain", "-z", cwd=path).stdout
    entries = out.split("\0")
    paths: list[str] = []
    index = 0
    while index < len(entries):
        entry = entries[index]
        index += 1
        if len(entry) < 4:
            continue
        paths.append(entry[3:])
        if entry[0] in "RC":
            index += 1  # -z prints the original name of a rename or copy as its own entry
    return paths


def _require_clean(ctx: Context, allowed: dict[str, set[str]] | None = None) -> None:
    """Refuse a dirty repo. ``allowed`` maps a repo name to paths this tool itself writes.

    A resumed run passes the paths an interrupted run may have left modified (version files,
    ``.gitmodules`` and moved gitlinks), so it can finish them; any other change still refuses.
    """
    dirty = []
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        if allowed is None:
            if _dirty(ctx, path):
                dirty.append(repo["name"])
            continue
        extra = [p for p in _dirty_paths(ctx, path) if p not in allowed.get(repo["name"], set())]
        if extra:
            dirty.append(f"{repo['name']} ({', '.join(extra)})")
    if dirty:
        raise CommandError(f"dirty worktree in {', '.join(dirty)}")


def _own_paths(ctx: Context, names: set[str] | None = None) -> dict[str, set[str]]:
    """Paths a write command changes in each repo: what a resumed run may find modified."""
    gitlinks = {repo["path"] for repo in ctx.ws["repos"] if not repo.get("product")}
    allowed: dict[str, set[str]] = {}
    for repo in ctx.ws["repos"]:
        paths = set(repo["version_files"]) if names is None or repo["name"] in names else set()
        if repo.get("product"):
            paths |= {".gitmodules"} | gitlinks
        allowed[repo["name"]] = paths
    return allowed


def _branch(ctx: Context, path: Path) -> str:
    return _run(ctx, "rev-parse", "--abbrev-ref", "HEAD", cwd=path).stdout.strip()


def _exists(ctx: Context, path: Path, ref: str) -> bool:
    return _run(ctx, "rev-parse", "--verify", "--quiet", ref, cwd=path, check=False).returncode == 0


def _ahead(ctx: Context, path: Path) -> int:
    default = ctx.ws["default_branch"]
    out = _run(ctx, "rev-list", "--count", f"origin/{default}..HEAD", cwd=path).stdout.strip()
    return int(out or "0")


def _read_files(
    repo: dict[str, Any], read: Callable[[str], str], variable_names: tuple[str, ...]
) -> Version:
    found: list[Version] = []
    for rel in repo["version_files"]:
        try:
            text = read(rel)
        except OSError as exc:
            raise CommandError(f"{repo['name']}: cannot read {rel}: {exc}") from exc
        version = read_assignment(text, path=f"{repo['name']}:{rel}", variable_names=variable_names)
        if version is not None:
            found.append(version)
    if not found:
        raise CommandError(f"{repo['name']}: no version assignment in {repo['version_files']}")
    if len(set(found)) != 1:
        raise CommandError(f"{repo['name']}: version files disagree: {found}")
    return found[0]


def _version_on_disk(ctx: Context, repo: dict[str, Any]) -> Version:
    path = _repo_path(ctx, repo)

    def read(rel: str) -> str:
        return (path / rel).read_text(encoding="utf-8")

    return _read_files(repo, read, _variable_names(ctx))


def _version_at(ctx: Context, repo: dict[str, Any], rev: str) -> Version:
    path = _repo_path(ctx, repo)

    def read(rel: str) -> str:
        proc = _run(ctx, "show", f"{rev}:{rel}", cwd=path, check=False)
        if proc.returncode != 0:
            raise CommandError(f"{repo['name']}: {rev}:{rel} is not in git")
        return proc.stdout

    return _read_files(repo, read, _variable_names(ctx))


def _gitlink(ctx: Context, rev: str, sub_path: str) -> str:
    entry = _run(ctx, "ls-tree", rev, sub_path, cwd=ctx.root).stdout.strip()
    if not entry:
        raise CommandError(f"{sub_path} is not a gitlink at {rev}")
    parts = entry.split()
    if len(parts) < 3 or parts[1] != "commit":
        raise CommandError(f"{sub_path} at {rev} is not a submodule gitlink")
    return parts[2]


def _views(ctx: Context) -> list[RepoVersion]:
    default = ctx.ws["default_branch"]
    views = []
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        views.append(
            RepoVersion(
                repo["name"],
                bool(repo.get("product")),
                _version_on_disk(ctx, repo),
                _version_at(ctx, repo, f"origin/{default}"),
                _ahead(ctx, path),
            )
        )
    return views


def _require_work_branch(ctx: Context):
    branches = {repo["name"]: _branch(ctx, _repo_path(ctx, repo)) for repo in ctx.ws["repos"]}
    unique = set(branches.values())
    if len(unique) != 1:
        rendered = ", ".join(f"{name} {branch}" for name, branch in branches.items())
        raise CommandError(f"repos are not on the same branch ({rendered})")
    full = unique.pop()
    parsed = parse_work_branch(full, ctx.ws)
    if parsed is None:
        raise CommandError(f"{full} is not a major/, minor/, or patch/ branch")
    return parsed


def _highest_tag(ctx: Context, path: Path) -> str | None:
    prefix = _tag_prefix(ctx)
    best: tuple[Version, str] | None = None
    for line in _run(ctx, "tag", "--list", f"{prefix}*", cwd=path).stdout.splitlines():
        version = parse_tag(line.strip(), prefix=prefix)
        if version is not None and (best is None or version > best[0]):
            best = (version, line.strip())
    return None if best is None else best[1]


def _tag_for_release(ctx: Context, release: str | None) -> str:
    path = _repo_path(ctx, _product(ctx))
    prefix = _tag_prefix(ctx)
    if release:
        stripped = release[len(prefix) :] if prefix and release.startswith(prefix) else release
        version = parse_version(stripped)
        tag = tag_name(version, prefix=prefix)
    else:
        tag = _highest_tag(ctx, path)
        if tag is None:
            raise CommandError(f"the product repo has no {prefix}MM.NN.pp tag")
    if not _exists(ctx, path, f"refs/tags/{tag}"):
        raise CommandError(f"product tag {tag} does not exist")
    return tag


def _base_rev(ctx: Context, repo: dict[str, Any], product_rev: str) -> str:
    if repo.get("product"):
        return product_rev
    return _gitlink(ctx, product_rev, repo["path"])


def _refuse_existing(ctx: Context, branch: str) -> None:
    found = []
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        if _exists(ctx, path, f"refs/heads/{branch}") or _exists(
            ctx, path, f"refs/remotes/origin/{branch}"
        ):
            found.append(repo["name"])
    if found:
        raise CommandError(
            f"{branch} already exists in {', '.join(found)}; pick another --name, or work on "
            "the existing branch"
        )


def _fetch(ctx: Context) -> None:
    def go() -> None:
        for repo in ctx.ws["repos"]:
            _run(ctx, "fetch", "--tags", "--quiet", "origin", cwd=_repo_path(ctx, repo))

    _step(ctx, "fetch every repo, including tags", go)


def _set_tracked(ctx: Context, branch: str) -> None:
    gitmodules = ctx.root / ".gitmodules"
    if not gitmodules.is_file():
        ctx.log("no .gitmodules to update")
        return

    def go() -> None:
        text = gitmodules.read_text(encoding="utf-8")
        for section in re.findall(r'^\[submodule "([^"]+)"\]', text, flags=re.MULTILINE):
            _run(
                ctx,
                "config",
                "--file",
                str(gitmodules),
                f"submodule.{section}.branch",
                branch,
                cwd=ctx.root,
            )

    _step(ctx, f"set .gitmodules to track {branch}", go)


def _commit(ctx: Context, repo: dict[str, Any], paths: list[str], message: str) -> None:
    path = _repo_path(ctx, repo)

    def go() -> None:
        pending = _run(ctx, "status", "--porcelain", "--", *paths, cwd=path).stdout.strip()
        if not pending:
            return
        _run(ctx, "add", "--", *paths, cwd=path)
        _run(ctx, "commit", "-m", message, cwd=path)

    _step(ctx, f"commit {message!r} in {repo['name']}", go)


def _write_versions(ctx: Context, repo: dict[str, Any], version: Version) -> list[str]:
    path = _repo_path(ctx, repo)
    changed: list[str] = []
    for rel in repo["version_files"]:
        file = path / rel
        if not file.is_file():
            raise CommandError(f"{repo['name']}: missing version file {rel}")
        text = file.read_text(encoding="utf-8")
        new = write_assignment(
            text, version, path=f"{repo['name']}:{rel}", variable_names=_variable_names(ctx)
        )
        if new == text:
            continue
        changed.append(rel)
        ctx.log(f"write {repo['name']} {rel} -> {version}")
        if not ctx.dry:
            journal.write_atomic(file, new)
    return changed


def _apply(
    ctx: Context,
    changes: dict[str, Version],
    message_for: Callable[[Version], str],
    *,
    resuming: bool = False,
) -> None:
    """Write and commit ``changes``. A resumed run also commits version files an interrupted
    run wrote but did not commit (``_commit`` skips a repo with nothing pending)."""
    by_name = {repo["name"]: repo for repo in ctx.ws["repos"]}
    for repo in _ordered(ctx):
        version = changes.get(repo["name"])
        if version is None:
            ctx.log(f"{repo['name']}: unchanged")
            continue
        changed = _write_versions(ctx, repo, version)
        if resuming:
            changed = list(repo["version_files"])
        if changed:
            _commit(ctx, by_name[repo["name"]], changed, message_for(version))


def _tag_product(ctx: Context, version: Version, *, resuming: bool = False) -> None:
    product = _product(ctx)
    path = _repo_path(ctx, product)
    tag = tag_name(version, prefix=_tag_prefix(ctx))
    if _exists(ctx, path, f"refs/tags/{tag}"):
        if resuming:
            tagged = _run(ctx, "rev-parse", f"{tag}^{{commit}}", cwd=path).stdout.strip()
            head = _run(ctx, "rev-parse", "HEAD", cwd=path).stdout.strip()
            if tagged == head:
                ctx.log(f"tag {tag} already on {product['name']} HEAD")
                return
        raise CommandError(f"tag {tag} already exists")

    def go() -> None:
        _run(ctx, "-c", "tag.gpgsign=false", "tag", "-a", tag, "-m", tag, cwd=path)

    _step(ctx, f"tag {product['name']} {tag}", go)


def _push_branch(ctx: Context, branch: str, *, follow_tags: bool) -> None:
    for repo in _ordered(ctx):
        path = _repo_path(ctx, repo)
        args = ["push", "-u", "origin", branch]
        if follow_tags and repo.get("product"):
            args.append("--follow-tags")

        def go(path: Path = path, args: list[str] = args) -> None:
            _run(ctx, *args, cwd=path)

        _step(ctx, f"push {repo['name']} {branch}", go)


def _snapshot(ctx: Context, product_rev: str) -> list[RepoVersion]:
    views = []
    for repo in ctx.ws["repos"]:
        rev = _base_rev(ctx, repo, product_rev)
        version = _version_at(ctx, repo, rev)
        views.append(RepoVersion(repo["name"], bool(repo.get("product")), version, version, 0))
    return views


def _create_branches(ctx: Context, branch: str, product_rev: str, *, resuming: bool) -> None:
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        rev = _base_rev(ctx, repo, product_rev)
        if resuming and _exists(ctx, path, f"refs/heads/{branch}"):
            # The interrupted run created it: switch to it rather than create it again.
            if _branch(ctx, path) == branch:
                ctx.log(f"{repo['name']}: already on {branch}")
                continue

            def switch(path: Path = path) -> None:
                _run(ctx, "checkout", "--quiet", branch, cwd=path)

            _step(ctx, f"switch {repo['name']} to {branch}", switch)
            continue

        def go(path: Path = path, rev: str = rev) -> None:
            _run(ctx, "checkout", "--quiet", "-b", branch, rev, cwd=path)

        _step(ctx, f"create {branch} in {repo['name']} from {rev}", go)


def _journal_path(ctx: Context) -> Path:
    return journal.path_for(ctx.git, _repo_path(ctx, _product(ctx)))


def _open_journal(ctx: Context, command: str) -> dict[str, Any] | None:
    """The unfinished run's record, or ``None``. Refuses one left by another command."""
    path = _journal_path(ctx)
    record = journal.load(path)
    if record is None:
        return None
    if record.get("command") != command:
        raise CommandError(
            f"an unfinished {record.get('command')} run is recorded in {path}; run "
            f"'gu dev {record.get('rerun', record.get('command'))}' again to finish it, or "
            "delete that file after putting the repos back by hand"
        )
    return record


def cmd_start(ctx: Context, kind: str, name: str, release: str | None) -> int:
    slug = validate_name(name)
    record = _open_journal(ctx, "start")
    if record is not None:
        wanted = {"kind": kind, "name": slug, "release": release}
        recorded = {key: record.get(key) for key in wanted}
        if recorded != wanted:
            raise CommandError(
                f"an unfinished start of {record.get('branch')} is recorded in "
                f"{_journal_path(ctx)} ({recorded}); run that same command again to finish it, "
                "or delete that file after putting the repos back by hand"
            )
        return _start_resume(ctx, record)
    _require_clean(ctx)
    _fetch(ctx)
    product = _product(ctx)
    product_path = _repo_path(ctx, product)
    if kind == "major":
        if release:
            raise CommandError("start-feature does not take release=")
        tag = _highest_tag(ctx, product_path)
        product_rev = tag if tag is not None else f"origin/{ctx.ws['default_branch']}"
        if tag is None and not _exists(ctx, product_path, product_rev):
            raise CommandError(f"{product_rev} does not exist and there is no product tag")
        new = plan_start_major(_snapshot(ctx, product_rev))
        branch = major_branch(ctx.ws["major_branch_prefix"], new.major, name)
    else:
        product_rev = _tag_for_release(ctx, release)
        current = _version_at(ctx, product, product_rev)
        if kind == "minor":
            branch = minor_branch(ctx.ws["minor_branch_prefix"], current.major, name)
        else:
            branch = patch_branch(ctx.ws["patch_branch_prefix"], current.major, current.minor, name)
        new = None
    _refuse_existing(ctx, branch)
    record = {
        "command": "start",
        "rerun": _start_rerun(kind, slug, release),
        "kind": kind,
        "name": slug,
        "release": release,
        "branch": branch,
        "product_rev": product_rev,
        "new": None if new is None else str(new),
    }
    if not ctx.dry:
        journal.save(_journal_path(ctx), record)
    return _start_steps(ctx, branch, product_rev, new, resuming=False)


def _start_rerun(kind: str, slug: str, release: str | None) -> str:
    command = {"minor": "start-minor", "patch": "start-bugfix", "major": "start-feature"}[kind]
    return f"{command} --name {slug}" + (f" --release {release}" if release else "")


def _start_resume(ctx: Context, record: dict[str, Any]) -> int:
    branch = record["branch"]
    ctx.log(f"resuming the unfinished start of {branch} recorded in {_journal_path(ctx)}")
    new = None if record.get("new") is None else parse_version(record["new"])
    _require_clean(ctx, _own_paths(ctx, None if new is not None else set()))
    _fetch(ctx)
    return _start_steps(ctx, branch, record["product_rev"], new, resuming=True)


def _start_steps(
    ctx: Context, branch: str, product_rev: str, new: Version | None, *, resuming: bool
) -> int:
    """Every step from here on is safe to repeat: a re-run skips what is already done."""
    product = _product(ctx)
    _create_branches(ctx, branch, product_rev, resuming=resuming)
    _set_tracked(ctx, branch)
    if new is not None:
        changes = {repo["name"]: new for repo in ctx.ws["repos"]}
        set_version_msg = ctx.ws["release"]["commit_messages"]["set_version"]
        _apply(
            ctx,
            changes,
            lambda version: set_version_msg.format(version=version),
            resuming=resuming,
        )
    if (ctx.root / ".gitmodules").is_file():
        track_msg = ctx.ws["release"]["commit_messages"]["track_branch"].format(branch=branch)
        _commit(ctx, product, [".gitmodules"], track_msg)
    _push_branch(ctx, branch, follow_tags=False)
    if not ctx.dry:
        journal.clear(_journal_path(ctx))
    ctx.log(f"branch {branch} exists locally and on origin")
    return 0


def cmd_sync(ctx: Context) -> int:
    def go() -> None:
        _run(ctx, "submodule", "update", "--remote", "--recursive", cwd=ctx.root)

    _step(ctx, "move gitlinks to each tracked branch tip", go)
    if ctx.dry:
        return 0
    for repo in ctx.ws["repos"]:
        if not repo.get("submodule"):
            continue
        sha = _run(ctx, "rev-parse", "--short", "HEAD", cwd=_repo_path(ctx, repo)).stdout.strip()
        ctx.log(f"  {repo['name']}: {sha}")
    moved = _run(
        ctx,
        "diff",
        "--name-only",
        "--",
        *[repo["path"] for repo in ctx.ws["repos"] if repo.get("submodule")],
        cwd=ctx.root,
    ).stdout.strip()
    if moved:
        ctx.log("gitlinks moved and are unstaged; commit them before ci")
    else:
        ctx.log("gitlinks already match the tracked tips")
    return 0


def cmd_finish(ctx: Context, force: bool) -> int:
    product_branch = _branch(ctx, _repo_path(ctx, _product(ctx)))
    if parse_work_branch(product_branch, ctx.ws) is None:
        raise CommandError(f"{product_branch} is not a work branch")
    default = ctx.ws["default_branch"]
    _fetch(ctx)
    unmerged = []
    absent = []
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        remote = f"refs/remotes/origin/{product_branch}"
        if not _exists(ctx, path, remote):
            absent.append(repo["name"])
            continue
        merged = (
            _run(
                ctx,
                "merge-base",
                "--is-ancestor",
                f"origin/{product_branch}",
                f"origin/{default}",
                cwd=path,
                check=False,
            ).returncode
            == 0
        )
        if not merged:
            unmerged.append(repo["name"])
    if len(absent) == len(ctx.ws["repos"]) and not force:
        raise CommandError(f"origin/{product_branch} is absent in every repo")
    if unmerged and not force:
        raise CommandError(f"not merged into origin/{default}: {', '.join(unmerged)}")
    _set_tracked(ctx, default)
    cmd_sync(ctx)
    ctx.log(f"commit .gitmodules and the moved gitlinks, then push {default}")
    return 0


_CHILD_PREFIX = "    |--- "


def format_version_report(
    rows: list[tuple[str, str, str, Version, Version]],
    default: str,
) -> list[str]:
    """One line per repo. The product repo is the root; every other repo hangs from it."""
    product = [row for row in rows if row[1] == "product-repo"]
    children = [row for row in rows if row[1] != "product-repo"]
    ordered = [(row, False) for row in product] + [(row, True) for row in children]
    name_width = 0
    label_width = 0
    branch_width = 0
    for (name, label, branch, _branch_version, _main_version), child in ordered:
        shown = f"{_CHILD_PREFIX}{name}" if child else name
        name_width = max(name_width, len(shown))
        label_width = max(label_width, len(label) + 2)
        branch_width = max(branch_width, len(branch))
    lines = []
    for (name, label, branch, branch_version, main_version), child in ordered:
        shown = f"{_CHILD_PREFIX}{name}" if child else name
        mark = relation(branch_version, main_version)
        label_text = f"[{label}]"
        lines.append(
            f"{shown:<{name_width}}  {label_text:<{label_width}}  "
            f"{branch:<{branch_width}}  [{branch_version}]  {mark} {default} [{main_version}]"
        )
    return lines


def cmd_repo_versions(ctx: Context) -> int:
    default = ctx.ws["default_branch"]
    rows = []
    majors = set()
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        branch_name = _branch(ctx, path)
        branch_version = _version_on_disk(ctx, repo)
        main_version = _version_at(ctx, repo, f"origin/{default}")
        majors.add(branch_version.major)
        label = "product-repo" if repo.get("product") else repo["path"]
        rows.append((repo["name"], label, branch_name, branch_version, main_version))
    for line in format_version_report(rows, default):
        ctx.log(line)
    if len(majors) != 1:
        ctx.log("MM does not match across repos")
        return 1
    return 0


def cmd_repo_versions_update(ctx: Context) -> int:
    _require_clean(ctx)
    product = _product(ctx)
    version = _version_on_disk(ctx, product)
    tag = tag_name(version, prefix=_tag_prefix(ctx))
    path = _repo_path(ctx, product)
    if not _exists(ctx, path, f"refs/tags/{tag}"):
        raise CommandError(f"product tag {tag} does not exist; no checkout was changed")
    ctx.log(f"{product['name']} pyproject {version} -> {tag}")

    def checkout() -> None:
        _run(ctx, "checkout", "--quiet", "--detach", tag, cwd=path)
        _run(ctx, "submodule", "update", "--init", cwd=ctx.root)

    _step(ctx, f"check out {tag} and its gitlinks", checkout)
    if ctx.dry:
        return 0
    for repo in ctx.ws["repos"]:
        if repo.get("product"):
            continue
        sub = _repo_path(ctx, repo)
        head = _run(ctx, "rev-parse", "HEAD", cwd=sub).stdout.strip()
        link = _gitlink(ctx, "HEAD", repo["path"])
        sub_version = _version_on_disk(ctx, repo)
        note = "matches gitlink" if head == link else f"HEAD {head} does not match gitlink {link}"
        ctx.log(f"{repo['name']} {sub_version} at {head[:12]} {note}")
    return 0


def _bump_files(ctx: Context, changes: dict[str, Version]) -> Version | None:
    if not changes:
        ctx.log("no repo changed; nothing written and no tag created")
        return None
    bump_msg = ctx.ws["release"]["commit_messages"]["bump_version"]
    _apply(ctx, changes, lambda version: bump_msg.format(version=version))
    product = _product(ctx)
    return changes.get(product["name"], _version_on_disk(ctx, product))


def _bump(ctx: Context, branch: str, rerun: str, changes: dict[str, Version]) -> int:
    """Write, commit and tag ``changes``, recording the plan first so a re-run can finish it."""
    if changes and not ctx.dry:
        product = _product(ctx)
        tagged = changes.get(product["name"], _version_on_disk(ctx, product))
        journal.save(
            _journal_path(ctx),
            {
                "command": "bump",
                "rerun": rerun,
                "branch": branch,
                "changes": {name: str(version) for name, version in changes.items()},
                "tag": str(tagged),
            },
        )
    tagged = _bump_files(ctx, changes)
    if tagged is not None:
        _tag_product(ctx, tagged)
    if changes and not ctx.dry:
        journal.clear(_journal_path(ctx))
    return 0


def _bump_resume(ctx: Context) -> bool:
    """Finish an interrupted bump. ``False`` when there is none to finish."""
    record = _open_journal(ctx, "bump")
    if record is None:
        return False
    path = _journal_path(ctx)
    branch = _branch(ctx, _repo_path(ctx, _product(ctx)))
    if branch != record.get("branch"):
        raise CommandError(
            f"an unfinished bump on {record.get('branch')} is recorded in {path}, but the "
            f"product repo is on {branch}; switch back to finish it, or delete that file "
            "after putting the repos back by hand"
        )
    changes = {name: parse_version(text) for name, text in record["changes"].items()}
    ctx.log(f"resuming the unfinished bump recorded in {path}: tag {record['tag']}")
    _require_clean(ctx, _own_paths(ctx, set(changes)))
    _require_work_branch(ctx)
    bump_msg = ctx.ws["release"]["commit_messages"]["bump_version"]
    _apply(ctx, changes, lambda version: bump_msg.format(version=version), resuming=True)
    _tag_product(ctx, parse_version(record["tag"]), resuming=True)
    if not ctx.dry:
        journal.clear(path)
    return True


def cmd_bump_version(ctx: Context, major: int | None, minor: int | None, patch: int | None) -> int:
    if _bump_resume(ctx):
        return 0
    _require_clean(ctx)
    work = _require_work_branch(ctx)
    changes = plan_bump_version(_views(ctx), major=major, minor=minor, patch=patch)
    rerun = "bump-version" + "".join(
        f" --{key} {value}"
        for key, value in (("major", major), ("minor", minor), ("patch", patch))
        if value is not None
    )
    return _bump(ctx, work.full, rerun, changes)


def cmd_bump_versions(ctx: Context) -> int:
    if _bump_resume(ctx):
        return 0
    _require_clean(ctx)
    work = _require_work_branch(ctx)
    views = _views(ctx)
    if work.kind == "major":
        version = plan_major_tag(views)
        if version is None:
            ctx.log("no repo changed; nothing written and no tag created")
            return 0
        _tag_product(ctx, version)
        return 0
    changes = plan_increment(work.kind, views)
    return _bump(ctx, work.full, "bump-versions", changes)


def cmd_ci(ctx: Context) -> int:
    _require_clean(ctx)
    work = _require_work_branch(ctx)
    _push_branch(ctx, work.full, follow_tags=True)
    ctx.log(f"pushed {work.full}")
    return 0


def _gh_json(ctx: Context, repo: dict[str, Any], branch: str) -> list[dict[str, Any]]:
    import json

    default = ctx.ws["default_branch"]
    proc = ctx.gh.run(
        "pr",
        "list",
        "--head",
        branch,
        "--base",
        default,
        "--json",
        "number,mergeable,mergeStateStatus,isDraft,title",
        cwd=_repo_path(ctx, repo),
    )
    data = json.loads(proc.stdout or "[]")
    if not isinstance(data, list):
        raise WorkspaceError(f"unexpected gh pr list output for {repo['name']}")
    return data


def cmd_pr(ctx: Context) -> int:
    work = _require_work_branch(ctx)
    default = ctx.ws["default_branch"]
    for repo in _ordered(ctx):
        path = _repo_path(ctx, repo)
        if _ahead(ctx, path) == 0:
            ctx.log(f"{repo['name']}: no commits {default} lacks")
            continue
        existing = [] if ctx.dry else _gh_json(ctx, repo, work.full)
        if existing:
            ctx.log(f"{repo['name']}: pull request #{existing[0]['number']} already open")
            continue
        version = _version_on_disk(ctx, repo)
        pr_cfg = ctx.ws["release"]["pr"]
        title = pr_cfg["title_template"].format(version=version, branch=work.full)
        body = pr_cfg["body_template"].format(version=version, branch=work.full)

        def go(path: Path = path, title: str = title, body: str = body) -> None:
            ctx.gh.run(
                "pr",
                "create",
                "--base",
                default,
                "--head",
                work.full,
                "--title",
                title,
                "--body",
                body,
                cwd=path,
            )

        _step(ctx, f"open pull request {title} in {repo['name']}", go)
    return 0


def _merged_pr(ctx: Context, repo: dict[str, Any], branch: str) -> int | None:
    """The merged pull request whose head is this checkout's HEAD, or ``None``.

    An interrupted ``pr-merge`` leaves some repos merged; a re-run counts those as done
    instead of reporting them as missing a pull request.
    """
    import json

    path = _repo_path(ctx, repo)
    head = _run(ctx, "rev-parse", "HEAD", cwd=path).stdout.strip()
    proc = ctx.gh.run(
        "pr",
        "list",
        "--head",
        branch,
        "--base",
        ctx.ws["default_branch"],
        "--state",
        "merged",
        "--json",
        "number,headRefOid",
        cwd=path,
        check=False,
    )
    if proc.returncode != 0:
        return None
    try:
        data = json.loads(proc.stdout or "[]")
    except ValueError:
        return None
    if not isinstance(data, list):
        return None
    for pr in data:
        if isinstance(pr, dict) and pr.get("headRefOid") == head:
            return int(pr["number"])
    return None


def cmd_pr_merge(ctx: Context) -> int:
    work = _require_work_branch(ctx)
    default = ctx.ws["default_branch"]
    pending = []
    blocked = []
    for repo in _ordered(ctx):
        if _ahead(ctx, _repo_path(ctx, repo)) == 0:
            continue
        found = _gh_json(ctx, repo, work.full)
        if not found:
            done = _merged_pr(ctx, repo, work.full)
            if done is not None:
                ctx.log(f"{repo['name']}: #{done} already merged")
                continue
            blocked.append(f"{repo['name']}: no open pull request")
            continue
        pr = found[0]
        state = pr.get("mergeStateStatus")
        if pr.get("isDraft") or pr.get("mergeable") != "MERGEABLE" or state != "CLEAN":
            blocked.append(
                f"{repo['name']}: #{pr['number']} mergeable={pr.get('mergeable')} "
                f"state={state} draft={pr.get('isDraft')}"
            )
        else:
            pending.append((repo, pr["number"]))
    if blocked:
        for line in blocked:
            ctx.log(line)
        raise CommandError("not every pull request is mergeable; merged none")
    if not pending:
        ctx.log("no pull request is ahead of main")
        return 0
    flag = _MERGE_FLAGS[ctx.ws["release"]["merge_strategy"]]
    for repo, number in pending:

        def go(repo: dict[str, Any] = repo, number: int = number, flag: str = flag) -> None:
            ctx.gh.run(
                "pr",
                "merge",
                str(number),
                flag,
                cwd=_repo_path(ctx, repo),
            )

        _step(ctx, f"merge #{number} in {repo['name']} into {default}", go)
    ctx.log(f"merged every pull request for {work.full}; checkout stays on the work branch")
    return 0


def cmd_status(ctx: Context) -> int:
    for repo in ctx.ws["repos"]:
        path = _repo_path(ctx, repo)
        if not (path / ".git").exists() and not (path / ".git").is_file():
            ctx.log(f"{repo['name']}: missing checkout")
            continue
        branch = _branch(ctx, path)
        sha = _run(ctx, "rev-parse", "--short", "HEAD", cwd=path).stdout.strip()
        state = "dirty" if _dirty(ctx, path) else "clean"
        ctx.log(f"{repo['name']}  {branch}  {sha}  {state}")
    return 0


def _release(args: argparse.Namespace) -> str | None:
    return args.release or os.environ.get("release")


def _env_name() -> str | None:
    return os.environ.get("NAME") or os.environ.get("Name")


def _env_int(name: str) -> int | None:
    raw = os.environ.get(name)
    if raw is None or raw == "":
        return None
    try:
        return int(raw)
    except ValueError as exc:
        raise CommandError(f"{name}={raw} is not an integer") from exc


def main(argv: list[str] | None = None) -> int:
    argv = list(sys.argv[1:] if argv is None else argv)
    if argv and argv[0] == "pins":
        from release_mgt.pins import main as pins_main

        return pins_main(argv[1:])

    subject = help_subject(argv)
    if subject is not None:
        sys.stdout.write(render_help(subject, color=use_color()))
        return 0

    parser = argparse.ArgumentParser(prog=PROG, add_help=False, usage=f"{PROG} <command> [options]")
    parser.add_argument("--dry-run", action="store_true")
    sub = parser.add_subparsers(dest="command", required=True)
    for spec in COMMANDS:
        command = sub.add_parser(
            spec.name, aliases=list(spec.aliases), add_help=False, help=spec.summary
        )
        if spec.name.startswith("start-"):
            command.add_argument("--name", default=None)
            if spec.name != "start-feature":
                command.add_argument("--release", default=None)
    sub.choices["finish"].add_argument("--force", action="store_true")
    bump = sub.choices["bump-version"]
    bump.add_argument("--major", type=int, default=None)
    bump.add_argument("--minor", type=int, default=None)
    bump.add_argument("--patch", type=int, default=None)

    args = parser.parse_args(argv)
    try:
        ctx = open_context(dry=True if args.dry_run else None)
        if args.command == "start-minor":
            return cmd_start(ctx, "minor", args.name or _env_name() or "", _release(args))
        if args.command in ("start-bugfix", "start-patch"):
            return cmd_start(ctx, "patch", args.name or _env_name() or "", _release(args))
        if args.command in ("start-feature", "start-major"):
            return cmd_start(ctx, "major", args.name or _env_name() or "", None)
        if args.command == "sync":
            return cmd_sync(ctx)
        if args.command == "finish":
            return cmd_finish(ctx, args.force)
        if args.command == "repo-versions":
            return cmd_repo_versions(ctx)
        if args.command == "repo-versions-update":
            return cmd_repo_versions_update(ctx)
        if args.command == "bump-version":
            return cmd_bump_version(
                ctx,
                args.major if args.major is not None else _env_int("major"),
                args.minor if args.minor is not None else _env_int("minor"),
                args.patch if args.patch is not None else _env_int("patch"),
            )
        if args.command == "bump-versions":
            return cmd_bump_versions(ctx)
        if args.command == "ci":
            return cmd_ci(ctx)
        if args.command == "pr":
            return cmd_pr(ctx)
        if args.command == "pr-merge":
            return cmd_pr_merge(ctx)
        if args.command == "status":
            return cmd_status(ctx)
        raise CommandError(f"unknown command {args.command}")
    except CommandError as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 1
    except WorkspaceError as exc:
        sys.stderr.write(f"error: {exc}\n")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
