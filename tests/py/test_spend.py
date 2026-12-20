"""Tests for ``gu spend``. Every log here is synthetic, and ``ccusage`` is a fake.

The fake prices each output token at $0.01, so expected totals are easy to read.
"""

from __future__ import annotations

import json
import os
import sys
import textwrap
from pathlib import Path

import pytest

from spend import cli, collect, ledger, report
from spend import config as settings

FAKE_CCUSAGE = """\
#!{python}
import json, os, pathlib
rows = {{}}
for path in pathlib.Path(os.environ["CLAUDE_CONFIG_DIR"], "projects").rglob("*.jsonl"):
    for line in path.read_text().splitlines():
        entry = json.loads(line)
        usage = entry["message"]["usage"]
        rows.setdefault(entry["sessionId"], {{}})[entry["message"]["id"]] = usage["output_tokens"]
assert os.environ["DO_NOT_TRACK"] == "1"
assert os.environ["CCUSAGE_TELEMETRY_DISABLED"] == "1"
print(json.dumps({{"sessions": [
    {{"sessionId": k, "totalCost": sum(v.values()) / 100}} for k, v in rows.items()]}}))
"""


class World:
    """A throwaway home with logs, desktop records and settings."""

    def __init__(self, root: Path) -> None:
        self.root = root
        self.claude = root / "claude"
        self.desktop = root / "desktop"
        self.cowork = root / "cowork"
        self.state = root / "state"
        self.clock = 0

    def message(self, cli_id: str, ident: str, out: int, **extra) -> dict:
        self.clock += 1
        return {
            "type": "assistant",
            "sessionId": cli_id,
            "timestamp": f"2026-12-{1 + self.clock // 60:02d}T00:{self.clock % 60:02d}:00Z",
            "cwd": "/repo",
            "message": {
                "id": ident,
                "model": "claude-sonnet-5-5",
                "role": "assistant",
                "content": [{"type": "text", "text": "SECRET conversation text"}],
                "usage": {"input_tokens": 1, "output_tokens": out},
            },
            **extra,
        }

    def log(self, cli_id: str, entries: list[dict], root: Path | None = None) -> Path:
        path = (root or self.claude / "projects") / "-repo" / f"{cli_id}.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("".join(json.dumps(e) + "\n" for e in entries), encoding="utf-8")
        return path

    def record(self, key: str, cli_id: str, created: int, **extra) -> None:
        path = self.desktop / "account" / "org" / f"local_{key}.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        data = {"sessionId": key, "cliSessionId": cli_id, "createdAt": created, "title": key}
        path.write_text(json.dumps({**data, **extra}), encoding="utf-8")


@pytest.fixture
def world(tmp_path, monkeypatch) -> World:
    made = World(tmp_path)
    overrides = tmp_path / "spend.yaml"
    overrides.write_text(
        textwrap.dedent(f"""\
            claude_dir: {made.claude}
            desktop_sessions_dir: {made.desktop}
            cowork_sessions_dir: {made.cowork}
            state_dir: {made.state}
            """),
        encoding="utf-8",
    )
    fake = tmp_path / "ccusage"
    fake.write_text(FAKE_CCUSAGE.format(python=sys.executable), encoding="utf-8")
    fake.chmod(0o755)
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("GU_SPEND_CONFIG", str(overrides))
    monkeypatch.setenv("GU_SPEND_CCUSAGE", str(fake))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    return made


def fork(world: World) -> None:
    """A parent ($1.00 own), a fork that adds $0.20 and a fork that adds nothing."""
    shared = world.message("p", "m1", 100)
    world.log("p", [shared])
    world.log("c", [{**shared, "sessionId": "c"}, world.message("c", "m2", 20)])
    world.log("e", [{**shared, "sessionId": "e"}])
    world.record("parent", "p", 1000)
    world.record("child", "c", 2000, forkedFromSessionId="parent")
    world.record("empty", "e", 3000, forkedFromSessionId="parent")


def rows() -> dict:
    return report.refresh(settings.load())


def test_a_fork_is_charged_only_for_its_own_messages(world):
    fork(world)
    got = rows()
    assert {k: r.own_usd for k, r in got.items()} == {"parent": 1.0, "child": 0.2, "empty": 0}
    assert not got["empty"].unpriced
    roots = report.build_tree(got, ("fork", "started"))
    assert [n.row.key for n in roots] == ["parent"]
    assert roots[0].total == pytest.approx(1.2)


