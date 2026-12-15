#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File: env/tests/test-gu-release.sh
# Description: the advisory WARN lines of `gu release`, against throwaway repos
#              and a local bare origin. No network, no gh.
# -----------------------------------------------------------------------------
# `gu release` never stops on these; the /gu-release skill reads them. So each
# warning is checked both ways: that it fires on the repo that earns it, and
# that it stays silent on one that does not. A warning that fires everywhere
# is as useless as one that never fires.
#
# Usage: tests/test-gu-release.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export BU="$REPO"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

U="$REPO/claude/skills/gu-common/bin/gu"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-release-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
[ -n "$T" ] && [ -d "$T" ] || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
WORK="$T/work"
mkdir -p "$WORK"

pass=0
fail=0
check() { # name, 0 to pass, [detail]
  if [ "$2" -eq 0 ]; then
    echo "  ok   $1"
    pass=$((pass + 1))
  else
    echo "  FAIL $1 ${3:-}"
    fail=$((fail + 1))
  fi
}
has() { case "$1" in *"$2"*) echo 0 ;; *) echo 1 ;; esac; }
lacks() { case "$1" in *"$2"*) echo 1 ;; *) echo 0 ;; esac; }

# gh always fails: the notes fall back to commit subjects, and nothing is fetched.
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/gh"
chmod +x "$T/bin/gh"

gu() { # gu "$@"; stdout and stderr in OUT
  OUT=$(PATH="$T/bin:$PATH" WORK="$WORK" bash "$U" "$@" 2>&1)
}

# mkrepo NAME BRANCH [FILE=CONTENT ...]: a repo under $WORK whose origin is a
# bare repo with BRANCH as its default, one commit holding the given files, and
# origin/HEAD pointing at BRANCH, as a fresh clone would have it.
mkrepo() {
  local name="$1" br="$2" d="$WORK/$1" o="$T/$1.git" kvp f
  shift 2
  git init -q --bare -b "$br" "$o"
  git init -q -b "$br" "$d"
  for kvp in "$@"; do
    f="${kvp%%=*}"
    mkdir -p "$d/$(dirname "$f")"
    printf '%s\n' "${kvp#*=}" > "$d/$f"
  done
  printf '# %s\n' "$name" > "$d/README.md"
  git -C "$d" add -A
  git -C "$d" commit -q -m "feat: first"
  git -C "$d" remote add origin "$o"
  git -C "$d" push -q -u origin "$br"
  git -C "$d" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$br"
}

CI=".github/workflows/ci.yml=on: push"
# The release.yaml a repo needs before `gu release` can suggest a version: the
# major is set by hand (X), the minor and patch come from the pull requests.
SCHEMA=$'release.yaml=release_dirs: "."\nrelease_schema:\n  tag_prefix: v\n  X: 0\n  Y: auto\n  Z: auto'

echo "1. a repo on main with CI is quiet"
mkrepo good main "$CI" "$SCHEMA"
gu release good
check "it suggests a version"           "$(has "$OUT" "suggested: v0.1.0")" "$OUT"
check "  no default-branch warning"     "$(lacks "$OUT" "WARN default-branch")" "$OUT"
check "  no no-ci warning"              "$(lacks "$OUT" "WARN no-ci")" "$OUT"

echo "2. a default branch of feature/* warns"
mkrepo feat feature/init-work "$CI"
gu release feat
check "it warns default-branch"         "$(has "$OUT" "WARN default-branch")" "$OUT"
check "  it names the target"           "$(has "$OUT" "the target is feature/init-work")" "$OUT"
check "  it names origin's default"     "$(has "$OUT" "origin's default branch is feature/init-work")" "$OUT"
check "  it still drafts the notes"     "$(has "$OUT" "--- notes draft")" "$OUT"

echo "3. --target main does not hide a feature/* origin/HEAD"
git -C "$WORK/feat" push -q origin feature/init-work:main
git -C "$WORK/feat" fetch -q origin
gu release feat --target main
check "it warns default-branch"         "$(has "$OUT" "WARN default-branch")" "$OUT"
check "  not about the target"          "$(lacks "$OUT" "the target is")" "$OUT"
check "  about origin's default"        "$(has "$OUT" "origin's default branch is feature/init-work")" "$OUT"

echo "4. a target other than main/master warns, origin/HEAD aside"
mkrepo dev develop "$CI"
gu release dev
check "it warns default-branch"         "$(has "$OUT" "the target is develop, not main or master")" "$OUT"
check "  develop is not a working branch" "$(lacks "$OUT" "a working branch")" "$OUT"

echo "5. master is as good as main"
mkrepo old master "$CI"
gu release old
check "no default-branch warning"       "$(lacks "$OUT" "WARN default-branch")" "$OUT"

