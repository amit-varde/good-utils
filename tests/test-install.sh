#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-install.sh
# Description: install.sh against a fake release on disk.
# -----------------------------------------------------------------------------
# The release is the real package of HEAD (scripts/build-tarball.sh) and a
# second, made-up version 9.9.0 of it that drops one tool and adds another, laid
# out as GitHub serves releases and read through GU_RELEASE_BASE_URL=file://.
# The properties below are:
#
#   * a piped install puts gu and the tools on disk and links them; no shell
#     startup file is touched
#   * upgrading and going back work, and a dropped tool leaves no link behind
#   * a missing need, a bad checksum, a file in the way, a release that is not
#     there: nothing changes
#   * a download of install.sh cut off anywhere runs nothing
#   * killed before or after any command it runs, a second run finishes the job
#     and leaves what an uninterrupted run leaves (install, upgrade, replace,
#     uninstall); during an upgrade gu works at every one of those points
#   * --uninstall removes what was installed and nothing of the user's
#
# The package is built from HEAD: commit before running this, or a change to a
# packaged file is not in it. install.sh itself is read from the working tree.
#
# Usage: tests/test-install.sh
# Env:   INSTALL_TEST_SH  the bash that runs install.sh (default /bin/bash,
#                         which is 3.2 on macOS)
# Exit:  0 all checks passed, 1 a check failed
# State: a temp directory, removed on exit. The repo is only read.
# Bash 3.2 (macOS /bin/bash) safe.
# -----------------------------------------------------------------------------
# shellcheck disable=SC2034  # many values here are read inside check's eval strings
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/install-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT

INSTALLER="$REPO/install.sh"
SH="${INSTALL_TEST_SH:-/bin/bash}"

pass=0
fail=0
out=""
rc=0
check() { # NAME CONDITION
  if eval "$2"; then echo "  ok   $1"; pass=$((pass + 1))
  else
    echo "  FAIL $1"; fail=$((fail + 1))
    [ -z "$out" ] || { echo "       rc=$rc, last lines:"; printf '%s\n' "$out" | tail -8 | sed 's/^/       | /'; }
  fi
}
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
run() { out="$("$@" 2>&1)"; rc=$?; }
inst() { run "$SH" "$INSTALLER" "$@"; }

# snapshot DIR: every path under it, with link targets and file checksums.
snapshot() {
  [ -d "$1" ] || { echo absent; return 0; }
  ( cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r p; do
      if [ -L "$p" ]; then printf 'L %s -> %s\n' "$p" "$(readlink "$p")"
      elif [ -d "$p" ]; then printf 'D %s\n' "$p"
      else printf 'F %s %s\n' "$p" "$(cksum < "$p")"; fi
    done )
}

# --- settings stay in step with the repo -------------------------------------
echo "== settings =="
setting() { sed -n "s/^$1=\"\\([^\"]*\\)\".*/\\1/p" "$INSTALLER"; }
tag_prefix="$( cd "$REPO" && source lib/common.bash && source lib/release-conf.bash \
  && release_conf_get release_schema.tag_prefix release.yaml )"
check "TAG_PREFIX is release.yaml's tag_prefix" '[ -n "$tag_prefix" ] && [ "$(setting TAG_PREFIX)" = "$tag_prefix" ]'
check "PACKAGE is the manifest's name" '[ "$(setting PACKAGE)" = "$(sed -n "s/^name: *//p" "$REPO/packaging/manifest-cli.yaml")" ]'
check "REPO_SLUG is the marketplace the README adds" 'grep -qF "/plugin marketplace add $(setting REPO_SLUG)" "$REPO/README.md"'

