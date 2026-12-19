# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
# libexec/lib.sh - shared functions for the good-utils skills and the gu command. Sourced by bin/gu.
# Bash 3.2 compatible (macOS /bin/bash). No here-docs/here-strings: bash 3.2
# needs a writable temp dir for them, which fails inside locked repos.
# Output convention: one record per line, fields separated by '|'; key: value for single records.

GU_WORK="${WORK:-$HOME/work}"

# Color on a terminal: GU_COLOR=always|never wins, then NO_COLOR, then "is fd $1 a terminal".
gu_color() {          # $1 fd (1 or 2) -> 0 when output to it should be colored
  case "${GU_COLOR:-auto}" in always) return 0 ;; never) return 1 ;; esac
  [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ] && [ -t "$1" ]
}
gu_truecolor() { case "${COLORTERM:-}" in truecolor|24bit) return 0 ;; esac; return 1; }
# Google's palette: blue #4285F4, red #EA4335, yellow #FBBC05, green #34A853 (24-bit when the
# terminal says so, else the nearest 256-color). Empty strings when stdout is not colored.
gu_palette() {
  if gu_color 1; then
    C_B=$'\033[1m'; C_D=$'\033[2m'; C_0=$'\033[0m'; C_WHT=$'\033[97m'; C_GRY=$'\033[38;5;245m'
    if gu_truecolor; then
      C_BLUE=$'\033[38;2;66;133;244m'; C_RED=$'\033[38;2;234;67;53m'
      C_YEL=$'\033[38;2;251;188;5m'; C_GRN=$'\033[38;2;52;168;83m'
    else
      C_BLUE=$'\033[38;5;69m'; C_RED=$'\033[38;5;203m'; C_YEL=$'\033[38;5;214m'; C_GRN=$'\033[38;5;71m'
    fi
  else
    C_B=; C_D=; C_0=; C_WHT=; C_GRY=; C_BLUE=; C_RED=; C_YEL=; C_GRN=
  fi
}
die()  { if gu_color 2; then printf '\033[38;5;203mgu: %s\033[0m\n' "$*" >&2; else echo "gu: $*" >&2; fi; exit 1; }
warn() { if gu_color 2; then printf '\033[38;5;214mgu: %s\033[0m\n' "$*" >&2; else echo "gu: $*" >&2; fi; }