echo "6. no workflow warns no-ci"
mkrepo noci main "docs/x.md=x"
gu release noci
check "it warns no-ci"                  "$(has "$OUT" "WARN no-ci: origin/main has no .github/workflows")" "$OUT"
check "  no default-branch warning"     "$(lacks "$OUT" "WARN default-branch")" "$OUT"

echo "7. a .yaml workflow counts; a non-yaml file there does not"
mkrepo yaml main ".github/workflows/ci.yaml=on: push"
gu release yaml
check "a .yaml workflow is quiet"       "$(lacks "$OUT" "WARN no-ci")" "$OUT"
mkrepo readme main ".github/workflows/README.md=none yet"
gu release readme
check "a README alone warns"            "$(has "$OUT" "WARN no-ci")" "$OUT"

echo "8. a workflow only in the working tree does not count"
mkrepo local main "docs/x.md=x"
mkdir -p "$WORK/local/.github/workflows"
printf 'on: push\n' > "$WORK/local/.github/workflows/ci.yml"
gu release local
check "it reads origin/main, not the tree" "$(has "$OUT" "WARN no-ci")" "$OUT"

echo "9. no version files: none, and no version warnings"
mkrepo nover main "$CI"
gu release nover
check "it says none"                    "$(has "$OUT" "version-files: none")" "$OUT"
check "  no version-mismatch"           "$(lacks "$OUT" "WARN version-mismatch")" "$OUT"
check "  no version-not-bumped"         "$(lacks "$OUT" "WARN version-not-bumped")" "$OUT"

echo "10. two files at 0.0.1 against a suggested v0.1.0"
mkrepo py main "$CI" "$SCHEMA" $'pyproject.toml=[project]\nname = "demo"\nversion = "0.0.1"' \
  'src/demo/__init__.py=__version__ = "0.0.1"'
gu release py
check "it lists both files"             "$(has "$OUT" "version-files: pyproject.toml=0.0.1 src/demo/__init__.py=0.0.1")" "$OUT"
check "  no version-mismatch"           "$(lacks "$OUT" "WARN version-mismatch")" "$OUT"
check "  version-not-bumped fires"      "$(has "$OUT" "WARN version-not-bumped: no version file says 0.1.0")" "$OUT"

echo "11. files that disagree"
mkrepo mix main "$CI" $'pyproject.toml=[project]\nversion = "0.1.0"' $'package.json={\n  "name": "demo",\n  "version": "0.2.0"\n}'
gu release mix
check "version-mismatch fires"          "$(has "$OUT" "WARN version-mismatch: the version files disagree (package.json=0.2.0 pyproject.toml=0.1.0)")" "$OUT"
check "  one of them is bumped"         "$(lacks "$OUT" "WARN version-not-bumped")" "$OUT"

echo "12. every kind of file, read from its own section, all at 0.1.0"
mkrepo all main "$CI" \
  $'pyproject.toml=[tool.other]\nversion = "9.9.9"\n\n[project] # the one\nname = "demo"\nversion = \'0.1.0\'' \
  $'Cargo.toml=[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies.foo]\nversion = "9.9.9"' \
  'package.json={"name":"demo","version":"0.1.0","engines":{"version":"9.9.9"}}' \
  'VERSION=  0.1.0  ' \
  "pkg/__init__.py=__version__ = '0.1.0'" \
  'tests/__init__.py=' \
  'deep/er/__init__.py=__version__ = "9.9.9"'
gu release all
check "it reads each from its section"  "$(has "$OUT" "version-files: Cargo.toml=0.1.0 VERSION=0.1.0 package.json=0.1.0 pkg/__init__.py=0.1.0 pyproject.toml=0.1.0")" "$OUT"
check "  no version-mismatch"           "$(lacks "$OUT" "WARN version-mismatch")" "$OUT"
check "  no version-not-bumped"         "$(lacks "$OUT" "WARN version-not-bumped")" "$OUT"
check "  an __init__.py with no version is left out" "$(lacks "$OUT" "tests/__init__.py")" "$OUT"
check "  two levels down is not read"   "$(lacks "$OUT" "deep/er")" "$OUT"