def test_the_parent_wins_even_when_the_fork_sorts_first(world):
    shared = world.message("a-child", "m1", 100)
    world.log("z-parent", [{**shared, "sessionId": "z-parent"}])
    world.log("a-child", [{**shared, "requestSessionId": "z-parent"}])
    got = rows()
    assert got["z-parent"].own_usd == 1.0
    assert got["a-child"].own_usd == 0
    assert (got["a-child"].parent, got["a-child"].link) == ("z-parent", "fork")


def test_started_sessions_hang_under_their_starter_unless_turned_off(world):
    world.log("a", [world.message("a", "m1", 10)])
    world.log("b", [world.message("b", "m2", 30)])
    world.record("first", "a", 1000)
    world.record("second", "b", 2000, spawnedFrom={"sessionId": "first"})
    got = rows()
    both = report.build_tree(got, ("fork", "started"))
    assert [(n.row.key, round(n.total, 2)) for n in both] == [("first", 0.4)]
    forks_only = report.build_tree(got, ("fork",))
    assert [n.row.key for n in forks_only] == ["second", "first"]


def test_logs_of_one_desktop_session_are_joined(world):
    world.log("old", [world.message("old", "m1", 10)])
    world.log("new", [world.message("new", "m2", 10)])
    world.record("one", "new", 1000, priorCliSessionIds=["old"])
    got = rows()
    assert list(got) == ["one"]
    assert got["one"].own_usd == pytest.approx(0.2)
    assert got["one"].recorded_usd is None


def test_subagent_and_cowork_logs_are_counted(world):
    main = world.log("a", [world.message("a", "m1", 10)])
    sub = main.parent / "a" / "subagents" / "agent-1.jsonl"
    sub.parent.mkdir(parents=True)
    sub.write_text(json.dumps(world.message("a", "m2", 5)) + "\n", encoding="utf-8")
    projects = world.cowork / "account" / "org" / "local_w" / ".claude" / "projects"
    world.log("w", [world.message("w", "m3", 7)], root=projects)
    got = rows()
    assert got["a"].own_usd == pytest.approx(0.15)
    assert (got["w"].source, got["w"].own_usd) == ("cowork", pytest.approx(0.07))


def test_claude_code_figure_is_shown_only_when_usable(world):
    cost = {"type": "cost-state", "totalCostUSD": 2.5}
    world.log("ok", [world.message("ok", "m1", 10), cost])
    world.log("zero", [world.message("zero", "m2", 10), {**cost, "totalCostUSD": 0}])
    world.log("none", [world.message("none", "m3", 10)])
    got = rows()
    assert [got[k].recorded_usd for k in ("ok", "zero", "none")] == [2.5, None, None]
    assert report.refresh(settings.load(), {"none": 0.4})["none"].recorded_usd == 0.4
    assert rows()["none"].recorded_usd == 0.4  # kept in the ledger


def test_an_out_of_date_figure_is_not_shown(world):
    cost = {"type": "cost-state", "totalCostUSD": 2.5}
    first = world.message("a", "m1", 10)
    path = world.log("a", [first, cost, first])  # a repeated line is not new work
    assert rows()["a"].recorded_usd == 2.5
    path.write_text(
        path.read_text() + json.dumps(world.message("a", "m2", 10)) + "\n", encoding="utf-8"
    )
    assert rows()["a"].recorded_usd is None  # neither from the log nor from the ledger


def test_subagent_work_before_the_save_keeps_the_figure(world):
    first = world.message("a", "m1", 10)
    helper = world.message("a", "s1", 10)
    after = world.message("a", "m2", 10)
    main = world.log("a", [first, after, {"type": "cost-state", "totalCostUSD": 2.5}])
    sub = main.parent / "a" / "subagents" / "agent-1.jsonl"
    sub.parent.mkdir(parents=True)
    sub.write_text(json.dumps(helper) + "\n", encoding="utf-8")
    assert rows()["a"].recorded_usd == 2.5
    late = world.message("a", "s2", 10)
    sub.write_text(sub.read_text() + json.dumps(late) + "\n", encoding="utf-8")
    assert rows()["a"].recorded_usd is None


def test_the_split_copy_holds_no_conversation_text(world, tmp_path):
    fork(world)
    sessions = collect.read_sessions(settings.load())
    collect.assign(sessions, set())
    collect.write_split(sessions, tmp_path / "split")
    written = "".join(p.read_text() for p in (tmp_path / "split").rglob("*.jsonl"))
    assert "m1" in written and "SECRET" not in written
    assert written.count('"m1"') == 1