# ---------- repo discovery ----------
ws_repos() {          # top-level repos under $GU_WORK (absolute paths)
  local d
  for d in "$GU_WORK"/*/; do d="${d%/}"; [ -e "$d/.git" ] && echo "$d"; done
}
resolve_repo() {      # name under $GU_WORK, path, or empty (= current repo) -> toplevel
  local r="${1:-.}"
  [ -d "$r" ] || r="$GU_WORK/$1"
  [ -d "$r" ] || die "no such repo: $1"
  git -C "$r" rev-parse --show-toplevel 2>/dev/null || die "not a git repo: $r"
}
try_repo() {          # $1 name or path -> toplevel, or fail without dying
  local r="${1:-}"
  [ -n "$r" ] || return 1
  [ -d "$r" ] || r="$GU_WORK/$1"
  [ -d "$r" ] || return 1
  git -C "$r" rev-parse --show-toplevel 2>/dev/null
}
# resolve_repo's inverse, for output: every command labels a repo path through this, so
# one repo reads the same in every table. Under $WORK the label is the bare name
# resolve_repo takes back; a repo elsewhere is just as valid (no gu command needs
# $WORK), so it keeps its path, shortened to ~/... as cmd/ctx.sh prints it.
# Both sides are compared physical: git reports a resolved path while $WORK or $HOME can
# hold a symlink (macOS /var -> /private/var), and the two spellings never match, which
# would leak an absolute path. Resolved once per process - neither can change under a
# running command.
GU_WORK_P=""; GU_HOME_P=""
repo_label() {        # $1 absolute path -> name under $WORK, else ~/path, else the path
  local p="$1" rel
  [ -n "$GU_WORK_P" ] || GU_WORK_P=$(cd "$GU_WORK" 2>/dev/null && pwd -P) || GU_WORK_P=$GU_WORK
  rel=${p#"$GU_WORK_P"/}                     # quoted: a literal prefix, not a glob
  [ "$rel" != "$p" ] && { printf '%s\n' "$rel"; return 0; }
  [ -n "$GU_HOME_P" ] || GU_HOME_P=$(cd "$HOME" 2>/dev/null && pwd -P) || GU_HOME_P=$HOME
  rel=${p#"$GU_HOME_P"/}
  [ "$rel" != "$p" ] && { printf '%s\n' "~/$rel"; return 0; }
  printf '%s\n' "$p"
}
# ---------- scope: the one rule every multi-repo command follows ----------
# No repo argument = the repo you are in. Names = those repos. --all-repos = every
# repo under $GU_WORK, which is what the /gu-<fn>-all skills pass. So a skill's name
# tells you what it covers, with no per-command exception to remember.
#
# The scope flag is spelled in full because --all is already taken, with a different
# meaning per command: every submodule (ws), every branch kind (br list), resolved
# threads too (threads), Cursor's worktrees too (worktree reset). Those keep theirs.
GU_SCOPE=current      # set by repos_from_args: current | named | all

gu_scope_flag() {     # $1 arg -> 0 when it is the scope flag
  case "$1" in --all-repos) return 0 ;; esac
  return 1
}

# Force defaults: `-f` (--force-defaults) means "don't ask me". Every command accepts it,
# so no invocation ever errors on it, and bin/gu strips it before the command's own flag
# loop sees it; a command that asks something reads GU_FORCE, never argv. It takes the
# recommended default for each question and the git-level force where a command has one
# (--force on br delete, worktree remove). It never passes a refusal: a locked repo, an
# operation in progress, a protected branch, a secret finding, an unpushed submodule and a
# conflict all still stop, and it never invents a commit message or a branch name.
# CONVENTIONS.md states the whole rule; -f, -r and -n are the only short flags in the kit.
GU_FORCE="${GU_FORCE:-}"   # 1 when -f was passed (or exported); set by gu_take_force

gu_force_flag() {     # $1 arg -> 0 when it is the force flag
  case "$1" in -f|--force-defaults) return 0 ;; esac
  return 1
}
gu_force() {          # 0 when the user asked for defaults; what commands test
  [ "${GU_FORCE:-}" = 1 ]
}
gu_take_force() {     # args -> GU_FORCE, and GU_FORCEARGS (the args without the flag)
                      # A literal -- ends the scan, so `--message -- -f` keeps its value.
  local a done=0
  GU_FORCEARGS=()
  for a in "$@"; do
    if [ "$done" = 0 ] && gu_force_flag "$a"; then GU_FORCE=1; continue; fi
    [ "$a" = -- ] && done=1
    GU_FORCEARGS+=("$a")
  done
}
repos_from_args() {   # [--all-repos] [names/paths] -> REPOS array of toplevels, GU_SCOPE
  local r t all=0 names=()
  REPOS=()
  for r in "$@"; do
    if gu_scope_flag "$r"; then all=1; else names+=("$r"); fi
  done
  if [ "$all" -eq 1 ]; then
    [ ${#names[@]} -eq 0 ] || die "--all-repos is every repo under $GU_WORK; drop the names (${names[*]})"
    GU_SCOPE=all
    while read -r r; do REPOS+=("$r"); done < <(ws_repos)
    [ ${#REPOS[@]} -gt 0 ] || die "no git repos under $GU_WORK"
    return 0
  fi
  if [ ${#names[@]} -eq 0 ]; then
    GU_SCOPE=current
    t=$(git rev-parse --show-toplevel 2>/dev/null) \
      || die "not in a git repo: name one (a folder under $GU_WORK) or pass --all-repos"
    REPOS=("$t")
    return 0
  fi
  GU_SCOPE=named
  for r in "${names[@]}"; do t=$(resolve_repo "$r") || exit 1; REPOS+=("$t"); done
}

# Verb flags: `gu br --switch main` is `gu br switch main`. One normalizer for every
# dispatcher, so each verb has both spellings and the positional one never breaks.
gu_in_list() {        # $1 word, $2 space-separated list
  local w
  for w in $2; do [ "$w" = "$1" ] && return 0; done
  return 1
}
gu_subcmd() {         # $1 default verb, $2 "verb ..." whitelist, rest: the args
                      # -> GU_SUB (the verb) and GU_SUBARGS (the args without it)
  local def="$1" list="$2" a v hit=""
  shift 2
  GU_SUBARGS=()
  for a in "$@"; do
    v=""
    case "$a" in --?*) v=${a#--} ;; esac
    if [ -n "$v" ] && gu_in_list "$v" "$list"; then
      [ -n "$hit" ] && die "pick one verb: --$hit or $a, not both"
      hit=$v
      continue
    fi
    GU_SUBARGS+=("$a")
  done
  if [ -z "$hit" ] && [ ${#GU_SUBARGS[@]} -gt 0 ] && gu_in_list "${GU_SUBARGS[0]}" "$list"; then
    hit=${GU_SUBARGS[0]}
    GU_SUBARGS=("${GU_SUBARGS[@]:1}")
  fi
  GU_SUB="${hit:-$def}"
}

# Repos whose worktree to show after a command (GU_STATUS=1): the same scope rule the
# command itself follows, so the two can't disagree.
gu_status_targets() { # $1 command (unused; kept so callers read the same), rest: its args
  local a found=0 top
  shift
  for a in "$@"; do
    if gu_scope_flag "$a"; then ws_repos; return 0; fi
  done
  for a in "$@"; do
    case "$a" in -*) continue ;; esac
    if top=$(try_repo "$a"); then printf '%s\n' "$top"; found=1; fi
  done
  if [ "$found" -eq 0 ]; then
    top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
    printf '%s\n' "$top"
  fi
}
# One `git submodule status` line -> "state|path". Path keeps its spaces.
# The line is "<state><sha> <path>" plus an optional " (<describe>)". Splitting
# on spaces and taking field 2 drops every path that contains one.
sub_status_split() {
  local l="$1" st rest sha path
  [ -n "$l" ] || return 0
  st="${l:0:1}"
  rest="${l:1}"
  sha="${rest%% *}"
  rest="${rest#"$sha"}"
  rest="${rest# }"
  case "$rest" in
    *' ('*')') path="${rest% (*)}" ;;
    *) path="$rest" ;;
  esac
  printf '%s|%s\n' "$st" "$path"
}

# plan_depth BUCKET DRIFT -> the submodule depth an FF or DEFAULT update passes
# through. Drift above 0 on a repo that is safe to move means every level (-1).
# Everything else stays 0: the plan is the only place that decides this.
plan_depth() {
  case "$1" in
    FF|DEFAULT) [ "${2:-0}" -gt 0 ] && { printf '%s\n' -1; return 0; } ;;
  esac
  printf '%s\n' 0
}

submodules() {        # $1 top -> "<state>|<abs path>" per submodule, recursive; state: ' ' + - U
  local top="$1" l parsed st rel
  git -C "$top" submodule status --recursive 2>/dev/null | while IFS= read -r l; do
    [ -n "$l" ] || continue
    parsed="$(sub_status_split "$l")"
    st="${parsed%%|*}"
    rel="${parsed#*|}"
    echo "$st|$top/$rel"
  done
}
init_submodules() {   # $1 top -> abs paths of initialized submodules, recursive
  submodules "$1" | awk -F'|' '$1!="-"{print $2}'
}

# ---------- per-repo facts (all take the toplevel path) ----------
G()           { git -C "$1" "${@:2}" 2>/dev/null; }
gitdir()      { G "$1" rev-parse --absolute-git-dir; }
commondir()   { G "$1" rev-parse --path-format=absolute --git-common-dir; }  # shared by every worktree of the repo
branch()      { G "$1" symbolic-ref --short -q HEAD || echo "DETACHED@$(G "$1" rev-parse --short HEAD)"; }
upstream()    { G "$1" rev-parse --abbrev-ref --symbolic-full-name '@{u}' || echo "-"; }
upstream_gone(){ G "$1" config "branch.$2.merge" >/dev/null; }   # $2 has no upstream ref but is configured for one
behind_ahead(){ G "$1" rev-list --left-right --count "$2...$3" | awk '{print $1"/"$2}'; }  # behind/ahead of $3 vs $2
default_branch() {
  local d
  d=$(G "$1" symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')
  [ -z "$d" ] && d=$(G "$1" ls-remote --symref origin HEAD | sed -n 's#^ref: refs/heads/\([^[:space:]]*\).*#\1#p')
  echo "${d:-?}"
}
n_dirty()     { G "$1" status --porcelain --untracked-files=no --ignore-submodules=all | wc -l | tr -d ' '; }
n_untracked() { G "$1" ls-files --others --exclude-standard | wc -l | tr -d ' '; }

# A fast-forward is safe when nothing local would be lost. Tracked changes must
# already be the incoming blobs (worktree matches @{u}, and the index is either
# HEAD or that same worktree). Untracked files that @{u} also adds must be the
# same bytes and mode. An untracked file @{u} does not have is fine on a clean
# tree, and blocks the fast-forward when any tracked file is already modified:
# that mix is real local work, not a partial copy of the incoming commit.
ff_path_is_upstream_copy() { # $1 top, $2 path -> 0 if the worktree copy is @{u}
  local top="$1" path="$2" st
  G "$top" diff --quiet --no-ext-diff --ignore-submodules=all '@{u}' -- "$path"; st=$?
  [ "$st" -eq 0 ] || return 1
  G "$top" diff --quiet --cached --no-ext-diff --ignore-submodules=all -- "$path"; st=$?
  [ "$st" -eq 0 ] && return 0
  G "$top" diff --quiet --no-ext-diff --ignore-submodules=all -- "$path"; st=$?
  [ "$st" -eq 0 ]
}
ff_untracked_blob_matches() { # $1 top, $2 path -> 0 same blob, 1 differs, 2 not in @{u}
  local top="$1" path="$2" full blob kind hash mode lm
  blob=$(G "$top" rev-parse -q --verify "@{u}:$path") || return 2
  kind=$(G "$top" cat-file -t "$blob") || return 1
  [ "$kind" = blob ] || return 1
  full="$top/$path"
  hash=$(G "$top" hash-object -- "$full") || return 1
  [ "$hash" = "$blob" ] || return 1
  mode=$(G "$top" ls-tree '@{u}' -- "$path" | awk '{print $1}')
  if [ -L "$full" ]; then lm=120000
  elif [ -x "$full" ]; then lm=100755
  else lm=100644; fi
  [ "$mode" = "$lm" ]
}
ff_worktree_is_upstream() { # $1 top -> 0 if ff would not lose local work
  local top="$1" path tmp tracked=0 st
  G "$top" rev-parse --verify -q '@{u}^{commit}' >/dev/null || return 1
  tmp=$(mktemp "${TMPDIR:-/tmp}/gu.XXXXXX") || return 1
  if ! G "$top" diff -z --name-only --no-renames --ignore-submodules=all HEAD >"$tmp"; then
    rm -f "$tmp"; return 1
  fi
  while IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    tracked=1
    if ! ff_path_is_upstream_copy "$top" "$path"; then rm -f "$tmp"; return 1; fi
  done < "$tmp"
  if ! G "$top" ls-files -z --others --exclude-standard >"$tmp"; then
    rm -f "$tmp"; return 1
  fi
  while IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    ff_untracked_blob_matches "$top" "$path"; st=$?
    if [ "$st" -eq 1 ] || { [ "$st" -eq 2 ] && [ "$tracked" -ne 0 ]; }; then
      rm -f "$tmp"; return 1
    fi
  done < "$tmp"
  rm -f "$tmp"
  return 0
}
ff_drop_clear_lists() {
  rm -f "${FF_CLEAR_TRACKED:-}" "${FF_CLEAR_UNTRACKED:-}"
  FF_CLEAR_TRACKED=
  FF_CLEAR_UNTRACKED=
  FF_CLEAR_MSG=
}
# Record paths whose worktree bytes are already @{u}, then put those tracked
# paths back to HEAD and remove the matching untracked files so pull --ff-only
# can update every file. FF_CLEAR_* keeps the list so a failed pull can restore.
ff_clear_upstream_copies() { # $1 top -> 0, sets FF_CLEAR_MSG when it cleared any
  local top="$1" path mark tmp tracked untracked st cleared=0
  ff_drop_clear_lists
  ff_worktree_is_upstream "$top" || return 1
  tmp=$(mktemp "${TMPDIR:-/tmp}/gu.XXXXXX") || return 1
  tracked=$(mktemp "${TMPDIR:-/tmp}/gu.XXXXXX") || { rm -f "$tmp"; return 1; }
  untracked=$(mktemp "${TMPDIR:-/tmp}/gu.XXXXXX") || { rm -f "$tmp" "$tracked"; return 1; }
  if ! G "$top" diff -z --name-only --no-renames --ignore-submodules=all HEAD >"$tmp"; then
    rm -f "$tmp" "$tracked" "$untracked"; return 1
  fi
  while IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    if ! ff_path_is_upstream_copy "$top" "$path"; then
      rm -f "$tmp" "$tracked" "$untracked"; return 1
    fi
    # W: index is still HEAD (unstaged). S: index already matches the worktree.
    G "$top" diff --quiet --cached --no-ext-diff --ignore-submodules=all -- "$path"; st=$?
    if [ "$st" -eq 0 ]; then printf 'W\0%s\0' "$path" >> "$tracked"
    else printf 'S\0%s\0' "$path" >> "$tracked"; fi
  done < "$tmp"
  if ! G "$top" ls-files -z --others --exclude-standard >"$tmp"; then
    rm -f "$tmp" "$tracked" "$untracked"; return 1
  fi
  while IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    ff_untracked_blob_matches "$top" "$path"; st=$?
    if [ "$st" -eq 0 ]; then printf '%s\0' "$path" >> "$untracked"
    elif [ "$st" -eq 1 ]; then rm -f "$tmp" "$tracked" "$untracked"; return 1; fi
  done < "$tmp"
  rm -f "$tmp"
  FF_CLEAR_TRACKED=$tracked
  FF_CLEAR_UNTRACKED=$untracked
  while IFS= read -r -d '' mark && IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    # Reset both index and worktree to HEAD so pull --ff-only can rewrite the
    # path. checkout -- would only copy the index, and a staged @{u} blob would
    # still block the fast-forward. An add that is not in HEAD is removed;
    # pull creates it.
    if G "$top" cat-file -e "HEAD:$path"; then
      G "$top" checkout -q HEAD -- "$path" || return 1
    else
      G "$top" reset -q HEAD -- "$path" || return 1
      rm -f -- "$top/$path" || return 1
    fi
    cleared=1
  done < "$tracked"
  while IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    ff_untracked_blob_matches "$top" "$path"; st=$?
    [ "$st" -eq 0 ] || return 1
    rm -f -- "$top/$path" || return 1
    cleared=1
  done < "$untracked"
  [ "$cleared" -eq 1 ] && FF_CLEAR_MSG="cleared upstream copies"
  return 0
}
ff_restore_upstream_copies() { # $1 top: put back what ff_clear_upstream_copies removed
  local top="$1" path mark full mode
  [ -n "${FF_CLEAR_TRACKED:-}" ] && [ -f "$FF_CLEAR_TRACKED" ] || return 0
  while IFS= read -r -d '' mark && IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    if G "$top" cat-file -e "@{u}:$path"; then
      G "$top" checkout -q '@{u}' -- "$path" || return 1
      # W was unstaged: leave the @{u} bytes in the worktree only. S was staged.
      if [ "$mark" = W ]; then G "$top" reset -q HEAD -- "$path" || return 1; fi
    else
      # @{u} deleted the path, so checkout cannot name it. Drop the worktree
      # file; a staged deletion (S) comes out of the index too.
      rm -f -- "$top/$path" || return 1
      if [ "$mark" = S ]; then G "$top" rm -q --cached -- "$path" || return 1; fi
    fi
  done < "$FF_CLEAR_TRACKED"
  [ -n "${FF_CLEAR_UNTRACKED:-}" ] && [ -f "$FF_CLEAR_UNTRACKED" ] || return 0
  while IFS= read -r -d '' path; do
    [ -n "$path" ] || continue
    full="$top/$path"
    mkdir -p -- "$(dirname "$full")"
    G "$top" cat-file blob "@{u}:$path" > "$full" || return 1
    mode=$(G "$top" ls-tree '@{u}' -- "$path" | awk '{print $1}')
    if [ "$mode" = 100755 ]; then chmod +x -- "$full"; fi
  done < "$FF_CLEAR_UNTRACKED"
  return 0
}
n_stash()     { G "$1" stash list | wc -l | tr -d ' '; }
op_in_progress() {
  local g; g=$(gitdir "$1")
  if [ -d "$g/rebase-merge" ] || [ -d "$g/rebase-apply" ]; then echo REBASE
  elif [ -f "$g/MERGE_HEAD" ]; then echo MERGE
  elif [ -f "$g/CHERRY_PICK_HEAD" ]; then echo CHERRY-PICK
  elif [ -f "$g/REVERT_HEAD" ]; then echo REVERT
  else echo -; fi
}
lock_dir()    { echo "$(commondir "$1")/gu-lock"; }   # hooks/guard-hook.sh runs alone and spells it out too
lock_field()  { local s; s="$(lock_dir "$1")/state"; [ -f "$s" ] && sed -n "s/^$2=//p" "$s"; }  # $2: level|reason|date|prev_hooks...
lock_level()  { lock_field "$1" level; }
slug() {              # owner/repo of a remote (default origin)
  G "$1" remote get-url "${2:-origin}" | sed -E 's#^(https://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##'
}
last_commit_age() { G "$1" log -1 --format='%cr'; }

# ---------- network ----------
fetch_all() {         # $1 logdir, rest: repos. Parallel fetch; failures recorded in <logdir>/<name>.fetch
  local log="$1" r; shift
  for r in "$@"; do
    ( GIT_TERMINAL_PROMPT=0 git -C "$r" fetch --all --prune --quiet >"$log/$(basename "$r").fetch" 2>&1 \
        || echo FETCH_FAILED >>"$log/$(basename "$r").fetch" ) &
  done
  wait
}
fetch_error() {       # $1 logdir, $2 name -> first error line, empty if ok
  local f="$1/$2.fetch"
  [ -f "$f" ] && grep -q FETCH_FAILED "$f" && { grep -v FETCH_FAILED "$f" | head -1; [ -s "$f" ] || echo failed; }
}

# gh wrapper: runs gh, classifies failures so callers/skills get one actionable line.
#   exit 0 ok; 3 = classified failure (message on stderr: "gh: AUTH|SSO|NET|NOTFOUND: hint")
# Acting on refs: the three things every action command (br, worktree, push) does the same
# way, so the wording and the exit code cannot drift between them.
gu_precheck_refs() {  # $1 top. REFUSED + exit 2 when this repo must not change refs.
  local top="$1" lv op
  lv=$(lock_level "$top")
  if [ -n "$lv" ]; then
    echo "REFUSED: locked ($lv) - /gu-git-unlock first"
    exit 2
  fi
  op=$(op_in_progress "$top")
  if [ "$op" != - ]; then
    echo "REFUSED: $op in progress"
    echo "next: finish or abort it in $top first"
    exit 2
  fi
  wt_lock_stale "$top"
}
gu_git() {            # $1 top, rest: a git action. Sets GU_OUT and GU_RC; never dies.
  local top="$1"; shift
  GU_RC=0
  GU_OUT=$(git -C "$top" "$@" 2>&1) || GU_RC=$?
}
gu_blocked() {        # $1 the captured output -> 0 when it failed because we could not write
  case "$1" in
    *"Permission denied"*|*"Read-only file system"*|*"Operation not permitted"*|*"unable to write"*) return 0 ;;
  esac
  return 1
}

ghq() {
  local out err rc
  err="$(mktemp "${TMPDIR:-/tmp}/gu.XXXXXX")"
  out=$(gh "$@" 2>"$err"); rc=$?
  if [ $rc -ne 0 ]; then
    local e; e=$(cat "$err")
    case "$e" in
      *x509*|*tls*|*TLS*|*"CONNECT tunnel"*|*proxy*|*"dial tcp"*|*"no such host"*)
        echo "gh: NET: GitHub unreachable from here (sandbox/proxy). Run it yourself: ! gu ${GU_CMDLINE:-...}" >&2 ;;
      *SAML*|*SSO*) echo "gh: SSO: token not authorized for this org -> /gu-gh-login" >&2 ;;
      *"not logged"*|*"token"*"invalid"*|*"HTTP 401"*|*"authentication"*) echo "gh: AUTH: gh login broken -> /gu-gh-login" >&2 ;;
      *"HTTP 404"*|*"Could not resolve"*|*"no pull requests found"*) echo "gh: NOTFOUND: ${e%%$'\n'*}" >&2 ;;
      *) echo "gh: ERROR: ${e%%$'\n'*}" >&2 ;;
    esac
    rm -f "$err"; return 3
  fi
  rm -f "$err"; printf '%s\n' "$out"
}
protected() {         # $1 slug, $2 branch -> yes|no|unknown
  local o
  if o=$(gh api "repos/$1/branches/$2" --jq '.protected' 2>/dev/null); then
    [ "$o" = true ] && echo yes || echo no
  else echo unknown; fi
}

# jq (gh --jq) helpers for statusCheckRollup arrays: ci -> pass|fail|pending|-, failing -> names
JQ_CI='def st: (.conclusion // .state // "");
def bad: st | IN("FAILURE","ERROR","CANCELLED","TIMED_OUT","ACTION_REQUIRED","STARTUP_FAILURE");
def ci: if length == 0 then "-" elif any(.[]; bad) then "fail"
  elif any(.[]; ((.status // "COMPLETED") != "COMPLETED") or (st | IN("PENDING","EXPECTED"))) then "pending" else "pass" end;
def failing: [.[] | select(bad) | (.name // .context)] | join(",");
def pending: [.[] | select(((.status // "COMPLETED") != "COMPLETED") or (st | IN("PENDING","EXPECTED"))) | (.name // .context)] | join(",");'

pr_url_parts() {      # PR url -> PR_SLUG=owner/name, PR_NUM
  PR_SLUG=$(echo "$1" | sed 's#https://github.com/##; s#/pull/.*##'); PR_NUM=${1##*/}
}
# GraphQL for a PR's review threads (vars o, r, n); callers pick fields with --jq
GQL_THREADS='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){
  reviewThreads(first:100){nodes{id isResolved isOutdated path line comments(first:20){totalCount nodes{databaseId author{login} body}}}}}}}'
