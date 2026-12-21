"""``gu spend``: estimated cost per Claude Code session, shown as a tree.

Modules, in the order data flows through them:

``config``   settings from ``config/spend.yaml`` and the user's overrides.
``collect``  read session logs and desktop records, link sessions, give each API
             message to exactly one session, and write a text-free copy of the logs.
``pricing``  run ``ccusage`` on that copy.
``ledger``   keep per-session totals after Claude Code deletes old logs.
``report``   build the tree and render it.
``cli``      the ``gu spend`` command line.

All amounts are estimates at API list price. They are not a bill.
"""
