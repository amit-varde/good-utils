"""Build the session tree and render it."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field

from spend import ledger, pricing
from spend.collect import Session, assign, read_sessions
from spend.config import Config
from spend.ledger import Row


@dataclass
class Node:
    """A session and the sessions that came from it."""

    row: Row
    children: list[Node] = field(default_factory=list)

    @property
    def total(self) -> float:
        return self.row.own_usd + sum(child.total for child in self.children)

    def walk(self):
        yield self
        for child in self.children:
            yield from child.walk()


def _claimed(stored: dict[str, Row], sessions: list[Session]) -> set[str]:
    """Message IDs charged to a session whose own logs no longer hold them."""
    by_key = {session.key: session for session in sessions}
    pairs = ledger.matches(stored, {key: s.cli_ids for key, s in by_key.items()})
    claimed: set[str] = set()
    for key, row in stored.items():
        match = by_key.get(pairs[key] or "")
        held = {r.message_id for log in match.logs for r in log.rows} if match else set()
        claimed.update(i for i in row.message_ids if i not in held)
    return claimed


def refresh(config: Config, live: dict[str, float] | None = None) -> dict[str, Row]:
    """Read the logs, price them, update the ledger and return every row.

    Args:
        config: settings.
        live: Claude Code's current figure per CLI session ID, for sessions that
            are still running.

    Raises:
        SpendError, SetupError: see ``collect`` and ``pricing``. The ledger is
            left unchanged.
    """
    live = live or {}
    with ledger.locked(config.state_dir):
        stored = ledger.load(config.state_dir)
        sessions = read_sessions(config)
        assign(sessions, _claimed(stored, sessions))
        costs = pricing.price(config, sessions)
        fresh = {}
        for session in sessions:
            own = sum(costs.get(cli_id, 0.0) for cli_id in session.cli_ids)
            parent, link = session.parent
            current = [live[i] for i in session.cli_ids if i in live]
            recorded = current[-1] if current else session.recorded_usd
            fresh[session.key] = Row(
                key=session.key,
                cli_ids=session.cli_ids,
                title=session.title or session.cli_ids[-1][:8],
                source=session.source,
                parent=parent,
                link=link,
                own_usd=round(own, 6),
                tokens=session.tokens,
                unpriced=session.tokens > 0 and own == 0,
                recorded_usd=recorded,
                recorded_tokens=None if recorded is None else session.tokens,
                first=session.first,
                last=session.last,
                message_ids=sorted(session.message_ids),
            )
        merged = ledger.merge(stored, fresh)
        ledger.save(config.state_dir, merged)
    return merged


def build_tree(rows: dict[str, Row], links: tuple[str, ...]) -> list[Node]:
    """Return the root sessions, costliest tree first."""
    nodes = {key: Node(row) for key, row in rows.items()}
    parent_of: dict[str, str] = {}
    for key, row in sorted(rows.items()):
        if row.parent not in nodes or row.link not in links:
            continue
        step, seen = row.parent, {key}
        while step is not None and step not in seen:
            seen.add(step)
            step = parent_of.get(step)
        if step is None:  # no cycle
            parent_of[key] = row.parent
            nodes[row.parent].children.append(nodes[key])
    for node in nodes.values():
        node.children.sort(key=lambda child: (child.row.first, child.row.key))
    roots = [node for key, node in nodes.items() if key not in parent_of]
    return sorted(roots, key=lambda node: (-node.total, node.row.key))


def select(roots: list[Node], session: str | None, since: str | None) -> list[Node]:
    """Keep the tree holding ``session``, or the trees active since a date."""
    if session:
        return [
            root
            for root in roots
            if any(session in (n.row.key, *n.row.cli_ids) for n in root.walk())
        ]
    if since:
        return [root for root in roots if any(n.row.last >= since for n in root.walk())]
    return roots


def _money(value: float | None) -> str:
    return "-" if value is None else f"${value:,.2f}"


def render(roots: list[Node], config: Config, current: str | None, since: str | None = None) -> str:
    """The report as plain text."""
    if not roots:
        return "No sessions found."
    lines: list[tuple[str, str, str, str]] = []

    def add(node: Node, lead: str, branch: str, child_lead: str) -> None:
        row = node.row
        label = {"fork": "fork: ", "started": "started: "}.get(row.link or "", "") if lead else ""
        if row.source == "cowork":
            label += "[cowork] "
        mark = " *" if current and current in (row.key, *row.cli_ids) else ""
        text = label + " ".join(row.title.split())
        if len(text) > config.title_width:
            text = text[: config.title_width - 1] + "…"
        own = "unpriced" if row.unpriced else _money(row.own_usd)
        name = lead + branch + text + mark
        lines.append((name, own, _money(node.total), _money(row.recorded_usd)))
        for index, child in enumerate(node.children):
            last = index == len(node.children) - 1
            add(child, lead + child_lead or " ", "└─ " if last else "├─ ", "   " if last else "│  ")

    for root in roots:
        add(root, "", "", "")
    head = ("Session", "Own", "With children", "Claude Code")
    widths = [max(len(line[i]) for line in [head, *lines]) for i in range(4)]
    out = [
        "  ".join([line[0].ljust(widths[0])] + [line[i].rjust(widths[i]) for i in (1, 2, 3)])
        for line in [head, *lines]
    ]
    nodes = [node for root in roots for node in root.walk()]
    first = min((n.row.first for n in nodes if n.row.first), default="")
    out.append("")
    out.append(f"Total: {_money(sum(r.total for r in roots))} in {len(nodes)} session(s).")
    if since:
        out.append(f"Trees active since {since}, at their whole cost, earlier days included.")
    if first:
        out.append(f"Earliest activity counted: {first[:10]}.")
    out.append(
        "Own and With children: ccusage. Claude Code: its own figure, - when none or out of date. "
        "Estimates at API list price, not a bill."
    )
    if current:
        out.append("* this session")
    if any(n.row.unpriced for n in nodes):
        out.append("unpriced: ccusage has no price for the model; totals leave it out.")
    return "\n".join(out)


def as_json(roots: list[Node]) -> list[dict]:
    def node_dict(node: Node) -> dict:
        data = asdict(node.row)
        del data["message_ids"]
        data["total_usd"] = round(node.total, 6)
        data["children"] = [node_dict(child) for child in node.children]
        return data

    return [node_dict(root) for root in roots]