pr_threads() {        # $1 slug, $2 number, rest: gh flags (e.g. --jq ...)
  local slug="$1" num="$2"; shift 2
  ghq api graphql -f query="$GQL_THREADS" -f o="${slug%/*}" -f r="${slug#*/}" -F n="$num" "$@"
}

pr_repo_args() {      # pass-through "--repo X" when given; sets REPO_ARGS array and PR_ARG
  REPO_ARGS=(); PR_ARG=""
  while [ $# -gt 0 ]; do
    case "$1" in --repo|-R) REPO_ARGS=(--repo "$2"); shift ;; *) PR_ARG="$1" ;; esac; shift
  done
}

# ---------- worktrees and merge state (shared with cmd/worktree.sh, cmd/br.sh) ----------
# Any toplevel of a repo lists every worktree of it, so these take a main checkout or
# any linked worktree. wt_merge_note is the kit's single answer to "is this branch's
# work already in the default branch": cmd/br.sh and cmd/worktree.sh must not diverge.

wt_main() {           # $1 any toplevel in the repo -> the main worktree path
  local here p
  if ! declare -F main_checkout_path >/dev/null 2>&1; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)" || die "worktree: cannot find libexec"
    # shellcheck source=lib/main-checkout.bash
    . "$here/lib/main-checkout.bash"
  fi
  p="$(main_checkout_path "$1")"
  [ -n "$p" ] || die "worktree: not a git repo: $1"
  printf '%s\n' "$p"
}

