from release_mgt.errors import CommandError
from release_mgt.versions import (
    RepoVersion,
    Version,
    parse_tag,
    plan_bump_version,
    plan_increment,
    plan_major_tag,
    plan_start_major,
    read_assignment,
    relation,
    tag_name,
    write_assignment,
)


def _repo(name, branch, main, ahead, product=False):
    return RepoVersion(name, product, Version(*branch), Version(*main), ahead)


def test_relation_and_assignment_round_trip():
    assert relation(Version(1, 4, 0), Version(1, 4, 0)) == "="
    assert relation(Version(1, 4, 2), Version(1, 4, 0)) == ">"
    assert relation(Version(1, 4, 2), Version(1, 6, 0)) == "<"
    text = 'version = "1.4.0"\n'
    assert read_assignment(text, path="pyproject.toml") == Version(1, 4, 0)
    assert write_assignment(text, Version(1, 5, 0), path="pyproject.toml") == 'version = "1.5.0"\n'
    assert write_assignment("no version\n", Version(1, 0, 0), path="init.py").endswith(
        '__version__ = "1.0.0"\n'
    )


def test_tag_name_and_parse_tag_default_to_v_prefix():
    assert tag_name(Version(1, 4, 0)) == "v1.4.0"
    assert parse_tag("v1.4.0") == Version(1, 4, 0)
    assert parse_tag("1.4.0") is None


def test_tag_name_and_parse_tag_honor_a_custom_prefix():
    assert tag_name(Version(1, 4, 0), prefix="release-") == "release-1.4.0"
    assert parse_tag("release-1.4.0", prefix="release-") == Version(1, 4, 0)
    assert parse_tag("v1.4.0", prefix="release-") is None


def test_read_and_write_assignment_honor_custom_variable_names():
    names = ("VERSION",)
    text = 'VERSION = "1.4.0"\n'
    assert read_assignment(text, path="pkg.py", variable_names=names) == Version(1, 4, 0)
    assert read_assignment(text, path="pkg.py") is None
    updated = write_assignment(text, Version(1, 5, 0), path="pkg.py", variable_names=names)
    assert updated == 'VERSION = "1.5.0"\n'
    appended = write_assignment(
        "no version\n", Version(2, 0, 0), path="pkg.py", variable_names=names
    )
    assert appended.endswith('VERSION = "2.0.0"\n')


def test_increment_starts_from_the_higher_version_and_skips_an_unchanged_repo():
    changes = plan_increment(
        "minor",
        [
            _repo("product", (1, 4, 0), (1, 4, 0), 0, product=True),
            _repo("changed", (1, 4, 2), (1, 6, 0), 1),
            _repo("idle", (1, 4, 1), (1, 4, 1), 0),
        ],
    )
    assert changes["product"] == Version(1, 5, 0)
    assert changes["changed"] == Version(1, 7, 0)
    assert "idle" not in changes


def test_increment_refuses_when_major_would_diverge():
    try:
        plan_increment(
            "patch",
            [
                _repo("product", (1, 0, 0), (1, 0, 0), 1, product=True),
                _repo("other", (2, 0, 0), (2, 0, 0), 1),
            ],
        )
    except CommandError as exc:
        assert "MM would differ" in str(exc)
    else:
        raise AssertionError("expected refusal")


def test_no_commits_writes_nothing():
    assert plan_increment("minor", [_repo("product", (1, 4, 0), (1, 4, 0), 0, product=True)]) == {}
    assert plan_major_tag([_repo("product", (2, 0, 0), (1, 0, 0), 0, product=True)]) is None


def test_major_tag_does_not_increment_again():
    version = plan_major_tag([_repo("product", (2, 0, 0), (1, 0, 0), 1, product=True)])
    assert version == Version(2, 0, 0)


def test_explicit_forms():
    repos = [
        _repo("product", (1, 2, 0), (1, 0, 0), 1, product=True),
        _repo("lib", (1, 4, 2), (1, 4, 2), 0),
    ]
    exact = plan_bump_version(repos, major=1, minor=4, patch=0)
    assert exact["product"] == Version(1, 4, 0)
    assert "lib" not in exact

    reset = plan_bump_version(repos, major=2, minor=None, patch=None)
    assert reset == {"product": Version(2, 0, 0), "lib": Version(2, 0, 0)}

    minor = plan_bump_version(repos, major=None, minor=9, patch=9)
    assert minor["product"] == Version(1, 3, 0)
    assert "lib" not in minor

    patch = plan_bump_version(
        [_repo("product", (1, 4, 2), (1, 4, 0), 1, product=True)],
        major=None,
        minor=None,
        patch=1,
    )
    assert patch["product"] == Version(1, 4, 3)


def test_unsupported_bump_combination():
    repos = [_repo("product", (1, 0, 0), (1, 0, 0), 1, product=True)]
    try:
        plan_bump_version(repos, major=None, minor=1, patch=None)
    except CommandError as exc:
        assert "pass major" in str(exc)
    else:
        raise AssertionError("expected refusal")


def test_start_major_requires_a_shared_major():
    try:
        plan_start_major(
            [
                _repo("product", (1, 0, 0), (1, 0, 0), 0, product=True),
                _repo("lib", (0, 3, 0), (0, 3, 0), 0),
            ]
        )
    except CommandError as exc:
        assert "do not share MM" in str(exc)
    else:
        raise AssertionError("expected refusal")
    assert plan_start_major([_repo("product", (1, 4, 2), (1, 4, 2), 0, product=True)]) == Version(
        2, 0, 0
    )