# --- the fake release ---------------------------------------------------------
echo "== fake release =="
export COPYFILE_DISABLE=1 # macOS tar: no ._ files in the made-up version
SHA_CMD="shasum -a 256"; command -v shasum >/dev/null 2>&1 || SHA_CMD="sha256sum"
R="$T/releases"
run "$REPO/scripts/build-tarball.sh" --out "$T/dist"
check "the package of HEAD builds" '[ "$rc" -eq 0 ]'
VER="$(git -C "$REPO" show HEAD:plugins/gu/VERSION | tr -d '[:space:]')"
NEW=9.9.0
publish() { # VERSION TARBALL
  mkdir -p "$R/download/v$1" "$R/latest/download"
  cp "$2" "$R/download/v$1/gu-$1.tar.gz"
  ( cd "$R/download/v$1" && $SHA_CMD "gu-$1.tar.gz" > "gu-$1.tar.gz.sha256" )
}
latest() { printf '%s\n' "$1" > "$R/latest/download/VERSION"; }
publish "$VER" "$T/dist/gu-$VER.tar.gz"
mkdir -p "$T/mk" && tar -xzf "$T/dist/gu-$VER.tar.gz" -C "$T/mk" && mv "$T/mk/gu-$VER" "$T/mk/gu-$NEW" || exit 1
printf '%s\n' "$NEW" > "$T/mk/gu-$NEW/plugins/gu/VERSION"
mv "$T/mk/gu-$NEW/bin/fname" "$T/mk/gu-$NEW/bin/zz-new"
( cd "$T/mk" && tar -czf "$T/new.tar.gz" "gu-$NEW" ) || exit 1
publish "$NEW" "$T/new.tar.gz"
latest "$VER"
export GU_RELEASE_BASE_URL="file://$R"

export HOME="$T/home"
mkdir -p "$HOME"
# "gh --version" writes a state file with a random id under $HOME/.local, which
# is also the default prefix here: keep gh's folders out of the trees compared.
export XDG_STATE_HOME="$T/xdg/state" XDG_CONFIG_HOME="$T/xdg/config" XDG_DATA_HOME="$T/xdg/data" XDG_CACHE_HOME="$T/xdg/cache"
export GH_CONFIG_DIR="$T/xdg/gh" GH_TELEMETRY=false DO_NOT_TRACK=1
for f in .bashrc .bash_profile .profile .zshrc .zprofile; do echo "# mine: $f" > "$HOME/$f"; done
startup() { ( cd "$HOME" && cksum .bashrc .bash_profile .profile .zshrc .zprofile; echo .[!.]* ); }
startup_before="$(startup)"
P="$HOME/.local"
SHARE="$P/share/gu"
TOOLS="$(cd "$T/mk/gu-$NEW/bin" && for f in *; do [ "$f" = zz-new ] || echo "$f"; done; echo fname)"
TOOLS="$(printf '%s\n' "$TOOLS" | LC_ALL=C sort)"
cd "$T" || exit 1

# --- install, upgrade, go back ------------------------------------------------
echo "== install =="
out="$("$SH" -s -- < "$INSTALLER" 2>&1)"; rc=$?
check "a piped install of the latest version succeeds" '[ "$rc" -eq 0 ] && has "$out" "Installed gu $VER"'
check "it prints the PATH line" 'has "$out" "export PATH=\"$P/bin:\$PATH\""'
check "current points at $VER" '[ "$(readlink "$SHARE/current")" = "$VER" ]'
bad=""; n=0
for t in $TOOLS; do
  n=$((n + 1))
  run "$P/bin/$t" -h
  { [ "$rc" -eq 0 ] && has "$out" DESCRIPTION; } || bad="$bad $t"
done
out="$bad"
check "all $n tools are linked and answer -h" '[ -z "$bad" ] && [ "$n" -eq 14 ]'
run "$P/bin/gu" --version
check "gu --version" '[ "$out" = "good-utils $VER" ]'
run "$P/bin/gu" --prefix
check "gu --prefix goes through current" '[ "$out" = "$SHARE/current/plugins/gu" ]'
run "$P/bin/gu" help
check "gu finds its commands" '[ "$rc" -eq 0 ] && has "$out" "usage: gu <command>"'
check "no shell startup file is touched or added" '[ "$(startup | sed "s/ \\.local//")" = "$startup_before" ]'
first="$(snapshot "$P")"
inst
check "a second run changes nothing" '[ "$rc" -eq 0 ] && [ "$(snapshot "$P")" = "$first" ]'
out="$(PATH="$P/bin:$PATH" "$SH" "$INSTALLER" 2>&1)"; rc=$?
check "no PATH line when the folder is on PATH" '[ "$rc" -eq 0 ] && ! has "$out" "export PATH"'
cp -Rp "$P" "$T/saved-old"