wt_checked_out() {    # $1 main, $2 branch -> path if that branch is checked out
  local main="$1" branch="$2" line path=""
  while IFS= read -r line; do
    case "$line" in
      worktree\ *) path=${line#worktree } ;;
      branch\ *) [ "$line" = "branch refs/heads/$branch" ] && { printf '%s\n' "$path"; return 0; } ;;
    esac
  done < <(git -C "$main" worktree list --porcelain 2>/dev/null)
  return 1
}

wt_fetch_from() {     # $1 main, $2 ref. Fetch only remote-tracking refs (origin/main).
  local main="$1" from="$2" remote br
  case "$from" in
    */*)
      remote=${from%%/*}
      br=${from#*/}
      G "$main" remote get-url "$remote" >/dev/null || return 0
      GIT_TERMINAL_PROMPT=0 git -C "$main" fetch --quiet "$remote" "$br" \
        || die "worktree: fetch $from failed (network/sandbox?)"
      ;;
  esac
}

wt_default_from() {   # $1 main -> start ref for a new branch. No network.
  local main="$1" def
  def=$(git -C "$main" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
  if [ -n "$def" ] && git -C "$main" rev-parse --verify --quiet "refs/remotes/origin/$def" >/dev/null; then
    printf '%s\n' "origin/$def"
    return 0
  fi
  def=$(git -C "$main" symbolic-ref --short HEAD 2>/dev/null || true)
  if [ -n "$def" ]; then printf '%s\n' "$def"; return 0; fi
  if git -C "$main" rev-parse --verify --quiet refs/heads/main >/dev/null; then
    printf '%s\n' main
    return 0
  fi
  die "worktree: pass --from; no default branch"
}

wt_default() {        # $1 main -> WT_DEF (default branch) and WT_DEFREF (origin/<def> when it exists)
  WT_DEF=$(git -C "$1" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##')
  [ -z "$WT_DEF" ] && WT_DEF=$(git -C "$1" symbolic-ref --short HEAD 2>/dev/null || true)
  WT_DEFREF=$WT_DEF
  if [ -n "$WT_DEF" ] && git -C "$1" rev-parse --verify --quiet "refs/remotes/origin/$WT_DEF" >/dev/null; then
    WT_DEFREF="origin/$WT_DEF"
  fi
}

wt_gh_prs() {         # $1 main, $2 out file: "<head branch> <head sha> <number> <OPEN|MERGED|CLOSED>" (newest first)
  if ! ( cd "$1" && ghq pr list --state all --limit 200 --json headRefName,headRefOid,number,state \
          --jq '.[] | "\(.headRefName) \(.headRefOid) \(.number) \(.state)"' ) >"$2"; then
    warn "worktree: GitHub lookup failed for $(basename "$1"); PRs and squash merges are not shown"
    : >"$2"
  fi
}

wt_pr_of() {          # $1 pr file, $2 branch, $3 state -> newest PR number in that state, or nothing
  [ -n "$1" ] && [ -s "$1" ] || return 0
  awk -v b="$2" -v st="$3" '$1 == b && $4 == st { print $3; exit }' "$1"
}

wt_merge_note() {     # $1 main, $2 branch, $3 file from wt_gh_prs or "" -> one merge note, or nothing
                      # $4, optional: judge this commit (origin's tip, say) instead of the local branch's.
  local main="$1" br="$2" ghf="$3" tip="${4:-}" b sha num st
  wt_default "$main"
  [ -n "$WT_DEF" ] && [ "$br" != "$WT_DEF" ] || return 0
  [ -n "$tip" ] || tip=$(git -C "$main" rev-parse --verify --quiet "refs/heads/$br") || return 0
  # A branch still at the default tip has no work of its own yet: not "merged".
  if [ "$tip" != "$(git -C "$main" rev-parse --verify --quiet "$WT_DEFREF")" ] \
      && git -C "$main" merge-base --is-ancestor "$tip" "$WT_DEFREF" 2>/dev/null; then
    echo merged; return 0
  fi
  if [ -n "$ghf" ] && [ -s "$ghf" ]; then
    while read -r b sha num st; do
      [ "$b" = "$br" ] && [ "$st" = MERGED ] || continue
      # The tip is the PR head, or behind it: everything local went into the PR.
      if [ "$sha" = "$tip" ] || git -C "$main" merge-base --is-ancestor "$tip" "$sha" 2>/dev/null; then
        echo "merged(#$num)"
      else
        echo "pr-merged(#$num)+local"
      fi
      return 0
    done <"$ghf"
  fi
  if git -C "$main" config "branch.$br.merge" >/dev/null 2>&1 \
      && ! git -C "$main" rev-parse --verify --quiet "refs/heads/$br@{u}" >/dev/null 2>&1; then
    echo upstream-gone
  fi
}

wt_lock_stale() {     # $1 main. A lock copied before the commondir fix does not cover linked worktrees.
  local top="$1" hook
  [ -n "$(lock_level "$top")" ] || return 0
  hook="$(lock_dir "$top")/hooks/reference-transaction"
  if [ -f "$hook" ] && ! grep -q commondir "$hook"; then
    warn "lock hook is old and does not cover linked worktrees; unlock and lock this repo again"
  fi
}

wt_is_merged() {      # $1 main, $2 branch, $3 pr file -> prints the merge note when the branch's work is merged
  local main="$1" br="$2" note
  note=$(wt_merge_note "$main" "$br" "$3")
  # A branch that was never pushed and is behind main has no commits of its own yet: not "merged".
  if [ "$note" = merged ] && ! git -C "$main" show-ref --verify --quiet "refs/remotes/origin/$br" \
      && ! git -C "$main" config "branch.$br.merge" >/dev/null 2>&1; then
    return 1
  fi
  case "$note" in merged|merged\(#*\)) echo "$note"; return 0 ;; esac
  return 1
}

# ---------- formatting ----------
kv() { printf '%s: %s\n' "$1" "${2:--}"; }