echo "13. after a tag: a fix suggests a patch, and the files must follow"
d="$WORK/py"
sed -i.bak 's/0\.0\.1/0.1.0/' "$d/pyproject.toml" "$d/src/demo/__init__.py" && rm -f "$d"/*.bak "$d"/src/demo/*.bak
git -C "$d" commit -qam "chore: bump to 0.1.0"
git -C "$d" tag -a v0.1.0 -m v0.1.0
printf 'x\n' > "$d/fix.txt"; git -C "$d" add fix.txt; git -C "$d" commit -qm "fix: a bug"
git -C "$d" push -q origin main v0.1.0
gu release py
check "it suggests v0.1.1"              "$(has "$OUT" "suggested: v0.1.1")" "$OUT"
check "  version-not-bumped fires"      "$(has "$OUT" "WARN version-not-bumped: no version file says 0.1.1")" "$OUT"
sed -i.bak 's/0\.1\.0/0.1.1/' "$d/pyproject.toml" "$d/src/demo/__init__.py" && rm -f "$d"/*.bak "$d"/src/demo/*.bak
git -C "$d" commit -qam "chore: bump to 0.1.1"
gu release py
check "a bump not pushed still warns"   "$(has "$OUT" "WARN version-not-bumped")" "$OUT"
git -C "$d" push -q origin main
gu release py
check "  pushed, it is quiet"           "$(lacks "$OUT" "WARN version-not-bumped")" "$OUT"

echo "14. no release.yaml: no version is suggested, and the lines to add are shown"
mkrepo bare main "$CI"
gu release bare
check "it says none"                    "$(has "$OUT" "suggested: (none) - no version can be suggested")" "$OUT"
check "  it shows release_dirs"         "$(has "$OUT" 'release_dirs: "."')" "$OUT"
check "  it shows X, Y and Z"           "$(has "$OUT" "X: 0")" "$OUT"
check "  it still drafts the notes"     "$(has "$OUT" "--- notes draft")" "$OUT"

echo "15. a release.yaml with no X, Y and Z shows only the missing lines"
mkrepo noxyz main "$CI" $'release.yaml=release_dirs: "."\nrelease_schema:\n  tag_prefix: v'
gu release noxyz
check "it says none"                    "$(has "$OUT" "suggested: (none)")" "$OUT"
check "  it names the existing section" "$(has "$OUT" "(under the existing release_schema:)")" "$OUT"
check "  it does not repeat release_dirs" "$(lacks "$OUT" 'release_dirs: "."')" "$OUT"

echo "16. X is one above the last tag: the next version is X.0.0"
mkrepo bump main "$CI" $'release.yaml=release_dirs: "."\nrelease_schema:\n  tag_prefix: v\n  X: 1\n  Y: auto\n  Z: auto'
git -C "$WORK/bump" tag -a v0.4.0 -m v0.4.0 && git -C "$WORK/bump" push -q origin v0.4.0
printf 'x\n' > "$WORK/bump/fix.txt"; git -C "$WORK/bump" add fix.txt; git -C "$WORK/bump" commit -qm "fix!: a break"
git -C "$WORK/bump" push -q origin main
gu release bump
check "it suggests v1.0.0"              "$(has "$OUT" "suggested: v1.0.0 (major)")" "$OUT"

echo "17. a breaking fix is a patch, with a warning"
mkrepo brk main "$CI" "$SCHEMA"
git -C "$WORK/brk" tag -a v0.2.0 -m v0.2.0 && git -C "$WORK/brk" push -q origin v0.2.0
printf 'x\n' > "$WORK/brk/fix.txt"; git -C "$WORK/brk" add fix.txt; git -C "$WORK/brk" commit -qm "fix(gu br)!: refuse more"
git -C "$WORK/brk" push -q origin main
gu release brk
check "it suggests v0.2.1"              "$(has "$OUT" "suggested: v0.2.1 (patch)")" "$OUT"
check "  it warns breaking-no-major"    "$(has "$OUT" "WARN breaking-no-major")" "$OUT"
check "  and still lists it as Breaking" "$(has "$OUT" "## Breaking")" "$OUT"

echo "18. X two above the last tag is refused, in the answer"
mkrepo far main "$CI" $'release.yaml=release_dirs: "."\nrelease_schema:\n  tag_prefix: v\n  X: 2\n  Y: auto\n  Z: auto'
git -C "$WORK/far" tag -a v0.4.0 -m v0.4.0 && git -C "$WORK/far" push -q origin v0.4.0
printf 'x\n' > "$WORK/far/fix.txt"; git -C "$WORK/far" add fix.txt; git -C "$WORK/far" commit -qm "fix: x"
git -C "$WORK/far" push -q origin main
gu release far
check "it suggests nothing"             "$(has "$OUT" "suggested: (none)")" "$OUT"
check "  it says the major rises one at a time" "$(has "$OUT" "rises one at a time")" "$OUT"

echo "19. a release.yaml in the old layout stops gu release"
mkrepo old2 main "$CI" $'release.yaml=tag_prefix: v\nfirst_version: 0.1.0'
gu release old2
check "it says tag_prefix moved"        "$(has "$OUT" "moved to release_schema.tag_prefix")" "$OUT"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
