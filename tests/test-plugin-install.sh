#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# File:        tests/test-plugin-install.sh
# DESCRIPTION: Install the plugin the way a user does, on a machine that has never
#   seen it, and prove the installed copy works. A marketplace install copies
#   plugins/gu alone into a cache, so anything gu reaches outside that folder
#   would pass every other test and break for users. This catches it.
#
#   It uses a throwaway HOME (no ~/.claude), adds this checkout as a local
#   marketplace, installs gu@gu, then checks the installed copy: validation
#   (--strict), version, --prefix, the skills, the bundled libraries, a few
#   gu commands in a scratch repo, and that every `gu <command>` named in a
#   skill is a command gu has.
#
#   The same is then done for gu-wtf@gu, twice: from this checkout, and from a git
#   clone of it on a second clean HOME (a clone is what a git-hosted marketplace
#   gives the installer, and git is what could turn a bin/ symlink into a file).
#   The installed gu-wtf is checked for: its skills, executable scripts, the bin/
#   symlinks (still links, still inside the installed plugin), `spawn -n` run from
#   the installed bin, hooks/hooks.json (parses, and every ${CLAUDE_PLUGIN_ROOT}
#   path in it exists; skipped while the plugin has no hooks/hooks.json), and
#   `claude plugin validate` (not --strict: bin/ always raises one warning).
#   claude does not accept a file:// marketplace, so the clone is added by its
#   path, which claude treats as a folder: the clone is still what is installed.
# USAGE:       tests/test-plugin-install.sh
# REQUIRES:    the claude CLI on PATH, git, bash; python3 for the hooks.json
#              checks (skipped without it, a failure when CI is set). Without
#              claude the test skips (exit 0), except when CI is set, where a
#              missing CLI is a failure.
# EXIT:        0 every check passed or skipped, 1 a check failed
# STATE:       writes only under one temp directory, removed on exit (the clone
#              and both throwaway HOMEs are in it). The real ~/.claude is never
#              read or written.
# -----------------------------------------------------------------------------
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v claude >/dev/null 2>&1; then
  if [ -n "${CI:-}" ]; then echo "FAIL the claude CLI is not installed, and CI is set" >&2; exit 1; fi
  echo "skipped: the claude CLI is not on PATH"; exit 0
fi

