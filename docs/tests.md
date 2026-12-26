# Tests

[← README](../README.md)

Every `tests/test-*.sh` is a self-contained check that builds throwaway repositories under one temporary
directory, touches nothing outside it, and exits 0 when every check passed and 1 when one failed. CI runs them on
ubuntu only. They run on macOS on the releasing Mac, before a release
([macOS checks](release.md#macos-checks-on-the-releasing-mac)). The tests for the Python commands are in [gu dev and gu pins](dev.md#tests), and the session skills'
suite is `tests/test-gu-wtf.sh` (see [the guide](wtf.md#development-and-release)).

| Test | Covers |
|---|---|
| `tests/test-macos-checks.sh` | `scripts/macos-checks.sh` against stub checks: the refusal off macOS, resume, `--fresh`, a dirty tree, and bad lists |
| `tests/test-bootstrap.sh` | `bootstrap.sh` with a fake `setup.sh`, fake `python3` and a throwaway prefix: prerequisites, links, uninstall, flags and exit codes |
| `tests/test-gu-implement.sh` | `implement-progress.py`, behind `/gu-wtf-implement`: create, resume, updates, refusals, the tree and its cost, with a fake `gu` |
| `tests/test-gu-br.sh` | `gu br` against a throwaway repo and a local bare origin: list, switch, create, delete, and every refusal |
| `tests/test-gu-spend.sh` | `gu spend` through `gu`: help, an empty home, the refusal when `ccusage` is not installed, and exit codes. The logic is in `tests/py/test_spend.py`, on synthetic logs with a fake `ccusage` |
| `tests/test-gu-push.sh` | `gu push` against a throwaway repo and a local bare origin: the commit, the push and every refusal |
| `tests/test-gu-update-to.sh` | `gu update --to`: switching branches, then fast-forwarding, in two clones with different default branches |
| `tests/test-gu-worktree.sh` | `gu worktree`: add, list, remove, cleanup and the lock hook |
| `tests/test-update-plan.sh` | The update plan owns the bucket's depth, and a submodule path may contain a space |
