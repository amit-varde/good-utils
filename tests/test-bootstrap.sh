#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-bootstrap.sh
# Description: bootstrap.sh checks the prerequisites, hands the plugin to
#              setup.sh, links gu and the bin/ tools only when no gu is on
#              PATH, and removes exactly what it linked.
# -----------------------------------------------------------------------------
# Hermetic: the checkout is a throwaway folder holding the real bootstrap.sh,
# setup.yaml and lib/yaml-subset.bash, and a FAKE setup.sh that logs its
# arguments (setup.sh has its own suite in tests/test-gu-wtf.sh). The prefix is
# a throwaway folder, python3 is a fake that answers the two questions
# bootstrap.sh asks, and PATH holds only fakes and links to the system tools the
# script uses, so a missing prerequisite can be staged by leaving one out. No
# network, no claude, nothing outside the throwaway folder is touched.
#
# Run under /bin/bash (3.2 on macOS) and under the bash on PATH.
#
# Usage: tests/test-bootstrap.sh
# Exit:  0 all checks passed, 1 a check failed
# -----------------------------------------------------------------------------
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
T="$(mktemp -d "$TMP_BASE/gu-bootstrap-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
HOME_T="$T/home"; mkdir -p "$HOME_T"

pass=0; fail=0
ck() { # NAME COMMAND...: the command is the check
  local name="$1"; shift
  if "$@"; then echo "  ok   $name"; pass=$((pass + 1))
  else echo "  FAIL $name"; fail=$((fail + 1)); [ -z "${DETAIL:-}" ] || printf '       %s\n' "$DETAIL" | head -12; fi
}
eq()   { [ "$1" = "$2" ]; }
has()  { case $1 in *"$2"*) return 0 ;; *) return 1 ;; esac; }
lacks() { case $1 in *"$2"*) return 1 ;; *) return 0 ;; esac; }

BASHES="bash"
if [ -x /bin/bash ] && [ "$(command -v bash)" != /bin/bash ]; then BASHES="/bin/bash bash"; fi

# --- the fixture -------------------------------------------------------------
# The system tools bootstrap.sh and the fake setup.sh run.
SYS_TOOLS="awk cat cp dirname id ln mkdir mv readlink rm rmdir sed tr uname cut head ls env bash"

# mkpath DIR [fake...]: DIR holds links to the system tools, plus a fake for each
# name given (gh, claude, git, gu).
mkpath() {
  local d="$1" n p; shift
  rm -rf "$d"; mkdir -p "$d"
  for n in $SYS_TOOLS; do
    p=$(command -v "$n" 2>/dev/null) && ln -s "$p" "$d/$n"
  done
  for n in "$@"; do
    printf '#!/bin/sh\necho "fake %s"\n' "$n" > "$d/$n"; chmod +x "$d/$n"
  done
}

CK="$T/checkout"
make_checkout() { # DIR
  local c="$1"
  rm -rf "$c"; mkdir -p "$c/lib" "$c/bin" "$c/plugins/gu/bin"
  cp "$REPO/bootstrap.sh" "$c/bootstrap.sh"; chmod +x "$c/bootstrap.sh"
  cp "$REPO/setup.yaml" "$c/setup.yaml"
  cp "$REPO/lib/yaml-subset.bash" "$c/lib/yaml-subset.bash"
  cat > "$c/setup.sh" <<'FAKESETUP'
#!/usr/bin/env bash
# fake setup.sh: log the arguments, exit with FAKE_SETUP_RC
printf '%s\n' "$*" >> "$FAKE_SETUP_LOG"
echo "fake setup.sh: $*"
exit "${FAKE_SETUP_RC:-0}"
FAKESETUP
  chmod +x "$c/setup.sh"
  printf '#!/bin/sh\necho gu\n' > "$c/plugins/gu/bin/gu"; chmod +x "$c/plugins/gu/bin/gu"
  printf '#!/bin/sh\necho a\n' > "$c/bin/tool-a"; chmod +x "$c/bin/tool-a"
  printf '#!/bin/sh\necho b\n' > "$c/bin/tool-b"; chmod +x "$c/bin/tool-b"
  printf 'notes\n' > "$c/bin/notes.txt"          # not executable: never linked
}

