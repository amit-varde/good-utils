---
name: gu-gh-release
description: Cut and manage GitHub releases and tags - suggest the next version, draft grouped release notes from what merged since the last tag, create a (draft) release and tag, upload assets, publish, list, download, edit or delete releases. Use for "cut a release", "tag v1.2.0", "write release notes", "what changed since the last release", "publish the release".
argument-hint: "[version] [repo] [--target BRANCH]"
---

# Releases

Follow `${CLAUDE_PLUGIN_ROOT}/libexec/CONVENTIONS.md`. `gu` is this plugin's command (its `bin/` is on PATH).

## Cut a release
0. **A repo with its own release script owns this.** If the repo root has one (the `env` repo has
   `create_release.sh`), run that instead of the steps below: it carries that repo's own gates and
   its own resume path, and the generic flow would skip both. Show `./create_release.sh -n` first.
1. **Facts:** `gu release [repo] [--target B]` prints the last tag, commits since, the suggested version with the reason,
   and a notes draft grouped Breaking / Features / Fixes / Other. Also `gh release list --limit 5`.
   `WARN <name>: <why>` lines are advisory; show each one to the user before step 2.
   The suggestion follows the repo's `release.yaml`: the major is `release_schema.X`, set by hand, and pull requests
   choose only the minor (a feature) or the patch. When the repo has no `release.yaml`, or no `release_schema` with
   `X`, `Y` and `Z`, it prints `suggested: (none)` and the lines to add: show them and ask the user for the version.
2. **Version** (skip if given): `<suggested>` · the other SemVer bumps · `-rc.1` prerelease. Follow the repo's tag scheme.
3. **Notes:** `Use the grouped draft` (show it, edited into one line per PR) · `GitHub --generate-notes` · `I'll write them`.
4. **Check:** CI is green on the target (`gu ci --branch <target>`), and the changelog is bumped if the repo keeps one.
   `version-files: path=value ...` is every version file on `origin/<target>` (`none` if it keeps none).
   Read the `WARN` lines from step 1:
   - `WARN breaking-no-major`: a breaking change that is not a feature, so it carries no major bump. Say so and
     offer `Release it as the suggested patch` · `Raise release_schema.X first, for a new major`.
   - `WARN default-branch`: the repo's default branch is not `main`/`master`, or is a working branch
     (`feature/*`, `claude/*`, `fix/*`). Recommend making `main` the default on GitHub first, and ask
     before tagging anything else.
   - `WARN no-ci`: there is no workflow, so nothing has checked the commit. Say so; `gu ci` has nothing to show.
   - `WARN version-mismatch`: the version files disagree. **Stop before tagging**: they must say one version
     first, through a pull request.
   - `WARN version-not-bumped`: no file says the suggested version. Compare with the version chosen in step 2:
     if a file already says it, go on; otherwise offer `Bump the files to vX.Y.Z (PR)` · `Tag the version
     the files hold`. Re-run `gu release` after the bump merges.
5. **Create:** `Draft release` · `Publish now` (notifies watchers and may trigger deploys) · `Tag only`.
   ```bash
   gh release create vX.Y.Z --target <target> --draft --title "vX.Y.Z" --notes-file notes.md   # or --generate-notes; --prerelease for rc
   gh release upload vX.Y.Z dist/*                    # assets, if any
   gh release edit vX.Y.Z --draft=false               # publish, after another yes
   git tag -a vX.Y.Z -m vX.Y.Z <sha> && git push origin vX.Y.Z   # tag only
   ```

## Other
- View: `gh release view <tag>`. Download: ask (file and size), then
  `gh release download <tag> --pattern '<p>' --dir "$TMPDIR/rel-<tag>"`. Verify checksums; never execute downloads unasked.
- Mistakes: prefer a new patch release. Deleting or moving a published tag breaks anyone who has pulled it.
  `gh release delete <tag> --cleanup-tag` only with an explicit yes.
