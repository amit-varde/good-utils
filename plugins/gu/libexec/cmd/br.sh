# shellcheck shell=bash  # sourced by bin/gu, so no shebang of its own
#: br [--list|--switch|--create|--delete] [repo] [--repo R] - branch inventory, and safe switch/create/delete (the verbs also work positionally)
# The repo is a folder name under $WORK, a path, or omitted for the repo you are in.
# --repo R says the same thing; in THIS command --repo is a LOCAL repo, while in
# gu pr|prs|ci|threads --repo is a GitHub owner/name (it mirrors gh's own flag).
# A slug passed here is refused with that hint rather than guessed at.
#
# list [repo] [--repo R] [--base B] [--no-gh] [--all]
#   Branch inventory: kind|branch|ahead/behind|last commit|author|pr
#   Kinds: REMOTE_UNMERGED (on origin, ahead of base), LOCAL_MERGED (safe to delete with -d),
#   LOCAL_GONE (upstream deleted), LOCAL_UNPUSHED (commits on no remote), LOCAL_SQUASHED
#   (merged PR, not an ancestor). `gu branches` is the same command under its older name.
#   --all adds a `where` column (the worktree holding the branch) and the branches the kinds
#   above skip: LOCAL_CURRENT (checked out here), LOCAL_SYNCED (in step with its upstream),
#   DEFAULT (the base). A real kind always wins over LOCAL_CURRENT, so a merged branch you
#   are standing on still reads LOCAL_MERGED and `where` says it is checked out. On a
#   REMOTE_UNMERGED row, `where` is about the local branch of the same name, if there is one.
# switch <branch> [repo] [--repo R]
#   Moves HEAD in the repo's own checkout. Uncommitted changes come along, as plain
#   `git switch` does, and are reported; when git refuses to carry them, so does this.
#   A branch that exists only on one remote is created as a local branch tracking it.
#   Refuses: a branch another worktree holds, a locked repo, an operation in progress.
# create <branch> [repo] [--repo R] [--from REF] [--no-switch] [--claude]
#   New branch from origin/<default> (--from overrides), checked out unless --no-switch.
#   --no-track always: a branch cut from origin/main must not track main, or a later bare
#   `git push` would target main. Never pushes - that is /gu-git-push, which also checks the README.
#   Refuses claude/* without --claude: Claude Code desktop sessions own that namespace and
#   track those branches by worktree path.
# delete <branch>... [repo] [--repo R] [--base B] [--remote] [--yes] [--force]
#   action|branch|kind|detail per branch. Deletes a local branch only when its work is
#   provably in the default branch - an ancestor of it, or the head of a merged PR. That is
#   the same rule and the same code (wt_merge_note) `gu worktree remove --delete-branch`
#   uses, including its reason for reaching for -D: -d cannot see a squash merge.
#   Anything unproven is kept until --force (or -f, which answers --yes too but never
#   supplies --remote). --remote also deletes it on origin and needs
#   --yes; it is refused for a protected branch and for one with an open PR, because
#   deleting a PR's head branch closes the PR.
#   --remote needs the same proof for origin's branch, asked of origin itself rather than
#   the tracking ref: it can hold commits the local branch lacks, or have no local branch.
#   Without the proof the row reads kept|<b>|remote-unmerged and NEITHER half is deleted
#   until --force. Neither is deleted either when origin cannot be read. Every remote
#   delete prints a `recover:` line, the push that puts the branch back from this clone
#   (until git gc prunes the commit). The delete carries a lease on the commit that was
#   checked, so a push that lands in between makes origin refuse it.
#   The local branch goes first. If origin then refuses its half, the REFUSED row says the
#   local branch was deleted and the remote one was not, and a `recover:` line gives the
#   command that puts the local branch back. Running the same delete again, once origin
#   allows it, removes the remote half.
#   Never the default branch, the branch HEAD is on, or one a worktree holds.
# Exit: 0 done, 1 bad usage, 2 refused or kept (that branch is unchanged, except the
# half-done --remote delete above), 4 needs the user (sandbox).
# Read-only except switch, create and delete.
#
# No config file. The base branch comes from git (origin/HEAD) and protection from GitHub,
# so a config listing either would drift from the real source of truth; --base and --from
# cover the one-off cases. If a knob is ever needed, it belongs in `git config gu.br.*`
# read with `G "$top" config` - per repo, no new file, no parser in a bash 3.2 kit.