T="$(mktemp -d "${TMPDIR:-/tmp}/gu-install-test.XXXXXX")" || { echo "cannot create a temp dir" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
REAL_PATH="$PATH"
export HOME="$T/home"; mkdir -p "$HOME"
unset CLAUDE_CONFIG_DIR WORK BU

pass=0; fail=0
check() { # NAME EXIT_CODE [DETAIL]
  if [ "$2" = 0 ]; then pass=$((pass + 1)); echo "  ok   $1"
  else fail=$((fail + 1)); echo "  FAIL $1 ${3:+($3)}"; fi
}
is() { [ "$1" = "$2" ]; echo $?; }
# starts_with / has avoid `case` inside $( ), which bash 3.2 (macOS /bin/bash) cannot parse.
starts_with() { [ "${1#"$2"}" != "$1" ]; echo $?; }
has() { [ "${1#*"$2"}" != "$1" ]; echo $?; }

echo "validation"
out=$(cd "$REPO" && claude plugin validate --strict plugins/gu 2>&1); check "plugin.json and every skill pass --strict" "$?" "$(printf '%s' "$out" | tail -3)"
out=$(cd "$REPO" && claude plugin validate --strict . 2>&1);          check "marketplace.json passes --strict"          "$?" "$(printf '%s' "$out" | tail -3)"

echo "install on a clean HOME"
out=$(claude plugin marketplace add "$REPO" 2>&1); check "marketplace add (local checkout)" "$?" "$out"
out=$(claude plugin install gu@gu 2>&1);           check "install gu@gu"                    "$?" "$out"
json=$(claude plugin list --json 2>&1)
PLUG=$(printf '%s\n' "$json" | sed -n 's/.*"installPath": *"\([^"]*\)".*/\1/p' | head -1)
check "the install path exists" "$([ -n "$PLUG" ] && [ -d "$PLUG" ]; echo $?)" "$PLUG"
[ -n "$PLUG" ] && [ -d "$PLUG" ] || { echo; echo "passed: $pass   failed: $fail"; exit 1; }
# Compare resolved paths: TMPDIR may end in a slash, and /var is a link to /private/var on macOS.
phys_plug=$(cd "$PLUG" && pwd -P); phys_home=$(cd "$HOME" && pwd -P)
check "it is under the throwaway HOME, not the real one" "$(starts_with "$phys_plug" "$phys_home/")" "$phys_plug"

echo "the installed copy"
want=$(tr -d '[:space:]' < "$REPO/plugins/gu/VERSION")
check "bin/gu is executable"     "$([ -x "$PLUG/bin/gu" ]; echo $?)"
export PATH="$PLUG/bin:$REAL_PATH"
out=$(gu --version 2>&1);        check "gu --version"        "$(is "$out" "good-utils $want")" "$out"
out=$(gu --prefix 2>&1);         check "gu --prefix is the installed copy" "$(is "$out" "$PLUG")" "$out"
src_skills=$(ls "$REPO/plugins/gu/skills" | sort | tr '\n' ' ')
got_skills=$(ls "$PLUG/skills" | sort | tr '\n' ' ')
check "every skill was installed" "$(is "$got_skills" "$src_skills")" "source: $src_skills / installed: $got_skills"
bad=""
for d in "$PLUG"/skills/*/; do [ -f "$d/SKILL.md" ] || bad="$bad $(basename "$d")"; done
check "each installed skill has a SKILL.md" "$([ -z "$bad" ]; echo $?)" "$bad"
out=$(diff -r "$REPO/plugins/gu/libexec/lib" "$PLUG/libexec/lib" 2>&1)
check "the bundled libraries came across unchanged" "$?" "$out"
# Two of them refuse to load without the helpers lib.sh defines, so load each after lib.sh,
# as gu does, from the installed copy.
bad=""
for f in "$PLUG"/libexec/lib/*.bash; do
  bash -c '. "$1/libexec/lib.sh"; . "$2"' _ "$PLUG" "$f" >/dev/null 2>&1 || bad="$bad $(basename "$f")"
done
check "each bundled library loads after lib.sh" "$([ -z "$bad" ]; echo $?)" "$bad"

echo "gu in a scratch repo, from the installed copy"
R="$T/work/scratch"; mkdir -p "$R"
git -C "$R" init -q -b main && git -C "$R" config user.email 0+ci@users.noreply.github.com && git -C "$R" config user.name CI \
  && echo one > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -q -m init
export WORK="$T/work"
for c in "ctx" "ws" "br" "lock --status" "worktree --list" "readme" "release"; do
  out=$(cd "$R" && gu $c 2>&1); rc=$?
  check "gu $c runs" "$rc" "exit $rc: $(printf '%s' "$out" | head -2 | tr '\n' ' ')"
done
out=$(cd "$R" && gu worktree --list 2>&1)
check "worktree --list names the repo's main checkout (main-checkout library)" "$(has "$out" "|main")" "$out"
out=$(gu not-a-command 2>&1); rc=$?
check "an unknown command is refused, not run" "$([ "$rc" -ne 0 ]; echo $?)" "exit $rc"

echo "every gu command a skill names exists"
# The command file is tested for directly. Piping a list into "grep -q" under
# pipefail fails at random: grep leaves at the first match and the writer's
# broken pipe becomes the pipeline's status.
bad=""
for w in $(grep -rhoE '`gu [a-z][a-z-]*' "$PLUG/skills" "$PLUG/libexec/CONVENTIONS.md" | sed 's/`gu //' | sort -u); do
  [ "$w" = help ] && continue
  [ -f "$PLUG/libexec/cmd/$w.sh" ] || bad="$bad $w"
done
check "no skill names a gu command that does not exist" "$([ -z "$bad" ]; echo $?)" "$bad"

# ---------------------------------------------------------------------------
# gu-wtf: the same install, from the checkout and from a git clone of it.
# ---------------------------------------------------------------------------

# The Python that reads hooks/hooks.json: argv[1] is the file, argv[2] the installed
# plugin folder. Prints what is wrong and exits 1, or exits 0. It holds no single
# quote, so it can sit in a single-quoted string.
HOOKS_CHECK='
import json, os, re, sys
doc = json.load(open(sys.argv[1]))
root = sys.argv[2]
if not isinstance(doc, dict) or not isinstance(doc.get("hooks"), dict):
    print("no top-level hooks object")
    sys.exit(1)
cmds = []
def walk(x):
    if isinstance(x, dict):
        for v in x.values():
            walk(v)
    elif isinstance(x, list):
        for v in x:
            walk(v)
    elif isinstance(x, str) and "CLAUDE_PLUGIN_ROOT" in x:
        cmds.append(x)
walk(doc)
pat = re.compile(r"\$\{?CLAUDE_PLUGIN_ROOT\}?(/[^\s\x22\x27\\;|&<>()]*)")
bad = []
if not cmds:
    bad.append("no command uses CLAUDE_PLUGIN_ROOT")
for c in cmds:
    paths = pat.findall(c)
    if not paths:
        bad.append("no file path after CLAUDE_PLUGIN_ROOT in: " + c)
    direct = bool(paths) and c.strip().lstrip(chr(34)).startswith("${CLAUDE_PLUGIN_ROOT}" + paths[0])
    for p in paths:
        f = os.path.join(root, p.lstrip("/"))
        if not os.path.isfile(f):
            bad.append("missing " + p)
        elif direct and not os.access(f, os.X_OK):
            bad.append("not executable, but run directly: " + p)
if bad:
    print("; ".join(bad))
    sys.exit(1)
'

# install_path_of ID: the installPath of one plugin, from `claude plugin list --json`.
# Each entry opens with its "id" line, so the flag follows the entry being read.
install_path_of() {
  claude plugin list --json 2>/dev/null | awk -v id="\"$1\"" '
    /"id":/ { f = (index($0, id) > 0) }
    f && /"installPath"/ { sub(/^.*"installPath": *"/, ""); sub(/".*$/, ""); print; exit }'
}

# wtf_installed_checks LABEL SOURCE_PLUGIN_DIR INSTALLED_PLUGIN_DIR: what must hold for
# an installed gu-wtf, compared with the plugin folder it was installed from.
wtf_installed_checks() {
  local label="$1" src="$2" inst="$3" want_skills got_skills bad n d f b l s t rp phys out
  phys=$(cd "$inst" && pwd -P)

  want_skills=$(ls "$src/skills" | sort | tr '\n' ' ')
  got_skills=$(ls "$inst/skills" 2>/dev/null | sort | tr '\n' ' ')
  check "$label: every skill was installed" "$(is "$got_skills" "$want_skills")" "source: $want_skills / installed: $got_skills"
  bad=""
  for d in "$inst"/skills/*/; do [ -f "$d/SKILL.md" ] || bad="$bad $(basename "$d")"; done
  check "$label: each installed skill has a SKILL.md" "$([ -z "$bad" ]; echo $?)" "$bad"

  # A script (under scripts/ or hooks/) that is executable in the source must still be.
  # Under bin/ the check goes through the links, so it is the target that has to be.
  bad=""; n=0
  for f in "$src"/scripts/* "$src"/hooks/*.sh; do
    [ -f "$f" ] && [ -x "$f" ] || continue
    n=$((n + 1)); b=${f#"$src"/}
    [ -x "$inst/$b" ] || bad="$bad $b"
  done
  for b in spawn wt-new; do [ -x "$inst/bin/$b" ] || bad="$bad bin/$b"; done
  check "$label: the scripts are executable" "$([ -z "$bad" ] && [ "$n" -gt 0 ]; echo $?)" "$n executable in the source; not executable when installed:$bad"

  # The links are relative and point inside the plugin, so a copy keeps them working.
  bad=""
  for l in spawn wt-new; do
    s="$inst/bin/$l"
    if [ ! -L "$s" ]; then bad="$bad $l(not a symlink)"; continue; fi
    t=$(readlink "$s")
    [ "$t" = "$(readlink "$src/bin/$l")" ] || bad="$bad $l(target $t, source $(readlink "$src/bin/$l"))"
    case $t in /*) bad="$bad $l(absolute target)"; continue ;; esac
    rp="$(cd "$inst/bin/$(dirname "$t")" 2>/dev/null && pwd -P)/$(basename "$t")"
    if [ "$(starts_with "$rp" "$phys/")" != 0 ] || [ ! -f "$rp" ]; then bad="$bad $l(resolves to $rp)"; fi
  done
  check "$label: bin/spawn and bin/wt-new are still links, and resolve inside the plugin" "$([ -z "$bad" ]; echo $?)" "$bad"

  out=$(cd "$T" && PATH="$inst/bin:$REAL_PATH" bash -c 'spawn -n "Hello World"' 2>&1)
  check "$label: spawn -n, run from the installed bin, prints the claude command" "$(is "$out" "claude --worktree hello-world --name hello-world")" "$out"
  out=$(cd "$T" && PATH="$inst/bin:$REAL_PATH" bash -c 'wt-new -n "Hello World"' 2>&1)
  check "$label: wt-new -n prints the same command" "$(is "$out" "claude --worktree hello-world --name hello-world")" "$out"

  if [ ! -f "$src/hooks/hooks.json" ]; then
    echo "  skip $label: hooks/hooks.json checks (the plugin has no hooks/hooks.json yet)"
  else
    check "$label: hooks/hooks.json was installed" "$([ -f "$inst/hooks/hooks.json" ]; echo $?)"
    if command -v python3 >/dev/null 2>&1; then
      out=$(python3 -I -c "$HOOKS_CHECK" "$inst/hooks/hooks.json" "$inst" 2>&1)
      check "$label: hooks.json parses, and every \${CLAUDE_PLUGIN_ROOT} path in it exists" "$?" "$out"
    elif [ -n "${CI:-}" ]; then
      check "$label: python3 is installed (CI is set)" 1 "python3 is not on PATH"
    else
      echo "  skip $label: hooks.json checks (python3 is not on PATH)"
    fi
  fi
}

echo "gu-wtf: validation"
# --strict would also fail on the one warning bin/ always raises (claude.ai refuses a
# plugin with files in bin/; Claude Code loads it, and the gu plugin has the same bin/).
# So: validate without --strict, and allow exactly that one warning and no other. This
# is the rule tests/test-gu-wtf.sh uses.
out=$(cd "$REPO" && claude plugin validate plugins/gu-wtf 2>&1); rc=$?
check "plugin.json and every skill validate for plugins/gu-wtf" "$rc" "$(printf '%s' "$out" | tail -3)"
want=0; case $out in *"refuses a plugin with files in its bin/"*) want=1 ;; esac
got=$(printf '%s\n' "$out" | sed -n 's/.*Found \([0-9][0-9]*\) warning.*/\1/p' | head -1)
check "the only validation warning is the bin/ one" "$(is "${got:-0}" "$want")" "warnings: ${got:-0}, bin warning: $want"

echo "gu-wtf: install from the checkout (same clean HOME)"
out=$(claude plugin install gu-wtf@gu 2>&1); check "install gu-wtf@gu" "$?" "$out"
PLUG_WTF=$(install_path_of "gu-wtf@gu")
check "the gu-wtf install path exists" "$([ -n "$PLUG_WTF" ] && [ -d "$PLUG_WTF" ]; echo $?)" "$PLUG_WTF"
if [ -n "$PLUG_WTF" ] && [ -d "$PLUG_WTF" ]; then
  phys_wtf=$(cd "$PLUG_WTF" && pwd -P)
  check "it is under the throwaway HOME, not the real one" "$(starts_with "$phys_wtf" "$phys_home/")" "$phys_wtf"
  wtf_installed_checks "checkout" "$REPO/plugins/gu-wtf" "$PLUG_WTF"
fi

echo "gu-wtf: install from a git clone of the checkout (a second clean HOME)"
CLONE="$T/clone"
out=$(git clone -q --no-hardlinks "$REPO" "$CLONE" 2>&1); check "git clone of the checkout" "$?" "$out"
if [ -d "$CLONE/plugins/gu-wtf" ]; then
  export HOME="$T/home-clone"; mkdir -p "$HOME"
  out=$(claude plugin marketplace add "$CLONE" 2>&1); check "marketplace add (the clone)" "$?" "$out"
  out=$(claude plugin install gu-wtf@gu 2>&1);        check "install gu-wtf@gu from the clone" "$?" "$out"
  PLUG_CLONE=$(install_path_of "gu-wtf@gu")
  check "the gu-wtf install path exists (clone)" "$([ -n "$PLUG_CLONE" ] && [ -d "$PLUG_CLONE" ]; echo $?)" "$PLUG_CLONE"
  if [ -n "$PLUG_CLONE" ] && [ -d "$PLUG_CLONE" ]; then
    phys_clone=$(cd "$PLUG_CLONE" && pwd -P); phys_home2=$(cd "$HOME" && pwd -P)
    check "it is under the second throwaway HOME, not the real one" "$(starts_with "$phys_clone" "$phys_home2/")" "$phys_clone"
    # The clone, not the checkout, is the source here: a file that is only in the working
    # tree and not yet committed is not in the clone, and must not be expected from it.
    wtf_installed_checks "clone" "$CLONE/plugins/gu-wtf" "$PLUG_CLONE"
  fi
fi

echo
echo "passed: $pass   failed: $fail"
[ "$fail" -eq 0 ]
