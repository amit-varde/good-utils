#!/usr/bin/env python3
"""Entry point ``gu`` runs for ``gu dev`` and ``gu pins``.

Usage: ``python3 run-release-mgt.py dev|pins [args...]``. ``libexec/cmd/dev.sh`` and
``libexec/cmd/pins.sh`` call it after ``libexec/py/python.bash`` has checked the interpreter.

It is run as a script, not with ``python3 -m``, so Python puts this file's directory (which
holds the ``release_mgt`` package) first on ``sys.path`` and never the working directory: a
``yaml.py`` or ``release_mgt/`` in the product repo cannot shadow the real modules.

Exit codes: those of the command, or 2 when the interpreter is too old or the first argument
is not ``dev`` or ``pins``. It writes nothing itself.
"""

from __future__ import annotations

import sys

MIN_PYTHON = (3, 11)


def main(argv: list[str]) -> int:
    if sys.version_info < MIN_PYTHON:
        found = ".".join(str(part) for part in sys.version_info[:3])
        want = ".".join(str(part) for part in MIN_PYTHON)
        sys.stderr.write(
            f"error: gu dev needs Python {want} or newer; {sys.executable} is {found}\n"
        )
        return 2
    if not argv or argv[0] not in ("dev", "pins"):
        sys.stderr.write("usage: run-release-mgt.py dev|pins [args...]\n")
        return 2
    if argv[0] == "pins":
        from release_mgt.pins import main as pins_main

        return pins_main(argv[1:])
    from release_mgt.workspace import main as dev_main

    return dev_main(argv[1:])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