echo "== upgrade and back =="
echo "mine" > "$P/bin/my-own-script"
latest "$NEW"
inst
check "the next run upgrades" '[ "$rc" -eq 0 ] && [ "$("$P/bin/gu" --version)" = "good-utils $NEW" ]'
check "the new tool is linked" '[ -x "$P/bin/zz-new" ]'
check "the dropped tool's link is gone" '[ ! -e "$P/bin/fname" ] && [ ! -L "$P/bin/fname" ]'
check "the old version is kept" '[ -x "$SHARE/$VER/bin/fname" ]'
inst --version "v$VER"
check "--version goes back, with or without the v" '[ "$rc" -eq 0 ] && [ "$("$P/bin/gu" --version)" = "good-utils $VER" ] && [ -x "$P/bin/fname" ] && [ ! -L "$P/bin/zz-new" ]'
check "the user's own script is untouched" '[ "$(cat "$P/bin/my-own-script")" = mine ]'

echo "== uninstall =="
inst --version "$NEW"
ln -sf /bin/ls "$P/bin/run-py"   # the user replaced a link
rm -f "$P/bin/run-make"          # and removed one
cp -Rp "$P" "$T/saved-both"
inst --uninstall
check "--uninstall succeeds" '[ "$rc" -eq 0 ]'
check "it says what it kept and what was gone" 'has "$out" "Kept, it is no longer" && has "$out" "Already gone: $P/bin/run-make"'
check "the share folder is gone" '[ ! -e "$SHARE" ]'
check "only the user's two entries are left in bin/" '[ "$(cd "$P/bin" && echo *)" = "my-own-script run-py" ]'
inst --uninstall
check "uninstalling again has nothing to do" '[ "$rc" -eq 0 ] && has "$out" "Nothing to uninstall"'
inst --uninstall --prefix "$T/never"
check "uninstall of an unused prefix creates nothing" '[ "$rc" -eq 0 ] && [ ! -e "$T/never" ]'

echo "== --prefix =="
rm -rf "$P"
inst --prefix "rel prefix/"
check "a relative prefix with a space installs, with absolute links" '[ "$rc" -eq 0 ] && [ "$(readlink "$T/rel prefix/bin/gu")" = "$T/rel prefix/share/gu/current/plugins/gu/bin/gu" ]'
check "and nothing goes to the default prefix" '[ ! -e "$P" ]'
inst --uninstall --prefix "$T/rel prefix"
check "and uninstalls" '[ "$rc" -eq 0 ] && [ ! -e "$T/rel prefix/share/gu" ]'

# --- refusals -----------------------------------------------------------------
echo "== refusals leave nothing =="
# A PATH of its own: wrappers around exactly the commands named.
tools_dir() { # DIR CMD...
  local d="$1" c p; shift
  mkdir -p "$d"
  for c in "$@"; do
    p="$(command -v "$c")" || continue
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" > "$d/$c"; chmod +x "$d/$c"
  done
}
BASE_CMDS="bash sh cat chmod cp ln mkdir mktemp mv rm rmdir readlink sort tar gzip git shasum sha256sum"
tools_dir "$T/no-gh" $BASE_CMDS curl wget
out="$(PATH="$T/no-gh" "$SH" "$INSTALLER" 2>&1)"; rc=$?
check "missing gh and realpath are both named" '[ "$rc" -eq 1 ] && has "$out" "missing: realpath gh"'
check "and nothing is created" '[ ! -e "$P" ]'

latest "$VER"
mkdir -p "$P/bin" && echo "other" > "$P/bin/fname"
before="$(snapshot "$P")"
inst
check "a file in the way is refused and named" '[ "$rc" -eq 1 ] && has "$out" "$P/bin/fname"'
check "and nothing changes" '[ "$(snapshot "$P")" = "$before" ]'
rm -rf "$P"

