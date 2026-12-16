# Installing the command line with install.sh

[← README](../README.md)

`install.sh` puts `gu` and the tools in `bin/` on Linux, or on a Mac without Homebrew. The skills are
not part of it; they come with the Claude Code plugin.

**No release is published yet**, so the URLs below work once the first one is.

```bash
curl -fsSL https://github.com/amit-varde/good-utils/releases/latest/download/install.sh | bash
```

Options go after `bash -s --`:

```bash
curl -fsSL https://github.com/amit-varde/good-utils/releases/latest/download/install.sh | bash -s -- --version 0.1.0
```

| Option | What it does |
|---|---|
| `--version X` | install that release, or go back to it (default: the latest) |
| `--prefix DIR` | install under `DIR/share/gu` and link into `DIR/bin` (default: `~/.local`) |
| `--uninstall` | remove the links and folders the installer created; give the same `--prefix` |

## What it needs

bash 3.2 or newer, `curl` or `wget`, `shasum` or `sha256sum`, `tar`, `gzip`, `realpath` (part of macOS
13 and later, and of GNU coreutils), `git` and `gh`. All are checked first; if one is missing, nothing
is written.

## What it does

It downloads `gu-<version>.tar.gz` and its `.sha256`, checks one against the other, and unpacks into
`~/.local/share/gu/<version>`. `~/.local/share/gu/current` points at that folder, and `gu` and each
tool in `~/.local/bin` point through `current`. It never edits a shell startup file: when
`~/.local/bin` is not on your `PATH`, it prints the line to add.

It refuses to replace a file in `~/.local/bin` that it did not create, and then changes nothing.

The checksum comes from the same release as the tarball, so it catches a damaged or cut-off download,
not a release that someone has tampered with.

## When something goes wrong

| Case | What is left | What to do |
|---|---|---|
| Download or checksum fails | the version you had, unchanged | run it again |
| Killed part way | possibly a `.tmp.*` folder and a lock in `share/gu`; the command you had still runs during an upgrade | run it again: it cleans up and finishes |
| "another install.sh is working" | nothing changed | wait for it; if no such run exists, remove `share/gu/.lock` |
| Killed during `--uninstall` | part of the install | run `--uninstall` again |

Old versions stay in `share/gu` until `--uninstall`, so `--version <old>` goes back.
`share/gu/installed.txt` lists everything the installer created, and `--uninstall` removes only that:
a link you have since replaced stays.

## Settings

A piped script has no settings file to read before it has downloaded something, so the repository name,
the package name and the tag prefix are constants at the top of [install.sh](../install.sh).
`tests/test-install.sh` fails when they disagree with `release.yaml` or the package manifest.

`GU_RELEASE_BASE_URL` replaces `https://github.com/amit-varde/good-utils/releases`, for a mirror or a
test. It takes `https://` or `file://`, and the same layout as GitHub: `latest/download/VERSION` and
`download/v<version>/<file>`.
