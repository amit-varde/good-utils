"""``python -m release_mgt``."""

from __future__ import annotations

import sys

from release_mgt.workspace import main

if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
