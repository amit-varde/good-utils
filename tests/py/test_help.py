from release_mgt.help import render_help
from release_mgt.workspace import main


def test_help_lists_start_feature_and_start_bugfix(capsys):
    assert main(["--help"]) == 0
    out = capsys.readouterr().out
    assert "start-minor" in out
    assert "start-bugfix" in out
    assert "start-feature" in out
    assert "start-patch" in out
    assert "start-major" in out
    assert "\033[" not in out


def test_command_help_uses_the_canonical_name(capsys):
    assert main(["start-major", "--help"]) == 0
    out = capsys.readouterr().out
    assert "start-feature" in out
    assert "start-major" in out


def test_color_wraps_the_title():
    text = render_help("", color=True)
    assert "\033[1;96mgu dev\033[0m" in text
    assert "start-bugfix" in text
    assert "start-feature" in text