# A python3 that answers the two questions bootstrap.sh asks.
FAKEPY="$T/fakepy"
cat > "$FAKEPY" <<'FAKEPYEOF'
#!/usr/bin/env bash
case "$*" in
  *sys.version_info*) echo "${FAKE_PY_VERSION:-3.12}" ;;
  *"import yaml"*) [ -z "${FAKE_PY_NOYAML:-}" ] ;;
esac
FAKEPYEOF
chmod +x "$FAKEPY"

PFX="$T/prefix"
SETUP_LOG="$T/setup.log"
P_ALL="$T/p-all"; mkpath "$P_ALL" gh claude git

# br SHELL [VAR=value]... -- ARGS...: run the fixture's bootstrap.sh in a clean
# environment; sets OUT (stdout and stderr) and RC. PATH defaults to $P_ALL.
br() {
  local sh="$1" envs=(); shift
  while [ "$1" != "--" ]; do envs+=("$1"); shift; done
  shift
  OUT=$(env -i HOME="$HOME_T" PATH="${BR_PATH:-$P_ALL}" FAKE_SETUP_LOG="$SETUP_LOG" GU_BOOTSTRAP_PYTHON="$FAKEPY" \
        ${envs[@]+"${envs[@]}"} "$sh" "$CK/bootstrap.sh" "$@" 2>&1 </dev/null); RC=$?
}
# nfiles DIR: how many entries DIR holds (0 when it does not exist).
nfiles() { if [ -d "$1" ]; then find "$1" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; else echo 0; fi; }
setup_calls() { [ -f "$SETUP_LOG" ] && cat "$SETUP_LOG" || true; }
fresh() { make_checkout "$CK"; rm -rf "$PFX" "$SETUP_LOG" "$HOME_T/.local"; BR_PATH="$P_ALL"; }
listed() { [ -f "$PFX/share/gu/bootstrap-links.txt" ] && wc -l < "$PFX/share/gu/bootstrap-links.txt" | tr -d ' ' || echo none; }
CKP=""