BR_HINT="(sandbox? run it yourself: ! gu $GU_CMDLINE)"

# ---------- shared ----------

br_resolve() {        # $1 repo name, path or empty; $2 verb -> toplevel. Dies on a GitHub slug.
  local r="${1:-}" v="${2:-list}" t
  if [ -z "$r" ]; then resolve_repo ""; return; fi
  if t=$(try_repo "$r"); then printf '%s\n' "$t"; return 0; fi
  case "$r" in
    */*) die "br $v: --repo takes a local repo (a name under \$WORK, or a path), not owner/name. owner/name is gu pr|prs|ci|threads. Did you mean: gu br $v ${r##*/}" ;;
  esac
  resolve_repo "$r"
}

br_slug_hint() {      # $1 verb. -R is gh's spelling of a GitHub repo, not a local one.
  die "br $1: -R is the GitHub --repo of gu pr|prs|ci|threads. For a local repo: gu br $1 ... --repo <name|path>"
}

# lib.sh owns these three (gu push and gu worktree act on refs the same way); the local
# names stay, so every call below reads as it did.
br_precheck() { gu_precheck_refs "$1"; }
br_git()      { gu_git "$@"; BR_OUT=$GU_OUT; BR_RC=$GU_RC; }
br_blocked()  { gu_blocked "$1"; }

# ---------- list ----------

br_list() {
  local repo="" base="" usegh=1 all=0 top main wtmap=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) base="${2:-}"; shift ;;
      --base=*) base=${1#*=} ;;
      --no-gh) usegh=0 ;;
      --all) all=1 ;;
      --repo) repo="${2:-}"; shift ;;
      --repo=*) repo=${1#*=} ;;
      -R) br_slug_hint list ;;
      -*) die "br list: unknown option $1" ;;
      *) repo="$1" ;;
    esac
    shift
  done
  top=$(br_resolve "$repo" list) || exit 1
  [ -n "$base" ] || base=$(default_branch "$top")
  local prs=""
  [ "$usegh" = 1 ] && prs=$(cd "$top" && ghq pr list --state all --limit 200 --json headRefName,number,state --jq '.[] | "\(.headRefName) #\(.number) \(.state)"' 2>/dev/null)
  prof() { printf '%s\n' "$prs" | awk -v b="$1" '$1==b {print $2" "$3; exit}'; }
  if [ "$all" = 1 ]; then
    main=$(wt_main "$top") || exit 1
    # One `git worktree list` for the whole table, not one per branch.
    wtmap=$(G "$main" worktree list --porcelain | awk '
      /^worktree /                { p = substr($0, 10) }
      /^branch refs\/heads\//     { print substr($0, 19) "|" p }')
  fi
  brwhere() { printf '%s\n' "$wtmap" | awk -F'|' -v b="$1" '$1==b {print $2; exit}'; }
  wcol() {              # the trailing |<where> cell, or nothing without --all
    [ "$all" = 1 ] || return 0
    local w; w=$(brwhere "$1"); printf '|%s' "${w:--}"
  }
  if [ "$all" = 1 ]; then
    echo "kind|branch|ahead/behind|last commit|author|pr|where"
  else
    echo "kind|branch|ahead/behind|last commit|author|pr"
  fi
  G "$top" for-each-ref --sort=-committerdate refs/remotes/origin --format='%(refname:lstrip=3)|%(committerdate:relative)|%(authorname)' |
  while IFS='|' read -r b when who; do
    case "$b" in HEAD|"$base") continue ;; esac
    local ab; ab=$(behind_ahead "$top" "origin/$base" "origin/$b"); [ "${ab#*/}" = 0 ] && continue
    echo "REMOTE_UNMERGED|$b|${ab#*/}/${ab%/*}|$when|$who|$(prof "$b")$(wcol "$b")"
  done
  local cur; cur=$(branch "$top")
  G "$top" for-each-ref refs/heads --format='%(refname:short)|%(upstream:short)|%(upstream:track)|%(committerdate:relative)|%(authorname)' |
  while IFS='|' read -r b up track when who; do
    if [ "$b" = "$base" ]; then
      [ "$all" = 1 ] || continue
      echo "DEFAULT|$b|$(behind_ahead "$top" "origin/$base" "$b" | awk -F/ '{print $2"/"$1}')|$when|$who|$(prof "$b")$(wcol "$b")"
      continue
    fi
    local k="" p; p=$(prof "$b")
    if G "$top" merge-base --is-ancestor "$b" "origin/$base"; then k=LOCAL_MERGED
    elif [ "$track" = "[gone]" ]; then k=LOCAL_GONE
    elif case "$p" in *MERGED*) true ;; *) false ;; esac; then k=LOCAL_SQUASHED
    elif [ "$(G "$top" rev-list --count "$b" --not --remotes)" != 0 ]; then k=LOCAL_UNPUSHED
    fi
    # --all also lists the branches no kind above claims. A real kind still wins, so a
    # merged branch you are standing on reads LOCAL_MERGED and `where` says it is checked out.
    if [ -z "$k" ] && [ "$all" = 1 ]; then
      if [ "$b" = "$cur" ]; then k=LOCAL_CURRENT; else k=LOCAL_SYNCED; fi
    fi
    [ -n "$k" ] && echo "$k|$b|$(behind_ahead "$top" "origin/$base" "$b" | awk -F/ '{print $2"/"$1}')|$when|$who|$p$(wcol "$b")"
  done
}

