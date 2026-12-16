"""Parse, compare, and plan ``MM.NN.pp`` versions. No git."""

from __future__ import annotations

import re
from dataclasses import dataclass

from release_mgt.errors import CommandError

_TRIPLE = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")

_DEFAULT_TAG_PREFIX = "v"
_DEFAULT_VARIABLE_NAMES = ("__version__", "version")


def _tag_pattern(prefix: str) -> re.Pattern[str]:
    return re.compile(rf"^{re.escape(prefix)}(\d+)\.(\d+)\.(\d+)$")


def _assignment_pattern(variable_names: tuple[str, ...]) -> re.Pattern[str]:
    names = "|".join(re.escape(name) for name in variable_names)
    return re.compile(
        rf"^([ \t]*(?:{names})[ \t]*=[ \t]*)([\"'])(\d+\.\d+\.\d+)\2[ \t]*$",
        re.MULTILINE,
    )


@dataclass(frozen=True, order=True)
class Version:
    major: int
    minor: int
    patch: int

    def __str__(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}"


@dataclass(frozen=True)
class RepoVersion:
    name: str
    is_product: bool
    branch: Version
    main: Version
    ahead: int


def parse_version(text: str) -> Version:
    match = _TRIPLE.fullmatch(text.strip())
    if match is None:
        raise CommandError(f"not a version triple: {text!r}")
    return Version(int(match.group(1)), int(match.group(2)), int(match.group(3)))


def parse_tag(name: str, *, prefix: str = _DEFAULT_TAG_PREFIX) -> Version | None:
    match = _tag_pattern(prefix).fullmatch(name.strip())
    if match is None:
        return None
    return Version(int(match.group(1)), int(match.group(2)), int(match.group(3)))


def tag_name(version: Version, *, prefix: str = _DEFAULT_TAG_PREFIX) -> str:
    return f"{prefix}{version}"


def read_assignment(
    text: str, *, path: str, variable_names: tuple[str, ...] = _DEFAULT_VARIABLE_NAMES
) -> Version | None:
    """Return the single assignment in ``text``, or ``None`` when the file has none."""
    matches = list(_assignment_pattern(variable_names).finditer(text))
    if len(matches) > 1:
        raise CommandError(f"{path}: expected one version assignment, found {len(matches)}")
    if not matches:
        return None
    return parse_version(matches[0].group(3))


def write_assignment(
    text: str,
    version: Version,
    *,
    path: str,
    variable_names: tuple[str, ...] = _DEFAULT_VARIABLE_NAMES,
) -> str:
    """Replace the one assignment, or append ``variable_names[0]`` when the file has none."""
    matches = list(_assignment_pattern(variable_names).finditer(text))
    if len(matches) > 1:
        raise CommandError(f"{path}: expected one version assignment, found {len(matches)}")
    rendered = str(version)
    if len(matches) == 1:
        match = matches[0]
        return text[: match.start(3)] + rendered + text[match.end(3) :]
    suffix = "" if text.endswith("\n") or text == "" else "\n"
    return f'{text}{suffix}{variable_names[0]} = "{rendered}"\n'


def relation(branch: Version, main: Version) -> str:
    if branch == main:
        return "="
    if branch > main:
        return ">"
    return "<"


def _require_greater(name: str, new: Version, main: Version) -> None:
    if new <= main:
        raise CommandError(f"{name}: {new} is not greater than main {main}")


def _shared_major(versions: dict[str, Version]) -> None:
    majors = {version.major for version in versions.values()}
    if len(majors) != 1:
        rendered = ", ".join(f"{name} {version}" for name, version in versions.items())
        raise CommandError(f"MM would differ across repos ({rendered})")


def plan_start_major(repos: list[RepoVersion]) -> Version:
    majors = {repo.branch.major for repo in repos}
    if len(majors) != 1:
        rendered = ", ".join(f"{repo.name} {repo.branch}" for repo in repos)
        raise CommandError(f"repos do not share MM ({rendered})")
    return Version(majors.pop() + 1, 0, 0)


def plan_increment(kind: str, repos: list[RepoVersion]) -> dict[str, Version]:
    """New versions for repos that change. An empty dict means nothing to write."""
    if kind not in {"minor", "patch"}:
        raise CommandError(f"unknown increment {kind}")
    if not any(repo.ahead > 0 for repo in repos):
        return {}

    image: dict[str, Version] = {}
    changes: dict[str, Version] = {}
    for repo in repos:
        if repo.ahead > 0 or repo.is_product:
            base = max(repo.branch, repo.main)
            if kind == "minor":
                new = Version(base.major, base.minor + 1, 0)
            else:
                new = Version(base.major, base.minor, base.patch + 1)
            _require_greater(repo.name, new, repo.main)
            image[repo.name] = new
            if new != repo.branch:
                changes[repo.name] = new
        else:
            image[repo.name] = repo.branch
    _shared_major(image)
    return changes


def plan_set_all(repos: list[RepoVersion], version: Version) -> dict[str, Version]:
    changes: dict[str, Version] = {}
    for repo in repos:
        if version == repo.branch:
            continue
        _require_greater(repo.name, version, repo.main)
        changes[repo.name] = version
    _shared_major({repo.name: changes.get(repo.name, repo.branch) for repo in repos})
    return changes


def plan_set_major_keep_rest(repos: list[RepoVersion], version: Version) -> dict[str, Version]:
    """Product becomes ``version``. Every other repo takes its major and keeps NN and pp."""
    changes: dict[str, Version] = {}
    for repo in repos:
        if repo.is_product:
            new = version
        else:
            new = Version(version.major, repo.branch.minor, repo.branch.patch)
        if new == repo.branch:
            continue
        _require_greater(repo.name, new, repo.main)
        changes[repo.name] = new
    _shared_major({repo.name: changes.get(repo.name, repo.branch) for repo in repos})
    return changes


def plan_major_tag(repos: list[RepoVersion]) -> Version | None:
    """Tag the product version start-major already wrote. ``None`` when nothing changed."""
    if not any(repo.ahead > 0 for repo in repos):
        return None
    majors = {repo.branch.major for repo in repos}
    if len(majors) != 1:
        rendered = ", ".join(f"{repo.name} {repo.branch}" for repo in repos)
        raise CommandError(f"MM would differ across repos ({rendered})")
    product = next(repo for repo in repos if repo.is_product)
    if product.branch.minor != 0 or product.branch.patch != 0:
        raise CommandError(
            f"{product.name} is {product.branch}; a major branch tags MM.0.0 written by start-major"
        )
    _require_greater(product.name, product.branch, product.main)
    return product.branch


def plan_bump_version(
    repos: list[RepoVersion],
    *,
    major: int | None,
    minor: int | None,
    patch: int | None,
) -> dict[str, Version]:
    """File changes for an explicit bump. The numbers on minor and patch are not copied."""
    has_major, has_minor, has_patch = major is not None, minor is not None, patch is not None
    if has_major and has_minor and has_patch:
        return plan_set_major_keep_rest(repos, Version(major, minor, patch))
    if has_major and not has_minor and not has_patch:
        return plan_set_all(repos, Version(major, 0, 0))
    if not has_major and has_minor and has_patch:
        return plan_increment("minor", repos)
    if not has_major and not has_minor and has_patch:
        return plan_increment("patch", repos)
    raise CommandError(
        "pass major, minor, and patch; or major alone; or minor and patch; or patch alone"
    )