for SH in $BASHES; do
  echo "bootstrap.sh under $SH"
  fresh; CKP="$(cd "$CK" && pwd -P)"

  # --- usage ---
  br "$SH" -- --help;            ck "$SH: --help exits 0 with the usage" eq "$RC$(has "$OUT" 'usage: bootstrap.sh' && echo y)" 0y
  br "$SH" -- --bogus;           ck "$SH: an unknown option exits 2" eq "$RC" 2
  br "$SH" -- stray;             ck "$SH: a positional argument exits 2" eq "$RC" 2
  br "$SH" -- --from npm;        ck "$SH: --from with a bad value exits 2" eq "$RC" 2
  br "$SH" -- --from;            ck "$SH: --from without a value exits 2" eq "$RC" 2
  br "$SH" -- --prefix rel/dir;  ck "$SH: a relative --prefix exits 2" eq "$RC" 2
  br "$SH" -- --uninstall --link; ck "$SH: --uninstall --link exits 2" eq "$RC" 2
  br "$SH" -- --uninstall --replace-source; ck "$SH: --uninstall --replace-source exits 2" eq "$RC" 2
  ck "$SH: usage errors changed nothing" eq "$(setup_calls)$(nfiles "$PFX")" "0"
  br "$SH" GU_BOOTSTRAP_UID=0 -- --prefix "$PFX"
  ck "$SH: root is refused, exit 1" eq "$RC$(has "$OUT" 'refusing to run as root' && echo y)" 1y
  ck "$SH: root: no setup.sh call, no link" eq "$(setup_calls)$(nfiles "$PFX")" "0"

  # --- setup.yaml is read strictly ---
  fresh; rm -f "$CK/setup.yaml"
  br "$SH" -- --prefix "$PFX"; ck "$SH: no setup.yaml exits 1" eq "$RC$(has "$OUT" 'no setup.yaml next to bootstrap.sh' && echo y)" 1y
  fresh; printf 'bogus: 1\n' > "$CK/setup.yaml"
  br "$SH" -- --prefix "$PFX"; ck "$SH: an unknown key exits 1, nothing changed" eq "$RC$(has "$OUT" 'unknown key: bogus' && echo y)$(setup_calls)" 1y
  fresh; printf 'link_prefix: ~/.local\nmin_python: three\n' > "$CK/setup.yaml"
  br "$SH" -- --prefix "$PFX"; ck "$SH: a bad min_python exits 1" eq "$RC$(has "$OUT" 'min_python must look like 3.11' && echo y)" 1y
  fresh; printf 'link_prefix: relative/dir\nmin_python: 3.11\n' > "$CK/setup.yaml"
  br "$SH" -- ; ck "$SH: a relative link_prefix exits 1" eq "$RC$(has "$OUT" 'link_prefix must be absolute' && echo y)" 1y
  fresh; printf 'min_python: 3.11\n' > "$CK/setup.yaml"
  br "$SH" -- ; ck "$SH: no link_prefix exits 1" eq "$RC$(has "$OUT" 'link_prefix is not set' && echo y)" 1y

  # --- a fresh install ---
  fresh
  br "$SH" -- --prefix "$PFX"
  DETAIL="$OUT"; ck "$SH: fresh install exits 0" eq "$RC" 0; DETAIL=""
  ck "$SH: setup.sh is run once, with the status line offered" eq "$(setup_calls)" "--statusline"
  ck "$SH: gu is linked to the checkout's gu" eq "$(readlink "$PFX/bin/gu")" "$CKP/plugins/gu/bin/gu"
  ck "$SH: each executable in bin/ is linked" eq "$(readlink "$PFX/bin/tool-a")$(readlink "$PFX/bin/tool-b")" "$CKP/bin/tool-a$CKP/bin/tool-b"
  ck "$SH: a file in bin/ that is not executable is not linked" test ! -e "$PFX/bin/notes.txt"
  ck "$SH: the list names the three links" eq "$(listed)" 3
  ck "$SH: the list holds link and target, tab separated" eq "$(grep -c "^$PFX/bin/gu	$CKP/plugins/gu/bin/gu\$" "$PFX/share/gu/bootstrap-links.txt")" 1
  ck "$SH: no temporary file is left in the list's folder" eq "$(find "$PFX/share/gu" -mindepth 1 -maxdepth 1 -exec basename {} \; | tr '\n' ' ')" "bootstrap-links.txt "
  ck "$SH: says the prefix is not on PATH, and edits no startup file" eq "$(has "$OUT" "$PFX/bin is not on PATH" && has "$OUT" 'edits no startup file' && echo y)" y
  ck "$SH: ends with done" has "$OUT" "bootstrap.sh: done."
  ck "$SH: the installed gu runs" eq "$("$PFX/bin/gu")" gu

  # --- a second run changes nothing ---
  before=$(cat "$PFX/share/gu/bootstrap-links.txt")
  br "$SH" -- --prefix "$PFX"
  ck "$SH: second run exits 0" eq "$RC" 0
  ck "$SH: second run: every link is already there" eq "$(printf '%s\n' "$OUT" | grep -c 'already linked')" 3
  ck "$SH: second run: no link is made or changed" eq "$(printf '%s\n' "$OUT" | grep -cE '^  (linked|relinked):')" 0
  ck "$SH: second run: the list is unchanged" eq "$(cat "$PFX/share/gu/bootstrap-links.txt")" "$before"
  ck "$SH: second run: setup.sh is asked again (it is idempotent itself)" eq "$(setup_calls | wc -l | tr -d ' ')" 2

  # --- the default prefix comes from setup.yaml, ~/ expanded ---
  fresh
  br "$SH" -- ; ck "$SH: the default prefix is ~/.local" eq "$RC$(readlink "$HOME_T/.local/bin/gu")" "0$CKP/plugins/gu/bin/gu"
  ck "$SH: the list is under the default prefix" eq "$(test -f "$HOME_T/.local/share/gu/bootstrap-links.txt" && echo y)" y

  # --- a gu that is already on PATH is not shadowed ---
  fresh; mkpath "$T/p-gu" gh claude git gu; BR_PATH="$T/p-gu"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: a gu on PATH: exit 0, nothing linked" eq "$RC$(nfiles "$PFX")" 00
  ck "$SH: a gu on PATH: names it and says how to force" eq "$(has "$OUT" "already on PATH: $T/p-gu/gu" && has "$OUT" '--link' && echo y)" y
  br "$SH" -- --prefix "$PFX" --link
  ck "$SH: --link links anyway" eq "$RC$(readlink "$PFX/bin/gu")" "0$CKP/plugins/gu/bin/gu"
  # our own link on PATH is not "somebody else's gu"
  mkpath "$T/p-own" gh claude git; BR_PATH="$PFX/bin:$T/p-own"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: our own gu on PATH: the links are checked, not skipped" eq "$RC$(printf '%s\n' "$OUT" | grep -c 'already linked')" 03
  BR_PATH="$P_ALL"

  # --- options ---
  fresh; br "$SH" -- --prefix "$PFX" --no-link
  ck "$SH: --no-link: exit 0, no link, no list" eq "$RC$(nfiles "$PFX")" 00
  ck "$SH: --no-link: setup.sh still runs" eq "$(setup_calls)" "--statusline"
  fresh; br "$SH" -- --prefix "$PFX" --no-plugin
  ck "$SH: --no-plugin: setup.sh is not run" eq "$(setup_calls)" ""
  ck "$SH: --no-plugin: the links are made" eq "$RC$(listed)" 03
  fresh; br "$SH" -- --prefix "$PFX" --no-statusline
  ck "$SH: --no-statusline: nothing is passed to setup.sh" eq "$(setup_calls)" ""
  fresh; br "$SH" -- --prefix "$PFX" -f
  ck "$SH: -f is passed to setup.sh" eq "$(setup_calls)" "-f --statusline"
  fresh; br "$SH" GU_FORCE=1 -- --prefix "$PFX"
  ck "$SH: GU_FORCE=1 is -f" eq "$(setup_calls)" "-f --statusline"
  fresh; br "$SH" -- --prefix "$PFX" --from github --replace-source
  ck "$SH: --from and --replace-source are passed to setup.sh" eq "$(setup_calls)" "--from github --replace-source --statusline"
  fresh; br "$SH" -- --prefix "$PFX" -n
  ck "$SH: -n is passed to setup.sh" eq "$(setup_calls)" "-n --statusline"
  ck "$SH: -n: no link and no list" eq "$RC$(nfiles "$PFX")" 00
  ck "$SH: -n: prints the links it would make" eq "$(has "$OUT" "[dry-run] ln -s $CKP/bin/tool-a $PFX/bin/tool-a" && echo y)" y
  ck "$SH: -n: says nothing was changed" has "$OUT" "dry run, nothing was changed"

  # --- setup.sh failing does not skip the links ---
  fresh; br "$SH" FAKE_SETUP_RC=1 -- --prefix "$PFX"
  ck "$SH: setup.sh exits 1: bootstrap exits 1" eq "$RC" 1
  ck "$SH: setup.sh exits 1: says so, and goes on" eq "$(has "$OUT" 'setup.sh exited 1' && has "$OUT" 'goes on' && echo y)" y
  ck "$SH: setup.sh exits 1: the links are still made" eq "$(listed)" 3

  # --- prerequisites: reported, never installed, and they do not stop the run ---
  fresh; br "$SH" -- --prefix "$PFX"
  ck "$SH: all present: each is listed ok" eq "$(printf '%s\n' "$OUT" | grep -cE '^  ok   (git|gh|python3 3\.12|pyyaml|claude)')" 5
  fresh; mkpath "$T/p-nogh" claude git; BR_PATH="$T/p-nogh"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: gh missing: reported with its install command, exit 1" eq "$RC$(has "$OUT" 'MISSING gh' && has "$OUT" 'install:' && echo y)" 1y
  ck "$SH: gh missing: the plugin and the links were still done" eq "$(setup_calls)$(listed)" "--statusline3"
  ck "$SH: gh missing: the summary counts it" has "$OUT" "1 prerequisite(s) are missing"
  fresh; mkpath "$T/p-noclaude" gh git; BR_PATH="$T/p-noclaude"
  br "$SH" -- --prefix "$PFX"; ck "$SH: claude missing: reported with the docs pointer" eq "$RC$(has "$OUT" 'MISSING claude' && has "$OUT" 'code.claude.com/docs' && echo y)" 1y
  fresh; br "$SH" FAKE_PY_VERSION=3.9 -- --prefix "$PFX"
  ck "$SH: python3 3.9: too old, names the wanted version" eq "$RC$(has "$OUT" 'MISSING python: python3 is 3.9, 3.11 or newer is needed' && echo y)" 1y
  fresh; br "$SH" FAKE_PY_VERSION=3.11 -- --prefix "$PFX"; ck "$SH: python3 3.11 is enough" eq "$RC" 0
  fresh; br "$SH" FAKE_PY_VERSION=3.100 -- --prefix "$PFX"; ck "$SH: minor versions compare as numbers (3.100 is newer than 3.11)" eq "$RC" 0
  fresh; br "$SH" FAKE_PY_VERSION=4.0 -- --prefix "$PFX"; ck "$SH: python3 4.0 is enough" eq "$RC" 0
  fresh; br "$SH" FAKE_PY_NOYAML=1 -- --prefix "$PFX"
  ck "$SH: pyyaml missing: reported with the pip command" eq "$RC$(has "$OUT" 'MISSING pyyaml' && has "$OUT" 'pip install --user pyyaml' && echo y)" 1y
  fresh; br "$SH" GU_BOOTSTRAP_PYTHON="$T/no-such-python" -- --prefix "$PFX"
  ck "$SH: no python3: python and pyyaml both reported" eq "$(printf '%s\n' "$OUT" | grep -c 'MISSING py')" 2

  # --- a name that is taken is left alone, and counted ---
  fresh; mkdir -p "$PFX/bin"; printf 'mine\n' > "$PFX/bin/tool-a"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: a file in the way: exit 1" eq "$RC" 1
  ck "$SH: a file in the way: left as it was" eq "$(cat "$PFX/bin/tool-a")" mine
  ck "$SH: a file in the way: named in the output" has "$OUT" "left alone: $PFX/bin/tool-a exists and is not a link"
  ck "$SH: a file in the way: the other links were made" eq "$(readlink "$PFX/bin/gu")$(readlink "$PFX/bin/tool-b")" "$CKP/plugins/gu/bin/gu$CKP/bin/tool-b"
  fresh; mkdir -p "$PFX/bin" "$T/elsewhere"; printf '#!/bin/sh\n' > "$T/elsewhere/tool-a"; ln -s "$T/elsewhere/tool-a" "$PFX/bin/tool-a"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: a link nobody here made: exit 1, untouched" eq "$RC$(readlink "$PFX/bin/tool-a")" "1$T/elsewhere/tool-a"
  ck "$SH: a link nobody here made: says it points elsewhere" has "$OUT" "a link to $T/elsewhere/tool-a, which this script did not make"

  # --- a link this script made from another checkout is pointed here ---
  fresh; mkdir -p "$PFX/bin" "$PFX/share/gu" "$T/old/bin"
  ln -s "$T/old/bin/tool-a" "$PFX/bin/tool-a"; printf '%s\t%s\n' "$PFX/bin/tool-a" "$T/old/bin/tool-a" > "$PFX/share/gu/bootstrap-links.txt"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: a recorded link from another checkout: relinked, exit 0" eq "$RC$(readlink "$PFX/bin/tool-a")" "0$CKP/bin/tool-a"
  ck "$SH: the list now names the new target once" eq "$(grep -c "^$PFX/bin/tool-a	" "$PFX/share/gu/bootstrap-links.txt")$(grep -c "$T/old" "$PFX/share/gu/bootstrap-links.txt")" 10

  # --- the list is written before the first link ---
  fresh; mkpath "$T/p-noln" gh claude git; rm -f "$T/p-noln/ln"; printf '#!/bin/sh\nexit 1\n' > "$T/p-noln/ln"; BR_PATH="$T/p-noln"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: every ln fails: exit 1" eq "$RC" 1
  ck "$SH: every ln fails: the list already names all three links" eq "$(listed)" 3
  ck "$SH: every ln fails: no link exists" eq "$(nfiles "$PFX/bin")" 0
  BR_PATH="$P_ALL"
  br "$SH" -- --prefix "$PFX"
  ck "$SH: a rerun after that finishes the job" eq "$RC$(readlink "$PFX/bin/gu")" "0$CKP/plugins/gu/bin/gu"

  # --- a worktree is warned about ---
  fresh; mkdir -p "$T/wt/.claude/worktrees/x"; cp -R "$CK/." "$T/wt/.claude/worktrees/x/"
  OUT=$(env -i HOME="$HOME_T" PATH="$P_ALL" FAKE_SETUP_LOG="$SETUP_LOG" GU_BOOTSTRAP_PYTHON="$FAKEPY" "$SH" "$T/wt/.claude/worktrees/x/bootstrap.sh" --prefix "$PFX" --no-plugin 2>&1 </dev/null); RC=$?
  ck "$SH: run from a worktree: warns, and still works" eq "$RC$(has "$OUT" 'this checkout is a worktree' && echo y)" 0y
  rm -rf "$T/wt"

  # --- --uninstall ---
  fresh; br "$SH" -- --prefix "$PFX"; : > "$SETUP_LOG"
  br "$SH" -- --uninstall --prefix "$PFX"
  ck "$SH: --uninstall exits 0" eq "$RC" 0
  ck "$SH: --uninstall removes the three links" eq "$(nfiles "$PFX/bin")" 0
  ck "$SH: --uninstall removes the list and the empty folder" eq "$(test -e "$PFX/share/gu" && echo left)" ""
  ck "$SH: --uninstall then runs setup.sh --uninstall --statusline" eq "$(setup_calls)" "--uninstall --statusline"
  br "$SH" -- --uninstall --prefix "$PFX"; ck "$SH: --uninstall again: exit 0, no list" eq "$RC$(has "$OUT" 'no list' && echo y)" 0y
  fresh; br "$SH" -- --prefix "$PFX"; : > "$SETUP_LOG"
  br "$SH" -- --uninstall --prefix "$PFX" --no-statusline --from github
  ck "$SH: --uninstall --no-statusline --from github" eq "$(setup_calls)" "--uninstall --from github"
  fresh; br "$SH" -- --prefix "$PFX"; : > "$SETUP_LOG"
  br "$SH" -- --uninstall --prefix "$PFX" --no-plugin
  ck "$SH: --uninstall --no-plugin: setup.sh not run, links removed" eq "$(setup_calls)$(nfiles "$PFX/bin")" 0
  fresh; br "$SH" -- --prefix "$PFX"; : > "$SETUP_LOG"
  br "$SH" -- --uninstall --prefix "$PFX" --no-link
  ck "$SH: --uninstall --no-link: links stay, setup.sh runs" eq "$(nfiles "$PFX/bin")$(setup_calls)" "3--uninstall --statusline"
  fresh; br "$SH" -- --prefix "$PFX"; : > "$SETUP_LOG"
  br "$SH" -- --uninstall --prefix "$PFX" -n
  ck "$SH: --uninstall -n: nothing removed" eq "$(nfiles "$PFX/bin")$(listed)" 33
  ck "$SH: --uninstall -n: prints what it would remove" has "$OUT" "[dry-run] rm $PFX/bin/gu"
  # a link the user has since pointed elsewhere, and a file in its place, are not ours to remove
  fresh; br "$SH" -- --prefix "$PFX"
  rm "$PFX/bin/tool-a"; ln -s "$T/elsewhere/tool-a" "$PFX/bin/tool-a"; rm "$PFX/bin/tool-b"; printf 'mine\n' > "$PFX/bin/tool-b"
  br "$SH" -- --uninstall --prefix "$PFX"
  ck "$SH: --uninstall: a retargeted link is left alone" eq "$(readlink "$PFX/bin/tool-a")" "$T/elsewhere/tool-a"
  ck "$SH: --uninstall: a file in a link's place is left alone" eq "$(cat "$PFX/bin/tool-b")" mine
  ck "$SH: --uninstall: gu, still ours, is removed" test ! -e "$PFX/bin/gu"
  ck "$SH: --uninstall: says what it left" eq "$(has "$OUT" 'left alone' && echo y)" y
  # a name in the list with no link yet (a killed run) is skipped without complaint
  fresh; mkdir -p "$PFX/share/gu"; printf '%s\t%s\n' "$PFX/bin/gu" "$CKP/plugins/gu/bin/gu" > "$PFX/share/gu/bootstrap-links.txt"
  br "$SH" -- --uninstall --prefix "$PFX" --no-plugin
  ck "$SH: --uninstall: a listed name with no link is skipped, exit 0" eq "$RC" 0
done

# --- the file itself ---
ck "bootstrap.sh is executable" test -x "$REPO/bootstrap.sh"
ck "bootstrap.sh: the header names USAGE, EXIT, STATE and FAILURE MODES" eq "$(head -120 "$REPO/bootstrap.sh" | grep -cE '^# (USAGE|EXIT|STATE|FAILURE MODES):')" 4
ck "bootstrap.sh: the shipped setup.yaml keeps link_prefix and min_python" eq "$(grep -cE '^(link_prefix|min_python): ' "$REPO/setup.yaml")" 2
ck "bootstrap.sh: shipped link_prefix equals install.sh's default prefix" eq "$(sed -n 's/^link_prefix: *~\/\(.*\)$/\1/p' "$REPO/setup.yaml")" "$(sed -n 's/^DEFAULT_PREFIX_UNDER_HOME="\(.*\)"$/\1/p' "$REPO/install.sh")"

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
