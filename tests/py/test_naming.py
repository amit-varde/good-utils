import pytest

from release_mgt.errors import CommandError
from release_mgt.naming import major_branch, minor_branch, parse_work_branch, patch_branch

WS = {
    "major_branch_prefix": "major/",
    "minor_branch_prefix": "minor/",
    "patch_branch_prefix": "patch/",
}


def test_branch_names_carry_the_version_and_a_readable_name():
    assert minor_branch("minor/", 1, "price") == "minor/1-price"
    assert minor_branch("minor/", 1, "CSV Documentation") == "minor/1-CSV-Documentation"
    assert patch_branch("patch/", 1, 4, "ABC-123") == "patch/1-4-ABC-123"
    assert major_branch("major/", 2, "reprice") == "major/2-reprice"
    parsed = parse_work_branch("patch/1-4-offset-commit", WS)
    assert parsed is not None
    assert parsed.kind == "patch"
    assert parsed.major == 1
    assert parsed.minor == 4
    assert parsed.name == "offset-commit"


def test_name_must_not_be_a_version_number():
    with pytest.raises(CommandError):
        minor_branch("minor/", 1, "4")
    with pytest.raises(CommandError):
        minor_branch("minor/", 1, "1.2")


def test_main_is_not_a_work_branch():
    assert parse_work_branch("main", WS) is None
    assert parse_work_branch("feat/price", WS) is None
