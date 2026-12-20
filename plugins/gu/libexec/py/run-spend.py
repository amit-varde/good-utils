#!/usr/bin/env python3
"""Entry point ``gu`` runs for ``gu spend``.

Usage: ``python3 run-spend.py [report|setup] [options]``. ``libexec/cmd/spend.sh`` calls it
after ``libexec/py/python.bash`` has checked the interpreter and pyyaml.

It is run as a script, not with ``python3 -m``, so Python puts this file's directory (which
holds the ``spend`` package) first on ``sys.path`` and never the working directory.

Exit codes: see ``spend/cli.py``.
"""

from __future__ import annotations

import sys

MIN_PYTHON = (3, 11)

if __name__ == "__main__":
    if sys.version_info < MIN_PYTHON:
        sys.stderr.write("gu: spend: Python 3.11 or newer is needed\n")
        raise SystemExit(2)
    from spend.cli import main

    raise SystemExit(main(sys.argv[1:]))