# ---------- switch ----------

br_switch() {
  local repo="" b="" top main cur where up ab n nu rem="" hits="" r
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:-}"; shift ;;
      --repo=*) repo=${1#*=} ;;
      -R) br_slug_hint switch ;;
      -*) die "br switch: unknown option $1" ;;
      *)
        if [ -z "$b" ]; then b=$1
        elif [ -z "$repo" ]; then repo=$1
        else die "br switch: unexpected argument $1"
        fi ;;
    esac
    shift
  done
  [ -n "$b" ] || die "usage: gu br switch <branch> [repo] [--repo R]"
  top=$(br_resolve "$repo" switch) || exit 1
  main=$(wt_main "$top") || exit 1
  cur=$(branch "$top")
  if [ "$cur" = "$b" ]; then
    echo "on: $b"
    kv repo "$(basename "$top")"
    return 0
  fi
  br_precheck "$top"
  if where=$(wt_checked_out "$main" "$b"); then
    echo "REFUSED: $b is checked out at $where"
    echo "next: cd $where, or /gu-git-worktree for a worktree of your own"
    exit 2
  fi
  n=$(n_dirty "$top"); nu=$(n_untracked "$top")
  if G "$top" show-ref --verify --quiet "refs/heads/$b"; then
    br_git "$top" switch "$b"
  else
    for r in $(G "$top" remote); do
      G "$top" show-ref --verify --quiet "refs/remotes/$r/$b" && hits="$hits $r"
    done
    set -- $hits
    if [ $# -eq 0 ]; then
      echo "REFUSED: no branch $b here or on any remote"
      echo "next: gu br create $b, or gu br list --all to see what there is"
      exit 2
    fi
    if [ $# -gt 1 ]; then
      echo "REFUSED: $b is on more than one remote:$hits"
      echo "next: git -C $top switch --track <remote>/$b"
      exit 2
    fi
    rem=$1
    br_git "$top" switch --track "$rem/$b"
  fi
  if [ "$BR_RC" != 0 ]; then
    if br_blocked "$BR_OUT"; then
      echo "NEEDS_USER: cannot write in $top $BR_HINT"
      printf '%s\n' "$BR_OUT" | sed 's/^/  /'
      exit 4
    fi
    echo "REFUSED: git would not switch to $b"
    printf '%s\n' "$BR_OUT" | sed 's/^/  /'
    if [ "$n" != 0 ]; then
      echo "next: commit your changes (/gu-git-push), or work on $b in a worktree (/gu-git-worktree)"
    fi
    exit 2
  fi
  [ -n "$rem" ] && echo "created: $b (tracking $rem/$b)"
  echo "switched: $b"
  kv repo "$(basename "$top")"
  kv from "$cur"
  kv to "$b"
  up=$(upstream "$top")
  if [ "$up" = - ]; then
    kv upstream "none (first push needs -u)"
  else
    kv upstream "$up"
    ab=$(behind_ahead "$top" '@{u}' HEAD)
    kv behind/ahead "$ab"
  fi
  kv tree "$n changed, $nu untracked"
  [ "$n" != 0 ] && echo "note: $n uncommitted file(s) carried over"
  case "$cur" in
    DETACHED@*) echo "recover: git -C $top switch --detach ${cur#DETACHED@}" ;;
  esac
  return 0
}