cp "$R/download/v$NEW/gu-$NEW.tar.gz.sha256" "$T/good.sha256"
printf '%064d  gu-%s.tar.gz\n' 0 "$NEW" > "$R/download/v$NEW/gu-$NEW.tar.gz.sha256"
inst --version "$NEW"
check "a wrong checksum is refused" '[ "$rc" -eq 1 ] && has "$out" "checksum mismatch"'
check "and nothing is created" '[ ! -e "$P" ]'
cp -Rp "$T/saved-old" "$P"
before="$(snapshot "$P")"
inst --version "$NEW"
check "a wrong checksum leaves an installed version as it was" '[ "$rc" -eq 1 ] && [ "$(snapshot "$P")" = "$before" ]'
echo "<html>not found</html>" > "$R/download/v$NEW/gu-$NEW.tar.gz.sha256"
inst --version "$NEW"
check "a checksum file without a checksum is refused" '[ "$rc" -eq 1 ] && has "$out" "does not hold a SHA-256"'
cp "$T/good.sha256" "$R/download/v$NEW/gu-$NEW.tar.gz.sha256"
inst --version 5.5.5
check "a version that is not published changes nothing" '[ "$rc" -eq 1 ] && has "$out" "cannot download" && [ "$(snapshot "$P")" = "$before" ]'
publish 6.0.0 "$T/dist/gu-$VER.tar.gz"
inst --version 6.0.0
check "a tarball with another top folder is refused" '[ "$rc" -eq 1 ] && has "$out" "outside gu-6.0.0/" && [ "$(snapshot "$P")" = "$before" ]'
inst --version ../x
check "a version that is a path is bad usage" '[ "$rc" -eq 2 ]'
inst --frobnicate
check "an unknown option is bad usage" '[ "$rc" -eq 2 ]'
inst --uninstall --version "$VER"
check "--uninstall takes no --version" '[ "$rc" -eq 2 ]'
out="$("$SH" -s -- --help < "$INSTALLER" 2>&1)"; rc=$?
check "--help works when piped" '[ "$rc" -eq 0 ] && has "$out" "usage: install.sh"'
out="$(GU_RELEASE_BASE_URL=http://example.invalid "$SH" "$INSTALLER" 2>&1)"; rc=$?
check "plain http is refused" '[ "$rc" -eq 1 ] && has "$out" "https:// or file://"'
ln -s "$$" "$SHARE/.lock"
inst --version "$NEW"
check "a second installer is refused while one runs" '[ "$rc" -eq 1 ] && has "$out" "another install.sh (process $$)"'
rm -f "$SHARE/.lock"
check "and the refused run left the install alone" '[ "$(snapshot "$P")" = "$before" ]'

echo "== wget =="
rm -rf "$P"
tools_dir "$T/wget-path" $BASE_CMDS realpath gh
# Stands in for the download from an https base: only the call install.sh makes.
cat > "$T/wget-path/wget" <<EOF
#!/bin/sh
[ "\$1" = -q ] && [ "\$2" = -O ] || exit 2
exec cp "$R\${4#https://example.invalid/releases}" "\$3"
EOF
chmod +x "$T/wget-path/wget"
out="$(PATH="$T/wget-path" GU_RELEASE_BASE_URL=https://example.invalid/releases/ "$SH" "$INSTALLER" 2>&1)"; rc=$?
check "with wget and no curl" '[ "$rc" -eq 0 ] && [ "$("$P/bin/gu" --version)" = "good-utils $VER" ]'

echo "== a download cut off runs nothing =="
rm -rf "$P"
lines="$(wc -l < "$INSTALLER" | tr -d ' ')"
bytes="$(wc -c < "$INSTALLER" | tr -d ' ')"
last="$(tail -n 1 "$INSTALLER")"
bad=""
i=1
while [ "$i" -lt "$lines" ]; do
  head -n "$i" "$INSTALLER" | "$SH" >/dev/null 2>&1
  [ ! -e "$P" ] || { bad="line $i"; break; }
  i=$((i + 1))
