# Releases

[← README](../README.md)

A release of good-utils is **one annotated tag plus one GitHub release**, cut
by `./create_release.sh` from `main`. The script makes and pushes the tag; the
pushed tag starts [`release.yml`](#publishing-releaseyml), which creates the
GitHub release and opens the Homebrew tap's pull request. Cutting a release also opens one pull
request, `Release vX.Y.Z`, whose changes are the new section of
[`CHANGELOG.md`](../CHANGELOG.md) (the pull requests in this release, each with
its title, number, link, merge date and the description copied from the pull
request) and the version files below. The script waits until the required
checks have finished, merges that pull request, and tags the merge commit.

The version is written in three places, which must agree: the tag, `plugins/gu/VERSION`
and `version` in `plugins/gu/.claude-plugin/plugin.json`. The release pull request
writes the new version into the last two (`release.version_file` and
`release.version_json`), so they are the tag's version by construction, and
`claude plugin` users receive an update only when the plugin's `version` changes.
`gu` is the only plugin in this repository, so one version covers the skills, the
session skills and the `gu` command.

| I want to | Run |
|---|---|
| Cut a release | `./create_release.sh` (from `main`, clean, in sync) |
| See what it would do, change nothing | `./create_release.sh -n` |
| Print the settings as read | `./create_release.sh --list-config` |

Settings live in [`release.yaml`](../release.yaml). The repo (`OWNER/NAME`) and
the release branch are not in it: the repo is read from `origin`, and the branch
is `origin`'s default branch, so a fork releases to itself. Where `origin` is
not a github.com URL, set `RELEASE_REPO=OWNER/NAME` for the run, or `release.repo`
in `release.yaml` of that fork.

### Settings in `release.yaml`

| Key | Meaning |
|---|---|
| `release_dirs`, `release_schema`, `release_backend` | what is released, how a version is chosen, and which tools do it (below) |
| `release.workflow`, `ci_wait_seconds`, `ci_poll_seconds` | the CI workflow that gates a tag, and how long to wait for it |
| `release.ci_reuse_pr_run` | after the release pull request merges, accept that pull request's green run when the merge commit's tree matches the pull request head. Default false; this repo sets false |
| `release.draft`, `prerelease`, `notes_from` | how the GitHub release is created and where its notes come from |
| `release.version_file` | a file that holds the version and nothing else, rewritten in the release pull request |
| `release.version_json` | a JSON file with exactly one line that sets `"version"`; only that value changes |
| `release.version_json_extra` | a list of more JSON files of the same form, each rewritten and checked like `version_json`. Optional; leave it out and nothing else changes |
| `release.aside` | untracked local paths moved out of the worktree for the run |
| `release.guards` | scripts run before the tag as fast checks on the gates (each must exit 0) |
| `release.maintainers` | GitHub logins that [may release](#who-may-release). Optional; leave it out to restrict nobody |
| `release.macos_checks` | commands that must pass [on the releasing Mac](#macos-checks-on-the-releasing-mac). Optional; leave it out to run none |
| `release.repo` | `OWNER/NAME` when `origin` is not a github.com URL |
| `release.publish_workflow` | the file in `.github/workflows/` that [creates the GitHub release](#publishing-releaseyml). Without the key, `create_release.sh` creates it itself |
| `release.tap`, `release.tap_formula` | the Homebrew tap that workflow opens a pull request in, and the formula file there. No `tap`, no formula |
| `release.tap_commit_name`, `release.tap_commit_email` | who signs the formula commit; without both, GitHub uses the token owner |

Every path is relative to the top of the repo, and the reader refuses an
absolute path, a `..`, and anything inside `.git`, because the release moves
or rewrites what they name. The **gh backend cannot write version files** (it
commits `CHANGELOG.md` alone, through the API), so it refuses to run while
`version_file`, `version_json` or `version_json_extra` is set; use a git backend.

A version file at the new version already is left alone, which is what makes a
re-run safe. A file that is missing, or a JSON file with no `"version"` line or
more than one, stops the run before anything is created.

---

## Requirements

`create_release.sh` checks what it can before it changes anything, and tells
you which of these is missing. Each is needed on the machine that runs it:

| Requirement | Needed for | How it is checked |
|---|---|---|
| `git` that actually runs, or the [gh backend](#backends-which-tool-does-the-release) | every step | Preflight runs `git --version` on each path in `release_backend`, and again just before the merge and before the tag. `have git` is not enough: see below. With none running the release stops, unless you choose `--backend gh` |
| macOS, when `release.macos_checks` is set | the [macOS checks](#macos-checks-on-the-releasing-mac), and what they need: `zsh`, `jq`, Homebrew, the `claude` CLI, and Python 3.11+ with `pyyaml`, `pytest` and `ruff` | `scripts/macos-checks.sh` refuses on another system; a check fails when its tool is missing |
| A login in `release.maintainers`, when set | releasing at all | Preflight: `gh api user`. See [Who may release](#who-may-release) |
| `gh`, logged in | CI status, the pull request, the merge, the GitHub release | Preflight: `gh auth status`. Only `--tag-only --skip-ci` runs without it. Log in with `gh auth login` (the `/gu-gh-login` skill walks through it) |
| `shellcheck` | the lint gate | The gate refuses when it is missing. Install it (`brew install shellcheck`, `apt-get install shellcheck`), or `--skip-lint` on a machine that cannot have it |
| bash 3.2 or newer | the script and `lib/*.bash` | They avoid bash 4 features because `/bin/bash` on macOS is 3.2, so no newer bash is needed on a Mac |
| `awk`, `sed`, `grep`, `sort`, `tr`, `cut`, `head`, `tail`, `find`, `date`, `mktemp`, `mv`, `cp`, `sleep` | the gates, the notes and the changelog | The POSIX tools of macOS and Linux, used with options both have. Nothing else is installed for them |
| Network to GitHub | fetching, the push, `gh` | The worktree gate fails with "cannot fetch from origin" |
| This repo's layout | the gates and the notes | `release.yaml`, `bin/env-scan`, `scripts/shell-files.sh`, `lib/` and `plugins/gu/libexec/release-notes.bash`. `plugins/gu/bin/gu` is optional: without it the README check is skipped with a warning |

**`git` is the only one of these that can be an Xcode stub.** On macOS
`/usr/bin/git` is not git; it hands over to the git inside Xcode or the Command
Line Tools. After the App Store updates Xcode, that git refuses to run, with
exit status 69, until its new license is accepted. `gh`, `shellcheck` and the
standard tools are plain programs and do not do this. A script that only asks
whether `git` is on `PATH` is fooled, because the stub is there. So the
preflight runs `git --version`, with stdin closed so the license prompt cannot
wait for an answer, and stops with git's own message if it fails. Two fixes:

```bash
sudo xcodebuild -license accept     # accept the new license
brew install git                    # or use Homebrew's git, which Xcode does not own
```

The same check runs again just before the merge. CI can take half an hour, an
Xcode update can land in that time, and the merge is the first step that
cannot be taken back. If the check fails there, the pull request is open and
unmerged, and the message says so.

---

## Cutting a release

```bash
./create_release.sh -n
```

That runs every gate and prints the version it would cut, the changelog, the
notes, and the exact `git`, `gh pr` and `gh release create` commands. It writes
the notes under `.git` and does not commit, push, or open the pull request
(see [Where the state lives](#where-the-state-lives)). Then:

```bash
./create_release.sh
```

It asks before the pull request, before the merge, before the tag and before the
tag push. Each answer defaults to carrying on except the tag push. **The tag
push publishes**: it starts `release.yml`, and the script says where that run is
and stops. Without `release.publish_workflow` there is one more question, before
the GitHub release, which the script then creates itself.

The pull requests in this release are the ones named with `--pr 12, 34`
(spaces and `#` are fine). With no `--pr`, the set is every pull request merged
after the newest merged pull request titled `Release vX.Y.Z`. That pull request
is not included. When the repo has never had one, the set is what it used to
be: pull requests merged since the last tag, or all of them when there is no
tag. The version they imply follows [the version rule](#the-version-rule).
Override the version with `--version v0.4.0`, whose major must still be
`release_schema.X`.

### The version rule

The major version is set by hand, in [`release.yaml`](../release.yaml). No pull
request can change it, whatever its title says. Pull requests choose only the
other two numbers.

```yaml
release_dirs: "."
release_schema:
  tag_prefix: v
  X: 0       # Major: manual
  Y: auto    # Minor: new features
  Z: auto    # Patch: fixes and everything else
```

| Part | Chosen by | Rule |
|---|---|---|
| `X`, the major | You, in `release.yaml` or with `--major=N` | Must equal the last tag's major, or be one higher. Raise it and the next release is `X.0.0` |
| `Y`, the minor | The pull requests | +1, and Z resets to 0, when any pull request in the release is a feature: a title starting `feat`, `add`, `new` or `introduce`, or a `feature` or `enhancement` label |
| `Z`, the patch | The pull requests | +1 for anything else: fixes, docs, chores, and a breaking change that is not a feature |

From `v0.2.0`:

| The release holds | Next version |
|---|---|
| only fix pull requests | `v0.2.1` |
| fixes plus one `feat` | `v0.3.0` |
| a lone breaking `fix!:` | `v0.2.1`, listed under **Breaking**, with a warning |
| `X` changed to 1 | `v1.0.0` |

- **A breaking title or label** (`type!:`, `BREAKING`, a `breaking` label) still
  lists the pull request under **Breaking** in the notes and the changelog. It
  does not bump the major. If the breaking change is not also a feature, it
  releases as a patch and the script **warns**, because the version then gives
  consumers no signal for it.
- **`Y` and `Z`** document the rule. `auto` is the only value; anything else is
  refused.
- **No tag yet:** the first release is `0.1.0` when `X` is 0, and `X.0.0` when
  `X` is 1 or more. There is no `first_version`.
- **`--version`** is checked against `X`: a version with another major is
  refused. Raise `X`, or pass the three flags below.
- **Flags.** `--major=N --minor=auto --patch=auto` state the schema for one
  run and win over the file. All three are required together; `N` follows the
  rule for `X`. Without a schema in the file this is how to release once.
- **Missing schema.** With `X`, `Y` and `Z` missing from `release.yaml` and no
  flags, the release stops before any gate, prints the lines to add, and edits
  nothing. `gu release` does the same in any repo: it prints that no version can
  be suggested, and shows the block.
- **`release_dirs`** is required and is `"."`, the whole repo. Anything else is
  refused with "sub-directory releases are not implemented yet". See
  [Future](#future-releases-of-part-of-a-repo-not-built).
- **`tag_prefix`** lives in `release_schema`. A top-level `tag_prefix` (the old
  layout) is refused with "moved to `release_schema.tag_prefix`", never
  ignored: a prefix read from nowhere would tag under the wrong name. A
  leftover `first_version` is ignored, with a warning.
- **Naming.** Keys in `release.yaml` are `lower_snake_case`, except `X`, `Y` and
  `Z`, which are uppercase on purpose.

`CHANGELOG.md` gets one section per release. Under Features (and under
Breaking, Fixes and Other) each pull request is one line — title, `#number`,
link, merge date — and the description under it, copied from the pull
request's `What this changes`, `Summary`, `The feature` or `The bug` section.
With `release.changelog_descriptions: false` the description is left out and
each pull request stays one line; this repo sets that. Left out, the key is
`true`, and any other value is refused.
The tag message is the grouped notes. The GitHub release body is the release's
section of `CHANGELOG.md` when `release.yml` publishes it, and the grouped notes
when `create_release.sh` does; so `--notes-file` changes only the tag message
here.

`-y` answers the pull request, the merge, the tag and the GitHub release with
yes. The tag push still stops unless `--allow-push` is given too. After the
pull request is open the script polls until every required check has finished.
A check that is still running does not hit a timeout. A failed check leaves
the pull request open; a re-run waits on that same pull request instead of
opening another.

The required checks are the ones the repository's rulesets require on the
default branch, read from GitHub each time the script starts to wait
(`gh api repos/<slug>/rules/branches/<default>`). If GitHub cannot be asked,
the script stops and leaves the pull request open. If no ruleset requires a
check, it waits for every check the pull request reports, and at least one;
`SKIPPED` and `NEUTRAL` pass. Classic branch protection is not read, so a
repository that uses only that gets the same wait for every reported check.

### The gates, and why each is there

They all run before anything is created. The worktree gate goes first and stops
the run on its own — everything after it is about a specific commit, and there
is no commit to speak of until the tree is clean and in sync. The rest collect
their findings and the script reports them together, so one run tells you
everything else that is wrong.

| Gate | What it requires | Why |
|---|---|---|
| worktree | On `main`, clean, no operation in progress, exactly `origin/main` | A tag must name a commit everyone else can fetch. The script never stashes your changes |
| scan | `bin/env-scan` clean | This repo is public. **There is no flag that skips this one** |
| lint | `bash -n` and `shellcheck --severity=error` over `scripts/shell-files.sh` | Cheap, and it catches a break in the working tree that a CI run from an hour ago never saw |
| gate guards | the scripts under `release.guards` (none by default) | The guards on the two gates above: without them a lint gate can go green while checking nothing |
| ci | A completed, successful run of `release.workflow` for **the exact commit being tagged** — any of its runs, where it has several. A run that is queued or still going is **waited out**, for up to `release.ci_wait_seconds` (30 minutes). With `release.ci_reuse_pr_run` true, the merge commit may instead take the release pull request's green run when the two trees are identical | CI is the test gate for Linux, and a CI verdict binds the commit; a local run only binds your working tree |
| macos | Every command in `release.macos_checks` passes on this machine, which must be a Mac. Runs last, and only when the gates above passed. Off when there is no list | CI does not run on macOS, so this is the only macOS test a release gets. **There is no flag that skips it** |
| readme | `gu readme` over `<last tag>..origin/main` | The README rule in `plugins/gu/libexec/CONVENTIONS.md`. **Advisory**: it reports and asks, and a docs heuristic can never block a release |

Untracked paths listed under `release.aside` are the exception. They are local
installs that are not part of the commit being tagged (an agent skill folder and
its lock file, say), so the script moves them aside for the worktree gate and puts
them back before the release pull request. It also puts them back if the run
stops earlier. Any other change still has to be committed or set aside by you.
This repo's `release.yaml` lists none: add yours to a local copy of the list
only if you keep such paths in your checkout.

`--local-tests` adds the whole of `tests/` to the guards. It is off by default
because CI already ran it on Linux for this commit, and `release.macos_checks`
runs it on this Mac.

Every test the gate starts, guards included, runs without `RELEASE_CONF`: the
release tests build their own config, and must not read the one being released.

Each escape hatch names what it skips — `--skip-ci`, `--skip-lint`,
`--skip-readme` — so there is no blanket `--force`. `--skip-ci` prints the SHA
that is going out ungated.

### Waiting for CI

CI is the one gate you cannot fix, only outlast: this repo's runs take about
a few minutes, and a run can also sit in a runner queue. So the `ci`
gate **waits**, by default, for `release.ci_wait_seconds` (30 minutes), asking
GitHub every `release.ci_poll_seconds` and printing a line a minute so a long
wait never looks hung. Cutting a release a minute after a merge now works: the
local gates run once, and the script holds until the verdict arrives.

**The wait is not a skip.** It waits only while a run is *unfinished*. A red
run, and a commit CI has never seen, are refused on the first look, as they
always were — time cannot change either answer. `--skip-ci` remains the only
way past the gate, and it still prints the SHA going out ungated.

### macOS checks on the releasing Mac

CI runs on Linux only: pull requests and pushes to `main` never use a macOS
runner. **The tradeoff: a change that breaks only macOS can be merged and reach
`main`. It is caught before a release, by the person releasing, and not before.**

A maintainer's Mac runs those checks. Set a new one up, then prove it works
without releasing anything:

```bash
brew install shellcheck zsh jq
```

```bash
python3 -m pip install "pyyaml>=6,<7" "pytest>=8" "ruff>=0.6"
```

```bash
scripts/macos-checks.sh
```

The `claude` CLI must be on `PATH` as well; CI pins its version in
`.github/workflows/ci.yml`.

| | |
|---|---|
| What runs | `release.macos_checks` in [`release.yaml`](../release.yaml), one `SCRIPT [ARG...]` per line. `--list` prints it |
| What it changes | The formula test installs into this machine's Homebrew and uninstalls again. With `--allow-upgrades`, as this repo lists it, Homebrew may upgrade `git`, `gh` or their dependencies, and that is **not** undone |
| How it fails | Every check runs, then the failures are named. Nothing has been created at that point |
| How it recovers | Fix and re-run. A check that passed is not run again for the same tree. `--fresh` runs everything |
| State | `.git/gu-release/macos-passed` and one `macos-<n>.log` per check. Delete them to start over |
| The merge commit | The tag goes on the release pull request's merge commit. The pass carries over when only `CHANGELOG.md` and the version files differ; anything else is tested again before the tag |
| Dry run | `-n` lists the checks and runs none |

### Who may release

`release.maintainers` is the release group: GitHub logins, today only
`amit-varde`. Add a login there to add a maintainer. It is enforced in three
places, and only the last one cannot be edited away by someone with write access:

| Where | Refuses | Limit |
|---|---|---|
| `create_release.sh` | a login not in the list, dry runs included, and a login `gh` cannot tell | a local copy of the script can be edited |
| `release.yml` (`publish-release.sh check`) | publishing a tag pushed by anyone else | reads the list from the tagged commit; the tag itself still exists |
| [`gh/release_tag_rules.yaml`](../gh/release_tag_rules.yaml), once applied | creating a `v*` tag at all | on a user-owned repository only the owner can be let through |

A GitHub team would be the better group, and teams exist only in organizations.
To get one, move the repository to an organization, create a team with the same
logins, and name it as the ruleset's bypass actor; the ruleset file says how.

### More than one run for the commit

A commit can carry several runs of one workflow: a re-run, or a
`workflow_dispatch` fired on top of the run the push made. The gate asks
whether **this commit** passed, so among its runs it prefers, in order:

1. a **green** one — it answers the question whatever landed afterwards: same
   commit, same tree, and the suite already said yes
2. one **still going** — worth waiting for
3. a **red** one

So a cancelled dispatch after a green push run no longer refuses a commit the
suite has passed. Nothing is hidden: when a commit has more than one run, the
gate prints every one of them, newest first, above its verdict.

### The release pull request run, when the trees match

The tag is cut from the merge commit, which is a new commit, so CI on `main`
starts again after the merge. When `release.ci_reuse_pr_run` is true, the gate
accepts the release pull request's green run of `release.workflow` if the merge
commit's tree is the same as the pull request head's tree: the files being
tagged are the files that run already passed. It prints that run's URL and
records it in the release log. A different tree, a red pull request run, or
the key left false still waits for the run on the default branch.

| You want | Pass |
|---|---|
| a longer or shorter wait, once | `--wait-ci=SECONDS` |
| the configured wait, where the repo has set the budget to 0 | `--wait-ci` |
| no wait: refuse at once while CI is going | `--no-wait-ci` |
| no wait, for every run in this repo | `release.ci_wait_seconds: 0` |

`./create_release.sh --list-gates` prints the budget this invocation will use.
`--wait-ci` together with `--skip-ci` is bad usage (exit 2): one waits for the
verdict, the other does not ask for it.

The wait applies to `-n/--dry-run` too — the gate only reads — and to `-y`,
with no tty, and in CI. **If you wrap this script in a job with a timeout of
its own, that job can now block for up to the budget before the same exit 1 it
used to give in seconds.** Pass `--no-wait-ci`, or set the budget to 0.

### Unattended runs

`-y` answers every prompt with its default **except the push**, which stops and
prints the command to resume with. That is deliberate: a pushed tag is public, so it is never moved or deleted afterwards, and a run with
nobody watching has to say so explicitly:

```bash
./create_release.sh -y --allow-push
```

---

## The release tarball

After the tag is pushed, and before the GitHub release, the script builds a
tarball of the tag into `dist/` in the repo root. `<name>` below is the
[package manifest](#the-package-manifest)'s name (`gu` here), or the repository's
name when there is no manifest:

| File | What it is |
|---|---|
| `dist/<name>-<version>.tar.gz` | the manifest's files, or every file of the tag, under the top folder `<name>-<version>/` (for v0.3.0 of this repo: `gu-0.3.0/`) |
| `dist/<name>-<version>.tar.gz.sha256` | `<hash>  <file name>`; verify with `cd dist && shasum -a 256 -c gu-0.3.0.tar.gz.sha256` (or `sha256sum -c`) |

- **Built from the tag, not the working tree**: `git archive <tag> | gzip -n`.
  `gzip -n` leaves the file name and the clock out of the gzip header, and
  `git archive` stamps each entry with the tag's commit time, so the same tag
  always gives the same bytes. Rebuilding is safe and changes nothing.
- **A local copy.** The tarball users download is built again by `release.yml`,
  from the same tag and manifest. The one in `dist/` is for you to check.
- **Requires `shasum -a 256` or `sha256sum`**, whichever exists (macOS ships
  the first, GNU coreutils the second). Preflight refuses to start without one:
  the build runs after the tag is public, which is too late to find out.
- **`--tag-only` still builds it.** That flag skips only the GitHub release. It
  is refused with `release.publish_workflow`, because every pushed tag is then
  released.
- **`dist/` is derived data.** It is in `.gitignore`, so building into it does
  not dirty the tree that the next release's worktree gate inspects
  (`tests/test-create-release.sh` checks the ignore rule). Delete it any time.
  The rule is `dist/`, which matches a directory only: a plain file named `dist`
  shows up as untracked, and the worktree gate refuses it.
- **`--dry-run`** prints the `git archive` and checksum commands and writes
  nothing.
- **No partial files.** Each file is written under a hidden temporary name and
  moved into place, the tarball before its checksum, so a checksum file always
  has its tarball. A run killed mid-build leaves hidden `.tmp` files in `dist/`;
  the next build of the same name removes them.
- **If it fails** (disk full, `dist` is a file, no checksum tool) the tag is
  already pushed and nothing is lost. Re-run `./create_release.sh --version
  <tag>`: it builds the tarball (and, without `release.publish_workflow`, then
  creates the GitHub release). A release that is already finished is not
  rebuilt; make the pair by hand from the repo root. With a package manifest:

```bash
scripts/build-tarball.sh --ref v0.3.0
```

  Without one:

```bash
git archive --format=tar --prefix=good-utils-0.3.0/ v0.3.0 | gzip -n > dist/good-utils-0.3.0.tar.gz
cd dist && shasum -a 256 good-utils-0.3.0.tar.gz > good-utils-0.3.0.tar.gz.sha256
```

### The package manifest

`release.tarball_manifest` in [`release.yaml`](../release.yaml) names a file
list, here [`packaging/manifest-cli.yaml`](../packaging/manifest-cli.yaml):

```yaml
name: gu
files:
  - LICENSE
  - bin/env-scan
  - lib/common.bash
```

- **Name.** The tarball is `dist/<name>-<version>.tar.gz` with the top folder
  `<name>-<version>/`. Here that is `gu-0.3.0.tar.gz`, not `good-utils-...`.
- **Files.** One tracked file per line. A directory, a pattern, a path out of
  the repo, a missing file, a duplicate or an unknown key stops the run.
- **Read from the tag**, so the same tag gives the same files and bytes
  whatever the checkout holds now. A dry run has no tag and reads `HEAD`.
- **Checked before anything is created.** The preflight reads the manifest at
  `HEAD`, so a bad one is found before the release pull request, not after the
  tag is public.
- **Not under `--backend gh`.** GitHub's tarball endpoint has no path filter, so
  the preflight refuses that pair.
- **Without the key** the tarball is the whole tag, named after the repository.

`scripts/build-tarball.sh [--ref TAG] [--out DIR]` builds the same pair with no
release: it reads `release.yaml`, the manifest and `release.version_file` from
that commit, and calls the same function. CI builds it on Ubuntu in the
`cli package` job, and the macOS checks build it on the releasing Mac; each unpacks it and runs
every tool (`tests/test-cli-package.sh`). `tests/test-cli-manifest.sh` fails
when a new tool, command or template is not listed, or when a listed script
needs a file that is not.

### What the installer expects of a release

[`install.sh`](../install.sh) ([docs/install.md](install.md)) downloads these four assets, so a GitHub
release it can install from must have all of them. `release.yml` attaches them.

| Asset | Content |
|---|---|
| `gu-<version>.tar.gz` | the tarball above |
| `gu-<version>.tar.gz.sha256` | its checksum file |
| `VERSION` | the version alone, as in `plugins/gu/VERSION`: how the installer learns what "latest" is |
| `install.sh` | the installer at the tagged commit |

### The Homebrew formula

[`packaging/homebrew/gu.rb.tmpl`](../packaging/homebrew/gu.rb.tmpl) is the
formula of `gu`. It installs the whole tarball into the formula's `libexec` and
links `gu` and every `bin/` tool into Homebrew's `bin`; `tools/` and `gh/` are
installed and not linked. It depends on `git` and `gh`.

| I want to | Run |
|---|---|
| Fill in the URL and checksum | `scripts/render-formula.sh --url URL --sha256 HASH` |
| Test the formula from a commit, with no release | `scripts/test-formula.sh [--ref REF]` |

`scripts/test-formula.sh` installs into this machine's Homebrew and uninstalls
again; `--help` says what it changes and how it recovers from a killed run. CI's
`homebrew formula` job runs it on Ubuntu, and the macOS checks run it on the releasing Mac.

The published copy is `Formula/gu.rb` in
[amit-varde/homebrew-tap](https://github.com/amit-varde/homebrew-tap), and no
copy exists before the first release. Change the template, not that copy.
`release.yml` opens the pull request that puts it there.

### How it is built

The build is `lib/release-tarball.bash`. The archive command is one function
there (`release_tarball_archive`), which asks the chosen backend: the git
backends run `git archive`; the `gh` backend, which has no git, downloads
`gh api repos/<slug>/tarball/<tag>` (whole repo only) and repacks it under the
same top folder. Both keep the temporary names, checksum and moves. The function takes a path
list: the manifest's files, or `.` for the whole tag.

---

## Publishing: release.yml

[`.github/workflows/release.yml`](../.github/workflows/release.yml) runs on every
pushed `v*` tag. It is the only thing that creates the GitHub release. Its three
jobs each run one command of
[`scripts/publish-release.sh`](../scripts/publish-release.sh):

| Job | What it does | Token and permission |
|---|---|---|
| `check` | The person who pushed the tag is in `release.maintainers`; the tag is `vX.Y.Z`, names the checked-out commit and is on the default branch; `release.version_file`, `release.version_json` and every `release.version_json_extra` file hold `X.Y.Z`; `CHANGELOG.md` has a `## vX.Y.Z` section; `release.workflow` is green for the commit. With `release.ci_reuse_pr_run` true, a merge commit whose tree matches the release pull request head may take that pull request's green run. A run still going is waited for, up to `release.ci_wait_seconds` | the workflow's token, read only |
| `release` | Builds the tarball, creates a **draft** release with the changelog section as its notes, attaches the four assets and publishes it. `release.draft` leaves it a draft; `release.prerelease` marks it | the workflow's token, `contents: write` |
| `formula` | Downloads the published tarball, renders the formula with its checksum and opens the pull request `gu X.Y.Z` in `release.tap`, from the branch `gu-X.Y.Z`. **It never writes to the tap's `main`**: you merge the pull request. A draft or a prerelease gets none | `TAP_TOKEN`, a repository secret, in this step only |

`TAP_TOKEN` needs write access to contents and pull requests in the tap, and
nothing else. When it expires, the `formula` job fails; the release is already
published. Set a new one and re-run the job.

`create_release.sh` returns as soon as the tag is pushed. To follow the run:

```bash
gh run list --workflow release.yml
```

```bash
gh run watch RUN_ID
```

### When it fails

Fix the cause the job names, then use **Re-run failed jobs** (or
`gh run rerun RUN_ID --failed`). Every job looks at what is there before it
writes, so it can be re-run after stopping anywhere.
`tests/test-publish-release.sh` fails each call of `gh` in turn to check that.

| Failure | What is left | What to do |
|---|---|---|
| The tag does not match the version files or the changelog, or is not on `main` | nothing published | `git push --delete origin vX.Y.Z` and `git tag -d vX.Y.Z`, fix it through a pull request, release again |
| CI red or cancelled for the commit | nothing published | `gh run rerun` the CI run the message names, then re-run the failed job. CI for a commit on `main` is cancelled when it is still queued and a newer push queues behind it |
| CI not finished in time | nothing published | re-run once it is green |
| The tarball, the release or an upload fails | at most a draft nobody sees | re-run: the draft is completed and published |
| A published release lacks an asset | the release as it was | re-run: only what is missing is added. **A published asset is never replaced**, because a formula or a user may hold its checksum |
| `.sha256` does not match the tarball | the release as it was | delete the `.sha256` asset on GitHub, re-run |
| Two releases for one tag | nothing changed | delete all but one on GitHub, re-run |
| The formula job fails (token, tap) | a published release, no tap pull request; the run shows red | fix the token, re-run the job |
| The pull request was closed | a branch in the tap | re-run the job: the branch starts again from `main` |

The workflow that runs is the one in the tagged commit. A fault in the workflow
or its script cannot be fixed for a tag that exists: finish by hand, or release
the next patch version with the fix in it.

A release is rolled back by deleting the GitHub release and the tag, and the
formula by reverting its pull request in the tap.

---

## Backends: which tool does the release

A release is done by one of three **backends**, chosen from `release_backend`
in [`release.yaml`](../release.yaml):

| Backend | What it uses | Checks it runs | When it is used |
|---|---|---|---|
| `git_homebrew` | Homebrew's `git`, which Xcode does not own | all of them | first choice |
| `git_local` | the `git` that came with the system | all of them | when the one above cannot run |
| `gh` | GitHub's API through `gh`; no `git` at all | fewer: see below | only when you say yes, and only when no git runs |

`release_backend.order` lists them in the order they are tried, and one list of
absolute paths per backend says where to look for its program; the first path
whose program exits 0 for `--version` is the one used. Nothing is searched for
on `PATH`, so the program that ran is the program that was named.
`./create_release.sh --list-backends` prints the order and what each path
answered (`runs`, `not found`, or `exit 69: Agreeing to the Xcode license...`)
without starting anything. A `release.yaml` with no `release_backend` block
behaves as it did before backends existed: the `git` and `gh` on `PATH`.

`--backend NAME` uses that backend and no other, whatever the order says. If it
cannot run, the release stops.

### When it falls back, and when it does not

A backend **cannot run** when its program is missing or will not start. A
backend that **runs and refuses** is a different thing, and never falls back.

| What happened | What the release does |
|---|---|
| The first backend's git runs | uses it |
| It cannot run (exit 69, not found) | tries the next git backend; `gh` is not tried silently, see the next rows |
| No git runs, gh is next | prints what gh skips and asks `Release with the gh backend and skip those checks?`. The default is **No** |
| The same, with `-y` | `-y` does not accept skipped checks: it answers No and says so. No git runs, so the release stops |
| `--backend gh` | the explicit yes. It prints what is skipped and carries on |
| git stops running mid-release | the program is run again **before the merge and before the tag**. If it stopped, the next backend that can run takes over from the state on GitHub and origin, and the message names both |
| A tool runs but refuses (a rejected push, a failed hook, a 422 from the API) | stops. No other backend is tried to get round a refusal: the cause is in the message, and a different tool would hide it |
| `--backend NAME` and that one cannot run | stops, naming the paths it tried |
| Nothing can run, or no `gh` program is found | stops and lists **every path tried** with its error, then the two ways out (`brew install git`, `--backend gh`) |

All backends keep their state in the same place, `.git/gu-release/` (in the common git directory, so every worktree shares it)
(see below), so one backend can finish a release another one started. The
recovery table applies to all of them.

### What the gh backend gives up

It makes the release branch, the changelog commit, the annotated tag and its
ref with `gh api`, and merges with `gh pr merge`; it never touches your
checkout, and its `git` refuses to run (exit 97), so a path that still calls
git fails loudly instead of using Xcode's. It is the way to finish a release
when no git can run. It costs these checks, and **each one is printed** when
the backend is offered and again when it runs:

| Check | git backends | gh backend |
|---|---|---|
| Worktree gate (clean, on the default branch, in sync) | runs on your checkout | **skipped**: the release is cut from origin's default branch as GitHub reports it, not from a clean local tree |
| Secret scan (`bin/env-scan`) | on the checkout | on a **downloaded copy** of the commit, and on the new `CHANGELOG.md` **before it is uploaded**, so a refused scan leaves nothing on GitHub |
| Lint (`bash -n`, `shellcheck`) | on the checkout | on the downloaded copy |
| Gate guards (`release.guards`) | run | **skipped**: they need a checkout. CI ran the suite on this commit and the `ci` gate still requires it |
| macOS checks (`release.macos_checks`) | run on the checkout | **refused**: they need a checkout, and they are never skipped. With the list set, release with a git backend |
| README check (`gu readme`) | runs | **skipped** |
| Commit identity | the local pre-commit scan | the changelog commit is made by GitHub, so it is read back and checked against `identities.yaml` with `bin/env-scan-commits`. A wrong identity stops the release before the pull request. If it **cannot be read back, the release goes on and says `commit identity NOT verified`**: CI's identity check still runs at the merge, and nothing here can prove what identity GitHub assigns to a commit made through the API |
| Tarball (`dist/`) | `git archive` of the tag: same bytes on every machine | GitHub's tarball of the tag, repacked under the same top folder: **the same files, not the same bytes** as the git build (no directory entries, this machine's owner ids), and whole repo only. The checksum file describes the file that was built |
| Typed `yes` before the tag goes public | yes | yes, unchanged: the tag object is made first and the ref that publishes it only after the answer |

The offer cannot be answered by a script: with no terminal it takes its
default, No.

---

## Where the state lives

Everything is in git and on GitHub. There is no state file to corrupt, and
nothing to clean up after a failure.

The generated notes, at `.git/gu-release/notes-<tag>.md`, are
inside `.git` on purpose. They cannot be committed by accident, the scan can
never see them, and a re-run after a half-finished release finds the same notes
instead of asking GitHub again. `pr-num-<tag>` in that same directory is the
number of the release pull request this machine opened. The gh backend adds `tag-obj-<tag>`, the annotated tag object it made and has not yet published; every backend reads and writes the same files, which is how one finishes another's release. An open pull request,
or a merged one that was never tagged, is resumed from that file: a re-run
does not open a second pull request.

So if that file is gone, or the tag was pushed from another machine, a plain
re-run will not pick the release up. Name it and it will:

```bash
./create_release.sh --version v0.1.0
```

That rebuilds the notes over what the tag describes and creates only the
release; it never re-tags.

## Failure and recovery

A re-run is idempotent: it works out which steps already happened and offers to
finish only the rest.

| Phase | How it fails | What it leaves behind | How to recover |
|---|---|---|---|
| Preflight | Missing `git`/`gh`, no backend that can run (the Xcode stub exits 69; every path tried is listed), unreadable config; a bad flag exits 2 | nothing | fix it, run again. For the stub: `sudo xcodebuild -license accept` or `brew install git` |
| Backend | git stops running between steps | the pull request open (before the merge) or merged and untagged (after) | automatic: the next backend that can run takes over, and the message names both. If none can: fix git, or `--backend gh`, and run again |
| Backend | The gh backend is refused a call by GitHub (HTTP 422) | what was made so far: at worst the release branch, never a tag ref | fix the cause named in the message and run again; the branch is reused |
| Resume check | Refuses an inconsistent tag/release state | nothing | follow the one-line fix it prints |
| Worktree | Wrong branch, dirty, untracked files, operation in progress, out of sync | a `git fetch` ran; nothing else | commit or set aside your changes, `gu update`, run again |
| Scan | Any finding | nothing | remove it, or mark a false positive with an `env-scan:ignore` comment, commit, let CI run |
| Lint | A parse or shellcheck error, each file named | nothing | fix it. `--skip-lint` is honest only on a machine without `shellcheck` |
| Gate guards | A guard failed | each test cleans up its own temp dir | fix it |
| CI | No run for this commit, or no green one among its runs | nothing | fix CI, or push the commit. Neither is waited out: the run URL and a `gh run view --log-failed` are in the message |
| CI | Still running when the budget ran out | nothing | run it again when CI is green — the message carries `gh run watch`. Or raise `release.ci_wait_seconds` / pass `--wait-ci=SECONDS` |
| CI | You pressed Ctrl-C during the wait | nothing | run it again. The wait happens before anything is created, so an interrupted wait leaves no tag, no notes and nothing on GitHub |
| CI | A run exists but the list has not caught up | nothing | nothing: it is waited out like any unfinished run. `gh run list` is served from an index that lags a just-finished run by a minute or two, so the gate asks the commit's check suites, and an unfinished suite means CI is under way. With `--no-wait-ci` it refuses instead — and `--skip-ci` is the wrong answer here either way: the tests did run |
| README | Never fails | nothing | answer `n` and fix the docs, or `y` to carry on |
| Config | `release.yaml` in the old layout (a top-level `tag_prefix`, no `release_dirs`), `release_dirs` other than `"."`, or no `release_schema` `X`, `Y`, `Z` and no `--major --minor --patch` | nothing, and `release.yaml` is not edited | add the lines it prints, or pass the three flags for one run |
| Who | A login not in `release.maintainers`, or one `gh` cannot tell | nothing | a maintainer releases, or add the login in a reviewed pull request |
| macOS | A check in `release.macos_checks` failed, or this is not a Mac | nothing; or, at the merge commit, a merged release pull request and no tag | fix it and run again; what passed for the same tree is not repeated |
| Version | A malformed `--version`, one with a major other than `release_schema.X`, one that is not newer than the last release, or an `X` that is not the last tag's major or one higher | nothing | pass a different `--version`, or fix `X` in `release.yaml` |
| Notes | Empty notes, or you declined them | the notes file | edit it, re-run with `--notes-file <path>` |
| Pull request | You declined, or `gh pr create` failed | a local `release/vX.Y.Z` branch, maybe pushed | run again. If the branch is already pushed it opens the pull request and does not commit a second changelog |
| Checks | A required check failed, or you stopped the wait | the pull request stays open | fix the check, or just run again. It waits on that same pull request. The wait has no timeout while a check is still running |
| Merge | `git` stopped running while the checks were waited out, `gh pr merge` failed, or you declined | the pull request stays open and unmerged | fix git if the message says so, run again, and it merges, then tags |
| After the merge | `git checkout`, `git fetch` or the fast-forward failed, or `origin/main` did not move | **the pull request is merged**, nothing is tagged, the checkout is on `release/vX.Y.Z` | fix what the message names, then `./create_release.sh --version vX.Y.Z`. It goes back to `main` and fast-forwards it itself (a dirty tree is refused first, and nothing is switched), runs the gates and tags the merge commit. It does not open or merge another pull request |
| Tag | `git tag` failed, or you declined | the pull request is already merged; a local tag if `git tag` succeeded | `git tag -d <tag>` drops a local tag. The changelog on the default branch stays; the next step is still the tag |
| **Push** | You declined, or `-y` without `--allow-push` | the local tag. The release pull request is already merged, so the default branch moved | run again and it resumes **at the tag push**. To abandon the tag: `git tag -d <tag>` |
| Tarball manifest | `release.tarball_manifest` is not a path inside the repo, the file is missing or unreadable at `HEAD`, it lists something that is not a file, or the backend is `gh` | nothing | fix the manifest and commit it, use a git backend, or remove the key |
| Tarball | `dist/` cannot be written, the archive failed, or no `shasum`/`sha256sum` (checked in preflight, so before anything is created) | the tag is on origin; no partial file under the final name in `dist/` (hidden `.tmp` files only after a kill) | run again and it builds the tarball, then creates the release. Or by hand, the commands in [The release tarball](#the-release-tarball) |
| Release | `gh release create` failed (no `release.publish_workflow`) | the tag is on origin, no release | run again and it creates **only the release**. The exact `gh` command is in the message. If the notes file is gone, say `--version <tag>` |
| Publishing | The `release.yml` run for the tag failed | the tag is on origin; see [Publishing](#publishing-releaseyml) | a re-run of `create_release.sh` exits 1 with the run's URL and the `gh run rerun` command |
| Done | – | the tag is published and `release.yml` publishes the release; `dist/` holds the tarball and checksum, one line in the release log (`.git/gu-release/release.log`, or `$RELEASE_LOG`) | a mistake after this point is fixed with the **next patch release** |

Two things the script will never do, whatever you pass it:

- **Move or delete a tag that is on origin.** Anyone who installed it would get a
  different release under the same name. If the local and the remote tag
  disagree it stops and prints the one safe local fix.
- **Force anything.** No `--force`, `--admin`, `--no-verify`, `reset --hard`,
  `tag -f` or `push -f`. `tests/test-create-release.sh` greps for them.

---

## Future: releases of part of a repo (not built)

None of this exists. It is recorded so the names in `release.yaml` are chosen
with it in mind: that is why `release_dirs` is required today even though `"."`
is its only value.

Extra release files, run as `./create_release.sh release_2.yaml`, each
releasing its own directories:

- File names are `release.yaml` (the default) or `release_<name>.yaml`, in the
  repo root.
- Other files hold only `release_dirs` (or `release_files`) and
  `release_schema`; everything else comes from `release.yaml`.
- `release_dirs` becomes a list (`./scripts`, `./bin`), never combined with
  `.`, with no entry inside another. Every other file must hold either
  `release_dirs` or `release_files` (an explicit file list, such as the files
  of `create_release.sh` taken as a stand-alone package), so a forgotten key
  cannot release the whole repo.
- Every file needs its own `tag_prefix`, and no other file may reuse a prefix;
  the default file keeps `v`. A fork is still free to use `release-`.
- A pull request counts only if it changed a file under that release's
  directories.
- **Hazard.** Today's last-tag lookup (`git describe`, in `create_release.sh`)
  returns the newest tag of any prefix. It must become per-prefix first.
- Suggested outputs: `CHANGELOG_<name>.md`, and `.git/gu-release/<name>/` for
  state.

---

## Notes on the names

`create_release.sh` is the one underscore-named script outside `tools/`;
everything else in `bin/`, `scripts/`, `tests/` and the repo root is
hyphen-cased. It is spelled that way on purpose, to match the release script in
the author's other repos, so please do not "fix" it: the name is documented
here and in `README.md`.