# ---------- create ----------

br_create() {
  local repo="" b="" from="" noswitch=0 claude=0 top main cur start sha where extra r
  while [ $# -gt 0 ]; do
    case "$1" in
      --from) from="${2:-}"; shift ;;
      --from=*) from=${1#*=} ;;
      --no-switch) noswitch=1 ;;
      --claude) claude=1 ;;
      --repo) repo="${2:-}"; shift ;;
      --repo=*) repo=${1#*=} ;;
      -R) br_slug_hint create ;;
      -*) die "br create: unknown option $1" ;;
      *)
        if [ -z "$b" ]; then b=$1
        elif [ -z "$repo" ]; then repo=$1
        else die "br create: unexpected argument $1"
        fi ;;
    esac
    shift
  done
  [ -n "$b" ] || die "usage: gu br create <branch> [repo] [--repo R] [--from REF] [--no-switch]"
  # Before check-ref-format, which would read a leading - as an option of its own.
  case "$b" in
    -*) die "br create: a branch name must not start with '-': $b" ;;
  esac
  if [ "$b" = HEAD ]; then die "br create: HEAD is not a branch name"; fi
  top=$(br_resolve "$repo" create) || exit 1
  main=$(wt_main "$top") || exit 1
  G "$top" check-ref-format --branch "$b" >/dev/null || die "br create: not a valid branch name: $b"
  wt_default "$main"
  [ "$b" = "$WT_DEF" ] && die "br create: $b is this repository's default branch"
  case "$b" in
    claude/*)
      [ "$claude" = 1 ] || die "br create: claude/* is where Claude Code desktop sessions put their own branches, and the app tracks them by worktree path. Pick another name, or pass --claude if you mean it" ;;
  esac
  if G "$top" show-ref --verify --quiet "refs/heads/$b"; then
    sha=$(G "$top" rev-parse --short "refs/heads/$b")
    extra=""
    where=$(wt_checked_out "$main" "$b") && extra=", checked out at $where"
    echo "REFUSED: branch $b already exists ($sha$extra)"
    echo "next: gu br switch $b, or pick another name"
    exit 2
  fi
  for r in $(G "$top" remote); do
    if G "$top" show-ref --verify --quiet "refs/remotes/$r/$b"; then
      echo "REFUSED: $r/$b already exists on the remote"
      echo "next: gu br switch $b, which creates a local branch tracking it"
      exit 2
    fi
  done
  br_precheck "$top"
  cur=$(branch "$top")
  if [ -n "$from" ]; then
    wt_fetch_from "$main" "$from"
    start=$from
  else
    start=$(wt_default_from "$main") || exit 1
  fi
  G "$top" rev-parse --verify --quiet "$start" >/dev/null || die "br create: no such start point: $start"
  sha=$(G "$top" rev-parse --short "$start")
  # --no-track always: tracking origin/<default> would make a later bare `git push`
  # target the default branch instead of this one.
  if [ "$noswitch" = 1 ]; then
    br_git "$top" branch --no-track "$b" "$start"
  else
    br_git "$top" switch --no-track -c "$b" "$start"
  fi
  if [ "$BR_RC" != 0 ]; then
    if br_blocked "$BR_OUT"; then
      echo "NEEDS_USER: cannot write in $top $BR_HINT"
      printf '%s\n' "$BR_OUT" | sed 's/^/  /'
      exit 4
    fi
    echo "REFUSED: git would not create $b"
    printf '%s\n' "$BR_OUT" | sed 's/^/  /'
    exit 2
  fi
  echo "created: $b (from $start $sha)"
  kv repo "$(basename "$top")"
  kv upstream "none (first push needs -u)"
  if [ "$noswitch" = 1 ]; then
    kv head "$cur (unchanged)"
    kv next "gu br switch $b"
  else
    kv head "$b"
    kv next "commit, then /gu-git-push"
  fi
  return 0
}

# ---------- delete ----------

br_row() {            # action|branch|kind|detail
  printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "$4"
}

br_remote_tip() {     # $1 top, $2 branch -> BR_TIP: origin's SHA for it, empty when origin has none.
                      # Asks origin itself, because the tracking ref can be stale either way.
                      # Returns 1, with git's words in BR_OUT, when origin cannot be read.
  local url
  BR_TIP=""
  # The push URL: that is the repository a delete would change. No origin means nothing there.
  url=$(G "$1" remote get-url --push origin) || return 0
  br_git "$1" ls-remote "$url" "refs/heads/$2"
  [ "$BR_RC" = 0 ] || return 1
  BR_TIP=$(printf '%s\n' "$BR_OUT" | awk -v r="refs/heads/$2" '$2 == r { print $1; exit }')
}

br_first_line() {     # $1 git output -> its first line, safe to put in a table cell
  printf '%s\n' "$1" | head -1 | sed -e 's/|/ /g' -e 's/[[:space:]]*$//'
}

br_delete() {
  local repo="" base="" remote=0 yes=0 force=0 names="" top main cur sl ghf ghloaded=0
  local b note proven localgone kind why where ahead p opr sha rsha rahead err ndel=0 nkept=0 refused=0 unknown=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) base="${2:-}"; shift ;;
      --base=*) base=${1#*=} ;;
      --remote) remote=1 ;;
      --yes) yes=1 ;;
      --force) force=1 ;;
      --repo) repo="${2:-}"; shift ;;
      --repo=*) repo=${1#*=} ;;
      -R) br_slug_hint delete ;;
      -*) die "br delete: unknown option $1" ;;
      # A git branch name cannot contain a space, so a space-separated list is safe.
      *) names="$names $1" ;;
    esac
    shift
  done
  # A trailing argument that names a repo is the repo, but only when a branch was named
  # too, and only the last one: deciding per argument could eat a branch in the middle.
  if [ -z "$repo" ]; then
    set -- $names
    if [ $# -gt 1 ] && try_repo "${!#}" >/dev/null 2>&1; then
      repo=${!#}
      names=""
      while [ $# -gt 1 ]; do names="$names $1"; shift; done
    fi
  fi
  [ -n "$names" ] || die "usage: gu br delete <branch>... [repo] [--repo R] [--remote --yes] [--force]"
  # -f is "don't ask me": it answers --yes and takes --force. It never supplies --remote,
  # which picks a target (the branch on origin, for everyone) rather than answering anything.
  if gu_force; then yes=1; force=1; fi
  if [ "$remote" = 1 ] && [ "$yes" = 0 ]; then
    die "br delete: --remote also needs --yes; it deletes the branch on origin for everyone"
  fi
  top=$(br_resolve "$repo" delete) || exit 1
  main=$(wt_main "$top") || exit 1
  cur=$(branch "$top")
  wt_default "$main"
  [ -n "$base" ] && WT_DEFREF=$base
  br_precheck "$top"
  [ -n "$WT_DEFREF" ] || die "br delete: no default branch here; pass --base"
  ghf=$(mktemp "${TMPDIR:-/tmp}/gu.XXXXXX") || die "br delete: cannot create a temp file"
  sl=$(slug "$top")
  # GitHub is asked once, and only when a local check cannot settle a branch on its own.
  br_ghf() {
    [ "$ghloaded" = 1 ] && return 0
    ghloaded=1
    wt_gh_prs "$main" "$ghf"
  }
  echo "action|branch|kind|detail"
  for b in $names; do
    if [ "$b" = "$WT_DEF" ]; then
      br_row REFUSED "$b" default "this repository's default branch"; refused=1; continue
    fi
    if [ "$b" = "$cur" ]; then
      br_row REFUSED "$b" current "checked out here; switch away first"; refused=1; continue
    fi
    if where=$(wt_checked_out "$main" "$b"); then
      br_row REFUSED "$b" worktree "checked out at $where"; refused=1; continue
    fi
    if [ "$remote" = 1 ]; then
      p=$(protected "$sl" "$b")
      if [ "$p" = yes ]; then
        br_row REFUSED "$b" protected "branch protection on $sl"; refused=1; continue
      fi
      [ "$p" = unknown ] && unknown=1
      br_ghf
      opr=$(wt_pr_of "$ghf" "$b" OPEN)
      if [ -n "$opr" ]; then
        br_row REFUSED "$b" "open-pr(#$opr)" "deleting a PR head branch closes the PR"; refused=1; continue
      fi
    fi
    localgone=1
    if ! G "$top" show-ref --verify --quiet "refs/heads/$b"; then
      if [ "$remote" = 1 ] && G "$top" show-ref --verify --quiet "refs/remotes/origin/$b"; then
        localgone=0; kind=remote-only; why="origin only; there was no local branch"
      else
        br_row REFUSED "$b" missing "no local branch of that name"; refused=1; continue
      fi
    else
      ahead=$(G "$top" rev-list --count "$WT_DEFREF..$b")
      note=$(wt_merge_note "$main" "$b" "")
      case "$note" in
        merged|merged\(#*\)) ;;
        *) br_ghf; note=$(wt_merge_note "$main" "$b" "$ghf") ;;
      esac
      proven=0
      case "$note" in merged|merged\(#*\)) proven=1 ;; esac
      # A branch with no commits of its own past the base is an ancestor of it, which is
      # `git branch -d`'s own definition of safe. wt_merge_note calls that "no work yet"
      # and returns nothing, so say it here rather than demanding --force for nothing.
      if [ "$proven" = 0 ] && [ "$ahead" = 0 ]; then proven=1; note=merged; fi
      if [ "$proven" = 0 ] && [ "$force" = 0 ]; then
        br_row kept "$b" "${note:-unmerged}" "$ahead commit(s) not in $WT_DEFREF; --force to delete anyway"
        G "$top" log --oneline -10 "$WT_DEFREF..$b" | sed -e 's/|/ /g' -e 's/^/  /'
        # Exit 2 as well: a branch the caller asked for is still there.
        nkept=$((nkept + 1)); refused=1; continue
      fi
      kind=${note:-unmerged}
      if [ "$proven" = 1 ]; then
        why=local
      else
        why="local (--force: $ahead commit(s) not in $WT_DEFREF)"
      fi
    fi
    # Origin's half is checked before either half is deleted: its branch can hold commits
    # the local one lacks, and a branch that is only on origin was never checked above.
    rsha=""; rahead=0
    if [ "$remote" = 1 ]; then
      if ! br_remote_tip "$top" "$b"; then
        br_row REFUSED "$b" remote "cannot read origin, nothing deleted: $(br_first_line "$BR_OUT")"
        refused=1; continue
      fi
      rsha=$BR_TIP
      if [ -z "$rsha" ] && [ "$localgone" = 0 ]; then
        br_row REFUSED "$b" missing "no local branch, and origin no longer has it; git fetch --prune clears the stale ref"
        refused=1; continue
      fi
    fi
    if [ -n "$rsha" ]; then
      # The commit has to be here to be judged, and for the recover: line to work later.
      if ! G "$top" cat-file -e "$rsha^{commit}"; then
        br_git "$top" fetch --quiet --no-tags origin "refs/heads/$b"
        if ! G "$top" cat-file -e "$rsha^{commit}"; then
          br_row REFUSED "$b" remote "cannot fetch origin's commit ${rsha:0:7}, nothing deleted: $(br_first_line "$BR_OUT")"
          refused=1; continue
        fi
      fi
      if ! G "$top" merge-base --is-ancestor "$rsha" "$WT_DEFREF"; then
        br_ghf
        case "$(wt_merge_note "$main" "$b" "$ghf" "$rsha")" in
          merged|merged\(#*\)) ;;
          *) rahead=$(G "$top" rev-list --count "$WT_DEFREF..$rsha") ;;
        esac
      fi
      if [ "$rahead" != 0 ] && [ "$force" = 0 ]; then
        br_row kept "$b" remote-unmerged "origin/$b is at $(G "$top" rev-parse --short "$rsha"), $rahead commit(s) not in $WT_DEFREF; nothing deleted; --force to delete anyway"
        G "$top" log --oneline -10 "$WT_DEFREF..$rsha" | sed -e 's/|/ /g' -e 's/^/  /'
        nkept=$((nkept + 1)); refused=1; continue
      fi
    fi
    if [ "$localgone" = 1 ]; then
      # Read before the delete: the recover: line needs it if origin then refuses its half.
      sha=$(G "$top" rev-parse "refs/heads/$b")
      # -d first, so an ordinary merge takes the safe path and git has the last word.
      br_git "$top" branch -d "$b"
      if [ "$BR_RC" != 0 ]; then
        # -d cannot see a squash merge, and refuses a branch the user chose to force.
        # Reaching for -D here is the same rule, and the same reason, as wt_remove.
        br_git "$top" branch -D "$b"
      fi
      if [ "$BR_RC" != 0 ]; then
        if br_blocked "$BR_OUT"; then
          br_row REFUSED "$b" sandbox "cannot write; run: ! gu $GU_CMDLINE"; refused=1; continue
        fi
        br_row REFUSED "$b" "$kind" "git refused: $(printf '%s' "$BR_OUT" | head -1)"; refused=1; continue
      fi
    fi
    if [ "$remote" = 1 ]; then
      if [ -z "$rsha" ]; then
        br_row deleted "$b" "$kind" "$why; nothing on origin"
      else
        # The lease deletes the branch only if it is still at the commit checked above.
        br_git "$top" push "--force-with-lease=refs/heads/$b:$rsha" origin ":refs/heads/$b"
        if [ "$BR_RC" != 0 ]; then
          case "$BR_OUT" in
            *"(stale info)"*) err="the branch moved after it was checked; run the delete again" ;;
            *) err=$(br_first_line "$BR_OUT") ;;
          esac
          if [ "$localgone" = 1 ]; then
            # The local half has already happened, so say so and how to undo it. %q, because
            # a path may hold spaces and a branch name may hold shell metacharacters.
            br_row REFUSED "$b" remote "local deleted (was $(G "$top" rev-parse --short "$sha")), remote NOT deleted; origin refused: $err"
            printf 'recover: git -C %q branch %q %s\n' "$top" "$b" "$sha"
          else
            br_row REFUSED "$b" remote "no local branch, remote NOT deleted; origin refused: $err"
          fi
          refused=1; continue
        fi
        if [ "$localgone" = 1 ]; then
          why="$why+remote"
        fi
        if [ "$rahead" != 0 ]; then
          why="$why (--force: $rahead commit(s) on origin not in $WT_DEFREF)"
        fi
        br_row deleted "$b" "$kind" "$why"
        printf 'recover: git -C %q push origin %q\n' "$top" "$rsha:refs/heads/$b"
      fi
    else
      br_row deleted "$b" "$kind" "$why"
    fi
    ndel=$((ndel + 1))
  done
  rm -f "$ghf"
  kv deleted "$ndel"
  kv kept "$nkept"
  [ "$unknown" = 1 ] && echo "note: branch protection could not be read for $sl (no access, or gh unreachable)"
  [ "$refused" = 1 ] && exit 2
  return 0
}

main() {
  gu_subcmd list "list switch create delete" "$@"
  set -- ${GU_SUBARGS[@]+"${GU_SUBARGS[@]}"}
  case "$GU_SUB" in
    list) br_list "$@" ;;
    switch) br_switch "$@" ;;
    create) br_create "$@" ;;
    delete) br_delete "$@" ;;
  esac
}