def test_totals_survive_deleted_logs_without_charging_the_fork(world):
    fork(world)
    rows()
    (world.claude / "projects" / "-repo" / "p.jsonl").unlink()
    got = rows()
    assert got["parent"].own_usd == 1.0
    assert got["child"].own_usd == 0.2
    assert got["empty"].own_usd == 0
    roots = report.build_tree(got, ("fork", "started"))
    assert [(n.row.key, round(n.total, 2)) for n in roots] == [("parent", 1.2)]


def test_partly_deleted_session_keeps_its_stored_total(world):
    path = world.log("a", [world.message("a", "m1", 10), world.message("a", "m2", 20)])
    rows()
    path.write_text(path.read_text().splitlines()[0] + "\n", encoding="utf-8")
    assert rows()["a"].own_usd == pytest.approx(0.3)


def test_a_session_that_loses_its_desktop_record_is_not_counted_twice(world):
    world.log("a", [world.message("a", "m1", 10)])
    world.record("desk", "a", 1000)
    rows()
    (world.desktop / "account" / "org" / "local_desk.json").unlink()
    got = rows()
    assert list(got) == ["a"]


def test_an_interrupted_save_leaves_the_old_ledger(world, monkeypatch):
    world.log("a", [world.message("a", "m1", 10)])
    rows()
    before = (world.state / "ledger.jsonl").read_text()
    world.log("b", [world.message("b", "m2", 10)])

    def killed(*_args):
        raise KeyboardInterrupt

    monkeypatch.setattr(os, "replace", killed)
    with pytest.raises(KeyboardInterrupt):
        rows()
    assert (world.state / "ledger.jsonl").read_text() == before
    monkeypatch.undo()


def test_an_unfinished_last_line_is_ignored_and_a_bad_line_is_not(world):
    path = world.log("a", [world.message("a", "m1", 10)])
    path.write_text(path.read_text() + '{"half', encoding="utf-8")
    assert rows()["a"].own_usd == pytest.approx(0.1)
    path.write_text('{"broken\n' + path.read_text(), encoding="utf-8")
    assert cli.main(["report"]) == 2


def test_errors_print_no_total_and_leave_the_ledger_alone(world, monkeypatch, capsys):
    world.log("a", [world.message("a", "m1", 10)])
    rows()
    before = (world.state / "ledger.jsonl").read_text()
    monkeypatch.setenv("GU_SPEND_CCUSAGE", "/nonexistent/ccusage")
    assert cli.main(["report"]) == 1
    assert capsys.readouterr().out == ""
    assert (world.state / "ledger.jsonl").read_text() == before


def test_a_damaged_ledger_is_reported(world, capsys):
    world.log("a", [world.message("a", "m1", 10)])
    rows()
    (world.state / "ledger.jsonl").write_text("nonsense\n", encoding="utf-8")
    assert cli.main(["report"]) == 2
    assert "damaged" in capsys.readouterr().err
    with pytest.raises(Exception, match="damaged"):
        ledger.load(world.state)


def test_report_text_tree_scope_and_since(world, capsys):
    fork(world)
    world.log("other", [world.message("other", "m9", 500)])
    assert cli.main(["report", "--session", "c"]) == 0
    out = capsys.readouterr().out
    assert "parent" in out and "├─ fork: child *" in out and "└─ fork: empty" in out
    assert "other" not in out and "Total: $1.20 in 3 session(s)." in out
    assert cli.main(["report", "--session", "c", "--all"]) == 0
    assert "other" in capsys.readouterr().out
    assert cli.main(["report", "--since", "2027-01-01"]) == 0
    assert "No sessions found." in capsys.readouterr().out
    assert cli.main(["report", "--since", "2026-12-01"]) == 0
    assert "at their whole cost" in capsys.readouterr().out
    assert cli.main(["report", "--json"]) == 0
    tree = json.loads(capsys.readouterr().out)
    assert tree[0]["total_usd"] == 5.0 and "message_ids" not in tree[0]


def test_unpriced_sessions_are_flagged(world, tmp_path, monkeypatch, capsys):
    world.log("a", [world.message("a", "m1", 0)])
    assert cli.main(["report"]) == 0
    assert "unpriced" in capsys.readouterr().out


def test_unknown_settings_and_bad_arguments_are_refused(world, tmp_path):
    (tmp_path / "spend.yaml").write_text("titel_width: 3\n", encoding="utf-8")
    assert cli.main(["report"]) == 2
    with pytest.raises(SystemExit) as caught:
        cli.main(["report", "--since", "yesterday"])
    assert caught.value.code == 1