done
i=$((bytes - ${#last}))
while [ -z "$bad" ] && [ "$i" -lt $((bytes - 1)) ]; do
  head -c "$i" "$INSTALLER" | "$SH" >/dev/null 2>&1
  [ ! -e "$P" ] || bad="byte $i"
  i=$((i + 1))
done
out="$bad"
check "after any of its $lines lines, or inside the last one" '[ -z "$bad" ]'

# --- killed at any point ------------------------------------------------------
echo "== killed at any point =="
# Every external command install.sh runs is wrapped: the wrapper number KILL_AT
# kills the installer, before or after doing its work.
SHIMS="$T/shims"
mkdir -p "$SHIMS"
export KILL_COUNT="$T/kill.count" KILL_PID="$T/kill.pid"
for c in cp curl ln mkdir mktemp mv rm rmdir sort tar; do
  real="$(command -v "$c")"
  cat > "$SHIMS/$c" <<EOF
#!/bin/bash
[ -n "\${KILL_AT:-}" ] || exec "$real" "\$@"
n=0; [ ! -s "\$KILL_COUNT" ] || read -r n < "\$KILL_COUNT"
n=\$((n + 1)); echo "\$n" > "\$KILL_COUNT"
if [ "\$n" -eq "\$KILL_AT" ]; then
  [ "\$KILL_WHEN" != after ] || "$real" "\$@"
  read -r victim < "\$KILL_PID"; kill -9 "\$victim"
  exit 137
fi
exec "$real" "\$@"
EOF
  chmod +x "$SHIMS/$c"
done

restore() { rm -rf "$P"; [ -z "$1" ] || cp -Rp "$1" "$P"; }

# kill_loop NAME START WANT PROBE ARGS...: from the tree START ("" for none), kill
# the run of install.sh ARGS at each command in turn, run it again, and compare
# with WANT. PROBE is a command checked right after each kill ("" for none).
kill_loop() {
  local name="$1" start="$2" want="$3" probe="$4" when n count points=0 bad=""
  shift 4
  for when in before after; do
    n=1
    while [ "$n" -le 300 ]; do
      restore "$start"
      : > "$KILL_COUNT"
      { KILL_AT="$n" KILL_WHEN="$when" PATH="$SHIMS:$PATH" \
          "$SH" -c 'echo $$ > "$KILL_PID"; exec "$BASH" "$0" "$@"' "$INSTALLER" "$@" >/dev/null 2>&1; } 2>/dev/null
      count=0; [ ! -s "$KILL_COUNT" ] || read -r count < "$KILL_COUNT"
      [ "$count" -ge "$n" ] || break
      points=$((points + 1))
      if [ -n "$probe" ] && ! eval "$probe"; then bad="$bad $when-$n:probe"; fi
      inst "$@"
      { [ "$rc" -eq 0 ] && [ "$(snapshot "$P")" = "$want" ]; } || bad="$bad $when-$n"
      n=$((n + 1))
    done
  done
  out="$bad"
  check "$name: $points kill points, each finished by a second run" '[ -z "$bad" ] && [ "$points" -gt 10 ]'
}

latest "$NEW"
restore ""; inst; want_fresh="$(snapshot "$P")"
kill_loop "install" "" "$want_fresh" ""

restore "$T/saved-old"; inst; want_up="$(snapshot "$P")"
kill_loop "upgrade" "$T/saved-old" "$want_up" \
  'case "$("$P/bin/gu" --version 2>&1)" in "good-utils $VER"|"good-utils $NEW") true ;; *) false ;; esac'

# The same version with a different tarball behind it: the folder is replaced.
restore "$T/saved-old"; echo stale > "$SHARE/$VER/.tarball.sha256"; cp -Rp "$P" "$T/saved-stale"
inst --version "$VER"; want_same="$(snapshot "$P")"
check "a changed tarball replaces the version folder" '[ "$rc" -eq 0 ] && [ "$(cat "$SHARE/$VER/.tarball.sha256")" != stale ]'
kill_loop "replace" "$T/saved-stale" "$want_same" "" --version "$VER"

restore "$T/saved-both"; inst --uninstall; want_gone="$(snapshot "$P")"
kill_loop "uninstall" "$T/saved-both" "$want_gone" "" --uninstall

# A killed uninstall followed by an install must give a working install.
bad=""
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25; do
  restore "$T/saved-old"
  : > "$KILL_COUNT"
  { KILL_AT="$n" KILL_WHEN=after PATH="$SHIMS:$PATH" \
      "$SH" -c 'echo $$ > "$KILL_PID"; exec "$BASH" "$0" "$@"' "$INSTALLER" --uninstall >/dev/null 2>&1; } 2>/dev/null
  inst --version "$VER"
  { [ "$rc" -eq 0 ] && "$P/bin/gu" help >/dev/null 2>&1 && "$P/bin/env-check" HOME >/dev/null 2>&1; } || bad="$bad $n"
done
out="$bad"
check "install after a killed uninstall works" '[ -z "$bad" ]'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
