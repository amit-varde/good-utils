# gu dev and gu pins

[← README](../README.md)

`gu dev` drives the branch, version and release workflow of one **product repo** and the
repos it lists (usually its submodules) in a `workspace.yaml` at its root. `gu pins` audits
a repo's submodule pointers. Both are Python (`plugins/gu/libexec/py/release_mgt`); `gu`
checks the interpreter first. The skills are [`/gu-git-dev`](../plugins/gu/skills/gu-git-dev/SKILL.md)
and [`/gu-git-pins`](../plugins/gu/skills/gu-git-pins/SKILL.md).

## Requirements

| Needs | For | When missing |
|---|---|---|
| Python 3.11 or newer (`python3` on PATH, or `GU_PYTHON`) | `gu dev`, `gu pins` | Exit 2, nothing changed, and the install command (`brew install python`, `sudo apt-get install -y python3` or `sudo dnf install -y python3`) |
| `pyyaml` for that Python | `gu dev`, except `--help` | Exit 2, nothing changed, and the install command for that Python (`brew install pyyaml` for Homebrew's Python, `sudo apt-get install -y python3-yaml` or `sudo dnf install -y python3-pyyaml` for the system one, `python -m pip install pyyaml` in a virtualenv, `python -m pip install --user pyyaml` otherwise) |
| `git` | both | Exit 2 |
| `gh`, signed in | `gu dev pr`, `gu dev pr-merge` | Exit 2 with gh's error |

On a terminal, `gu` offers to run the install command and runs it only on `y`. Anywhere
else (a skill, a script, CI) it prints the command and stops. `-f` never answers this
question. Python is optional for good-utils as a whole: only these two commands need it.

## Commands

Run from anywhere inside the product repo. Every command also takes `--dry-run` (print the
steps, write nothing), before or after the command name, and every command can be spelled
as a flag (`gu dev --status` is `gu dev status`). `gu dev` alone prints the help.

| Command | Does | Writes |
|---|---|---|
| `start-minor --name N [--release MM.NN.pp]` | Branch `<minor_branch_prefix><MM>-<N>` in every repo from the product tag (the highest one when `--release` is left out), point `.gitmodules` at it, push | branches, `.gitmodules` commit, pushes |
| `start-bugfix --name N [--release MM.NN.pp]` (alias `start-patch`) | The same for `<patch_branch_prefix><MM>-<NN>-<N>` | the same |
| `start-feature --name N` (alias `start-major`) | Branch `<major_branch_prefix><MM+1>-<N>` from the highest product tag, set every repo to `MM+1.0.0`, push. No tag | the same, plus version commits |
| `sync` | Move each gitlink to the tip of the branch its submodule tracks | gitlinks (unstaged) |
| `finish [--force]` | Point `.gitmodules` back at the default branch once every work branch is merged, then `sync` | `.gitmodules`, gitlinks (uncommitted) |
| `status` | Branch, short SHA and clean/dirty for every repo | nothing |
| `repo-versions` | Each repo's version on the branch and on `origin/<default_branch>`; exit 1 when the majors differ | nothing |
| `repo-versions-update` | Check out the product tag that matches the product's version file, and its gitlinks | detached checkouts |
| `bump-version [--major N] [--minor N] [--patch N]` | Write an explicit release into the version files, commit, tag the product repo | version commits, one annotated tag |
| `bump-versions` | The same, with the increment chosen by the branch kind (major tags `MM.0.0`, minor bumps `NN`, patch bumps `pp`) | the same |
| `ci` | Push the work branch in every repo, and the product's tags | pushes |
| `pr` | Open one pull request per repo that is ahead of the default branch; skips a repo whose pull request is open | pull requests |
| `pr-merge` | Merge every pull request of the work branch with `release.merge_strategy`, or merge none if any is blocked | merges on GitHub |

`gu dev <command> --help` describes one command. Exit codes: 0 done, 1 a precondition failed
or a step refused, 2 the workspace could not be read (no `workspace.yaml`, invalid YAML, a
missing key, no pyyaml).

**Inputs from the environment.** `DRY_RUN=1` does what `--dry-run` does. The name, the
release and the version numbers come only from their options, so a variable that happens to
be set in your shell never changes what is branched or released. A Makefile passes them on
explicitly: `gu dev start-minor --name "$(NAME)"`.

## workspace.yaml

The one configuration file. [`plugins/gu/libexec/py/workspace.example.yaml`](../plugins/gu/libexec/py/workspace.example.yaml)
is a complete annotated copy; `gu --prefix` shows where it is installed.

| Key | Required | Default | Meaning |
|---|---|---|---|
| `default_branch` | yes | | The branch work merges into, on `origin` |
| `minor_branch_prefix`, `patch_branch_prefix`, `major_branch_prefix` | yes | | Work-branch prefixes, for example `minor/` |
| `repos[]` | yes | | Every repo. Each has `name`, `path` (relative; `.` is the product repo), `version_files` (a non-empty list), and optionally `product: true` (exactly one) and `submodule: true` |
| `release.tag_prefix` | no | `v` | Product tags are `<tag_prefix>MM.NN.pp` |
| `release.version_assignment.variable_names` | no | `["__version__", "version"]` | Names recognised on the left of `= "MM.NN.pp"` in a version file. The first is written to a file that has none |
| `release.merge_strategy` | no | `squash` | `squash`, `merge` or `rebase`: the `gh pr merge` flag |
| `release.pr.title_template`, `release.pr.body_template` | no | `{version} {branch}`, `Release {version} {branch}.` | Pull request text. Placeholders: `{version}`, `{branch}` |
| `release.commit_messages.set_version`, `.bump_version`, `.track_branch` | no | `Set version to {version}.`, `Bump version to {version}.`, `Track {branch}.` | Commit subjects |

`NAME` (the `--name` value) is a slug, a ticket ID such as `ABC-123`, or a title (spaces
become hyphens). It starts with a letter and is never a version number.

## State, failure and recovery

**Where state lives.** In git, in the repos `workspace.yaml` lists: branches, commits,
annotated tags, `.gitmodules` and the version files. On GitHub: pushed branches, pull
requests and merges. And, only while `start-*` or `bump-version(s)` runs, a **resume
journal**: `<product repo's git dir>/gu/dev-journal.json` (`git rev-parse --git-path
gu/dev-journal.json`), never committed or pushed. `gu dev` is the only thing that writes it.

**Interrupted runs.** `start-*` and `bump-version(s)` write to several repos in turn. Before
the first write they record their plan in the journal; after the last step they delete it.
Run the **same command again** and it carries out the recorded plan, skipping every step
already done. A re-run never bumps a version twice and never refuses its own half-made
branch. Version files are replaced whole (a temp file moved into place), so a kill never
leaves half a file.

| Command | Interrupted after | Left behind | Re-run does |
|---|---|---|---|
| `start-*` | some branches created | those branches, checked out; maybe `.gitmodules` edited | switches to the existing branches, creates the rest, commits, pushes |
| `start-*` | commits, before the push | the branch committed in every repo, not on origin | pushes |
| `bump-version(s)` | some version files written or committed | those files or commits | writes and commits the rest of the recorded versions, tags |
| `bump-version(s)` | every commit, before the tag | the commits, no tag | creates the tag (and accepts one already on HEAD) |
| `ci` | some repos pushed | those pushes | pushes again; pushing what is there is a no-op |
| `pr` | some pull requests opened | those pull requests | opens only the missing ones |
| `pr-merge` | some pull requests merged | those merges | counts a merged pull request whose head is the checkout's `HEAD` as done and merges the rest |
| `finish`, `sync`, `repo-versions-update` | any step | a partly updated `.gitmodules` or checkout | the same steps again; each sets a value rather than adding one |

While a journal exists, the other journalled command and a `start-*` with different options
refuse and name the file and the command to re-run. A resumed run accepts uncommitted
changes only in the files the tool writes (the version files, `.gitmodules`, the gitlinks);
any other change still refuses. A temp file `.<name>.*.tmp` next to a version file means a
kill landed inside the write: delete it, then re-run.

**Abandoning a run.** Delete the journal file. The repos keep what the run had written:
`gu dev status`, `git log` and `git branch` show it, and you undo it with git (delete the
branch, revert the commit, delete the tag) as you would any other change.

**Rollback after a finished run.** Every change is an ordinary git object: revert the version
commit, `git tag -d` (and `git push --delete origin <tag>` if `ci` pushed it), or delete the
branch. A merged pull request is reverted with a new pull request.

## gu pins

`gu pins` audits the submodule pointers of the repo you are in (the nearest directory with
a `.gitmodules`). It needs Python but not pyyaml, and it is read-only, apart from a shallow
`git fetch` of one commit in a submodule for `--require-reachable`.

| Option | Fails when |
|---|---|
| `--report` (the default when no check is named) | never; prints each submodule's SHA, `git describe` and whether it is pinned or tracks a branch |
| `--require-reachable` | a recorded gitlink is not on the submodule's origin (an unreachable origin is a warning, not a failure) |
| `--require-pinned` | `.gitmodules` names a `branch` for a submodule |
| `--require-branch NAME` | a submodule tracks a branch other than `NAME`, or none |
| `--fetch-timeout SECONDS` | sets the reachability probe's timeout (default 30) |

Exit codes: 0 every requested check passed, 1 a check failed, 2 the repo could not be inspected.

## Moving from the earlier tool

`gu dev` and `gu pins` are an earlier private release tool by the same author, brought into
good-utils with its project-specific names removed. Its behaviour is unchanged except as
listed here. A product repo that used it changes nothing in `workspace.yaml`: every key and
default is the same.

| Before | Now |
|---|---|
| The tool's own command, installed from its checkout | `gu dev <command>` |
| `<old command> pins ...` | `gu pins ...` (`gu dev pins ...` still works) |
| `--dry-run` only before the command | before or after it |
| No command: a usage error, exit 2 | No command: the help, exit 0 |
| Interrupted `start-*`: re-run refused, "already exists" | re-run finishes it (journal above) |
| Interrupted `bump-version(s)`: re-run bumped again | re-run finishes the recorded bump |
| Interrupted `pr-merge`: re-run refused, "no open pull request" | re-run counts the merged ones as done |
| Missing pyyaml: a Python traceback | exit 2 with the install command, nothing changed |
| Help colored only when stdout is a terminal | also follows `GU_COLOR` (`always` or `never`), because `gu` pipes output on a terminal |
| A CI step that ran the old command or `python -m release_mgt` | install good-utils and run `gu dev ...` / `gu pins ...`, with Python 3.11+ and pyyaml |

## Tests

| Test | Covers |
|---|---|
| `tests/py` (pytest; `conftest` keeps the user's git config out) | `test_versions`, `test_naming`, `test_help`, `test_pins`, `test_workspace`: the workflow rules. `test_resume`: interrupted runs finish on a re-run, missing pyyaml changes nothing. `test_example_config`: the shipped example loads |
| `tests/test-gu-dev.sh` | `gu dev` and `gu pins` through `gu`: help, `--<verb>` spelling, `--dry-run` placement, the Python and pyyaml checks, a submodule audit |

Run `python3 -m pytest tests/py` and `./tests/test-gu-dev.sh` from the repo root, with Python 3.11+,
pyyaml and pytest. `scripts/check-gu-python.sh` runs both, after `ruff check` and `ruff format --check`
(settings in `ruff.toml`); CI runs it on ubuntu, and the release runs it on the releasing Mac.
