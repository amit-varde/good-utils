#!/usr/bin/env bash
# =============================================================================
# File:        tools/gh_ruleset.sh
# =============================================================================
#
# DESCRIPTION: Install GitHub repository rulesets from gh/branchset_rules.yaml
#   Rulesets replace legacy branch protection: layered rules over branches,
#   tags and pushes. This applies them BY NAME, so governance is a file in the
#   repo rather than a hand-edited page in the GitHub UI, and the same posture
#   can be reproduced on a fork or audited in a review.
#
#   NOT an INSTALL_ORDER tool installer, despite living in tools/. It installs
#   nothing on this machine. `tools/install.sh` neither knows nor runs it; the
#   per-tool installers are the tools/install_<name>.sh files (docs/setup.md).
#
#   Only the rulesets you name are touched. --enable creates or updates them,
#   --disable deletes them, and a ruleset on the repo that this config does not
#   mention is left exactly as it is - nothing here reconciles a repo down to
#   the file, because that would delete what someone added in the UI for a
#   reason this file cannot know.
#
# ARGUMENTS:
#   Nothing to do by default: a run with no action prints --list.
#
# OPTIONS:
#       --repo TARGET   The repo to act on: owner/name, a GitHub URL, or a
#                       local path. Default: the repo holding $PWD
#       --enable NAME…  Create or update these rulesets from the config. An
#                       update replaces the live ruleset with the config's, so
#                       read REQUIRED STATUS CHECKS below first
#       --enable-all    Every ruleset in the config
#       --disable NAME… Delete these rulesets from the repo
#       --disable-all   Delete every ruleset the config names
#       --list          The config's rulesets, and whether each is on the repo
#       --show NAME     Print the JSON payload for one ruleset; contact nobody
#       --conf FILE     Config to read (default: gh/branchset_rules.yaml beside
#                       this script's checkout)
#   -n, --dry-run       Print the method, endpoint and JSON; change nothing
#   -y, --yes           Accept every prompt
#   -h, --help          Show this help
#
# REQUIRED STATUS CHECKS:
#   status_checks_integration_id, a key of a ruleset in the config, is the
#   numeric id of the one GitHub App whose results satisfy that ruleset's
#   status_checks. Without it, a status of the same name from any app or anyone
#   with write access satisfies them. GitHub Actions is 15368 on github.com. To
#   read the id behind each check:
#     gh api repos/OWNER/REPO/commits/BRANCH/check-runs \
#       --jq '.check_runs[] | "\(.app.id) \(.app.slug) \(.name)"'
#
#   A config without the key works as before: only the check names are sent.
#   Updating a ruleset replaces its whole check list, so that REMOVES an app
#   pin the live ruleset has. One app per ruleset: checks reported by two apps
#   go in two rulesets.
#
# ENVIRONMENT:
#   GH_RULESET_CONF  Config path. Overridden by --conf. Default: the
#                    gh/branchset_rules.yaml beside this script's checkout -
#                    deliberately not $BU, which is a login-shell variable that
#                    can point at a different checkout entirely.
#
# EXIT CODES:
#   0 - Done, nothing to do, or the user declined
#   1 - A ruleset could not be applied, or the config could not be read
#   2 - Bad usage, or a ruleset name that is not in the config
#
# USAGE:
#   ./tools/gh_ruleset.sh --list
#   ./tools/gh_ruleset.sh --enable-all --dry-run
#   ./tools/gh_ruleset.sh --enable default_branch release_tags
#   ./tools/gh_ruleset.sh --repo some-owner/some-repo --enable-all
#   ./tools/gh_ruleset.sh --disable naming_conventions
#
# OTHER:
#   How it fails. Each ruleset is applied on its own. One that GitHub refuses
#   is reported with the endpoint and GitHub's own message, and the remaining
#   rulesets still run; the closing summary names what landed and what did not,
#   and the exit status is 1. Not every rule is available on every repo - push
#   rulesets are organization-owned repos only - and that refusal is reported
#   rather than hidden.
#
#   How it recovers. There is no local state and nothing to roll back: a
#   ruleset either exists on GitHub or it does not. Applying by name is
#   create-or-update, so an interrupted run is finished by repeating it, and a
#   repeat of a finished run changes nothing.
#
#   What it leaves behind. Only rulesets on the target repo, which `--list`
#   shows and `--disable` removes. Nothing is written to this machine.
# =============================================================================
set -uo pipefail

_SELF="${BASH_SOURCE[0]:-$0}"
_SELF="$(realpath "$_SELF" 2>/dev/null || printf '%s' "$_SELF")"
ENV_DIR="$(cd "$(dirname "$_SELF")/.." && pwd)" || { printf 'ERROR: cannot locate the checkout holding this script\n' >&2; exit 1; }
[ -f "$ENV_DIR/lib/common.bash" ] || { printf 'ERROR: %s/lib/common.bash not found; run this from an env checkout\n' "$ENV_DIR" >&2; exit 1; }
# shellcheck source=../lib/common.bash
source "$ENV_DIR/lib/common.bash"
# shellcheck source=../lib/gh-conf.bash
source "$ENV_DIR/lib/gh-conf.bash"
handle_help "$@"

# confirm() and ask() read these with no default, and setup_env_main - which
# sets them - is never reached from here.
ASSUME_YES=0
HAVE_TTY=0
if [ -r /dev/tty ] && { : </dev/tty; } 2>/dev/null; then HAVE_TTY=1; fi

usage_err() { err "$*"; printf 'Try: %s --help\n' "$(basename "$_SELF")" >&2; exit 2; }

TMP_BASE="${TMPDIR:-/tmp}"; TMP_BASE="${TMP_BASE%/}"
WORK_TMP="$(mktemp -d "$TMP_BASE/gh-ruleset.XXXXXX")" || die "cannot create a temp dir"
trap 'rm -rf "$WORK_TMP"' EXIT

# ---- arguments --------------------------------------------------------------
CONF="${GH_RULESET_CONF:-$ENV_DIR/gh/branchset_rules.yaml}"
TARGET=""
ACTION=""
SHOW_NAME=""
DRY=0
NAMES=()

# A name list ends at the next flag, so "--enable a b --dry-run" works and
# "--enable" with nothing after it is a usage error rather than a silent no-op.
take_names() {
    local got=0
    while [ $# -gt 0 ]; do
        case "$1" in -*) break ;; esac
        NAMES+=("$1"); got=$((got + 1)); shift
    done
    TOOK=$got
}

while [ $# -gt 0 ]; do
    case "$1" in
        --repo)        [ $# -ge 2 ] || usage_err "--repo needs a repo"; TARGET="$2"; shift ;;
        --conf)        [ $# -ge 2 ] || usage_err "--conf needs a file"; CONF="$2"; shift ;;
        --show)        [ $# -ge 2 ] || usage_err "--show needs a ruleset name"
                       [ -z "$ACTION" ] || usage_err "only one action at a time (got --$ACTION and --show)"
                       ACTION="show"; SHOW_NAME="$2"; shift ;;
        --enable)      [ -z "$ACTION" ] || usage_err "only one action at a time (got --$ACTION and --enable)"
                       ACTION="enable"; shift
                       take_names "$@"; [ "$TOOK" -gt 0 ] || usage_err "--enable needs at least one ruleset name (or use --enable-all)"
                       shift "$TOOK"; continue ;;
        --disable)     [ -z "$ACTION" ] || usage_err "only one action at a time (got --$ACTION and --disable)"
                       ACTION="disable"; shift
                       take_names "$@"; [ "$TOOK" -gt 0 ] || usage_err "--disable needs at least one ruleset name (or use --disable-all)"
                       shift "$TOOK"; continue ;;
        --enable-all)  [ -z "$ACTION" ] || usage_err "only one action at a time (got --$ACTION and --enable-all)"
                       ACTION="enable-all" ;;
        --disable-all) [ -z "$ACTION" ] || usage_err "only one action at a time (got --$ACTION and --disable-all)"
                       ACTION="disable-all" ;;
        --list)        [ -z "$ACTION" ] || usage_err "only one action at a time (got --$ACTION and --list)"
                       ACTION="list" ;;
        -n|--dry-run)  DRY=1 ;;
        -y|--yes)      ASSUME_YES=1 ;;
        -h|--help)     show_help "$_SELF"; exit 0 ;;
        *)             usage_err "Unknown option: $1" ;;
    esac
    shift
done
[ -n "$ACTION" ] || ACTION="list"

# ---- the config -------------------------------------------------------------
# Flattened once, up front: every later read is a lookup in this file rather
# than a re-parse, and a typo anywhere in the config stops the run here, before
# anything has been sent to GitHub.
FLAT="$WORK_TMP/conf.flat"
gh_conf_flat "$CONF" > "$FLAT" || exit 1

CONF_NAMES=()
while IFS= read -r line; do [ -n "$line" ] && CONF_NAMES+=("$line"); done < <(gh_conf_sections "$CONF")
[ "${#CONF_NAMES[@]}" -gt 0 ] || die "$CONF defines no rulesets"

in_conf() {
    local n
    for n in "${CONF_NAMES[@]}"; do [ "$n" = "$1" ] && return 0; done
    return 1
}

# ---- the JSON payload -------------------------------------------------------
# One awk program builds every payload, so the mapping from this config's keys
# to the GitHub rulesets API lives in exactly one place and the accepted key
# set is enforced rather than assumed. An unknown key is an ERROR: a ruleset
# that silently dropped "delteion: true" is a branch that only looks protected.
#
# Escaping is done character by character through concatenation, not gsub:
# gsub's replacement text has its own escapes for \ and &, and a pattern like
# '^(feat|fix)\(.+\): .+' is exactly the value that gets that wrong.
# ruleset_payload NAME FLAT_FILE: builds the JSON for one ruleset. Messages
# name $CONF, the file the user wrote, not the flattened copy they never saw.
ruleset_payload() {
    awk -F'\t' -v name="$1" -v conf="$CONF" '
        function fail(msg) {
            printf("%s: ruleset \"%s\": %s\n", conf, name, msg) > "/dev/stderr"
            bad = 1
            exit 3
        }
        function esc(s,   i, c, n, out) {
            out = ""; n = length(s)
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (c == "\\")      out = out "\\\\"
                else if (c == "\"") out = out "\\\""
                else if (c == "\n") out = out "\\n"
                else if (c == "\r") out = out "\\r"
                else if (c == "\t") out = out "\\t"
                else if (c in ord && ord[c] < 32) out = out sprintf("\\u%04x", ord[c])
                else out = out c
            }
            return out
        }
        function q(s) { return "\"" esc(s) "\"" }
        # A boolean is true, false, or a typo. A typo must never read as off.
        function bool(k,   v) {
            if (!(k in val)) return "absent"
            v = val[k]
            if (v == "true" || v == "false") return v
            fail("\"" k "\" must be true or false, not \"" v "\"")
        }
        function istrue(k) { return bool(k) == "true" }
        function count(k,   v) {
            if (!(k in val)) return -1
            v = val[k]
            if (v !~ /^[0-9]+$/) fail("\"" k "\" must be a whole number, not \"" v "\"")
            return v + 0
        }
        function rule(j) { nrules++; rules[nrules] = j }
        function flagrule(k) { if (istrue(k)) rule("{" q("type") ":" q(k) "}") }
        function jlist(k,   i, out) {
            out = ""
            for (i = 1; i <= ln[k]; i++) out = out (i > 1 ? "," : "") q(list[k, i])
            return "[" out "]"
        }
        # A metadata rule: the YAML key IS the API rule type, plus an optional
        # <key>_operator (default regex) and <key>_negate (default false).
        function patternrule(k,   op, neg, p) {
            if (!(k in val)) return
            op = (k "_operator") in val ? val[k "_operator"] : "regex"
            if (op != "regex" && op != "starts_with" && op != "ends_with" && op != "contains")
                fail("\"" k "_operator\" must be regex, starts_with, ends_with or contains, not \"" op "\"")
            neg = bool(k "_negate"); if (neg == "absent") neg = "false"
            p = "{" q("operator") ":" q(op) "," q("pattern") ":" q(val[k]) "," q("negate") ":" neg "}"
            rule("{" q("type") ":" q(k) "," q("parameters") ":" p "}")
        }
        BEGIN {
            for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i
            prefix = name "."

            # The accepted key set, per target. Anything else is a typo.
            split("description target enforcement bypass_actors", a, " ")
            for (i in a) ok_any[a[i]] = 1
            split("include exclude creation update deletion non_fast_forward " \
                  "required_linear_history required_signatures " \
                  "pr_required_approvals pr_dismiss_stale_reviews " \
                  "pr_require_code_owner_review pr_require_thread_resolution " \
                  "pr_require_last_push_approval " \
                  "pr_require_extra_approval_unattributed " \
                  "status_checks status_checks_strict " \
                  "status_checks_integration_id", a, " ")
            for (i in a) ok_ref[a[i]] = 1
            npat = split("branch_name_pattern commit_message_pattern " \
                  "commit_author_email_pattern committer_email_pattern " \
                  "tag_name_pattern", patkey, " ")
            for (i = 1; i <= npat; i++) { ok_ref[patkey[i]] = 1
                           ok_ref[patkey[i] "_operator"] = 1; ok_ref[patkey[i] "_negate"] = 1 }
            split("max_file_size_mb restricted_file_extensions restricted_file_paths", a, " ")
            for (i in a) ok_push[a[i]] = 1
        }
        index($1, prefix) == 1 {
            k = substr($1, length(prefix) + 1)
            if (index(k, ".") > 0) next
            if (k ~ /\[\]$/) { sub(/\[\]$/, "", k); ln[k]++; list[k, ln[k]] = $2
                                if (!(k in seen)) { seen[k] = 1; nseen++ }; next }
            val[k] = $2; if (!(k in seen)) { seen[k] = 1; nseen++ }
        }
        END {
            if (bad) exit 3
            if (nseen == 0) fail("not in this config")

            target = ("target" in val) ? val["target"] : "branch"
            if (target != "branch" && target != "tag" && target != "push")
                fail("\"target\" must be branch, tag or push, not \"" target "\"")
            enf = ("enforcement" in val) ? val["enforcement"] : "active"
            if (enf != "active" && enf != "evaluate" && enf != "disabled")
                fail("\"enforcement\" must be active, evaluate or disabled, not \"" enf "\"")

            for (k in seen) {
                if (k in ok_any) continue
                if (target == "push") { if (k in ok_push) continue }
                else                  { if (k in ok_ref)  continue }
                fail("\"" k "\" is not a key of a " target " ruleset. See gh/branchset_rules.yaml for the keys.")
            }

            if (target == "push") {
                n = count("max_file_size_mb")
                if (n >= 0) rule("{" q("type") ":" q("max_file_size") "," q("parameters") \
                                 ":{" q("max_file_size") ":" n "}}")
                if (ln["restricted_file_extensions"] > 0)
                    rule("{" q("type") ":" q("file_extension_restriction") "," q("parameters") \
                         ":{" q("restricted_file_extensions") ":" jlist("restricted_file_extensions") "}}")
                if (ln["restricted_file_paths"] > 0)
                    rule("{" q("type") ":" q("file_path_restriction") "," q("parameters") \
                         ":{" q("restricted_file_paths") ":" jlist("restricted_file_paths") "}}")
            } else {
                if (ln["include"] == 0 && ln["exclude"] == 0)
                    fail("a " target " ruleset needs an \"include\" list saying which refs it covers")
                flagrule("creation"); flagrule("update"); flagrule("deletion")
                flagrule("non_fast_forward"); flagrule("required_linear_history")
                flagrule("required_signatures")

                haspr = 0
                for (k in seen) if (k ~ /^pr_/) haspr = 1
                if (haspr) {
                    n = count("pr_required_approvals"); if (n < 0) n = 0
                    d = bool("pr_dismiss_stale_reviews");    if (d == "absent") d = "false"
                    c = bool("pr_require_code_owner_review"); if (c == "absent") c = "false"
                    t = bool("pr_require_thread_resolution"); if (t == "absent") t = "false"
                    l = bool("pr_require_last_push_approval"); if (l == "absent") l = "false"
                    # GitHub defaults this one to TRUE when it is not sent, and
                    # a true here demands an approval for commits it cannot
                    # attribute to a GitHub account - which on a one-maintainer
                    # repo is an approval nobody can give. Sending it
                    # explicitly is what stops the next run from silently
                    # restoring a lockout that was deliberately removed.
                    u = bool("pr_require_extra_approval_unattributed"); if (u == "absent") u = "false"
                    rule("{" q("type") ":" q("pull_request") "," q("parameters") ":{" \
                         q("required_approving_review_count") ":" n "," \
                         q("dismiss_stale_reviews_on_push") ":" d "," \
                         q("require_code_owner_review") ":" c "," \
                         q("required_review_thread_resolution") ":" t "," \
                         q("require_extra_approval_for_unattributed_changes") ":" u "," \
                         q("require_last_push_approval") ":" l "}}")
                }

                if (ln["status_checks"] > 0) {
                    s = bool("status_checks_strict"); if (s == "absent") s = "false"
                    # Left out of a check, GitHub takes a result of that name
                    # from anyone, and a PUT replaces the whole list: omitting a
                    # configured app here would silently widen a live ruleset.
                    app = count("status_checks_integration_id")
                    if (app == 0) fail("\"status_checks_integration_id\" must be the id of a GitHub App, not 0")
                    from = app > 0 ? "," q("integration_id") ":" app : ""
                    checks = ""
                    for (i = 1; i <= ln["status_checks"]; i++)
                        checks = checks (i > 1 ? "," : "") "{" q("context") ":" q(list["status_checks", i]) from "}"
                    rule("{" q("type") ":" q("required_status_checks") "," q("parameters") ":{" \
                         q("strict_required_status_checks_policy") ":" s "," \
                         q("required_status_checks") ":[" checks "]}}")
                } else if ("status_checks_strict" in val) {
                    fail("\"status_checks_strict\" with no \"status_checks\" list says a branch must be up to date with nothing")
                } else if ("status_checks_integration_id" in val) {
                    fail("\"status_checks_integration_id\" with no \"status_checks\" list names an app for no check")
                }

                for (i = 1; i <= npat; i++) patternrule(patkey[i])
            }

            if (nrules == 0) fail("every rule is off, so this ruleset would do nothing. Remove it or turn a rule on.")

            # bypass_actors: "actor_type:actor_id:bypass_mode" per item.
            bypass = ""
            for (i = 1; i <= ln["bypass_actors"]; i++) {
                nf = split(list["bypass_actors", i], f, ":")
                if (nf != 3) fail("bypass actor \"" list["bypass_actors", i] "\" must be \"actor_type:actor_id:bypass_mode\"")
                if (f[2] !~ /^[0-9]+$/) fail("bypass actor \"" list["bypass_actors", i] "\" has a non-numeric actor id")
                if (f[3] != "always" && f[3] != "pull_request")
                    fail("bypass actor \"" list["bypass_actors", i] "\" mode must be always or pull_request")
                bypass = bypass (i > 1 ? "," : "") "{" q("actor_type") ":" q(f[1]) "," \
                         q("actor_id") ":" (f[2] + 0) "," q("bypass_mode") ":" q(f[3]) "}"
            }

            out = "{" q("name") ":" q(name) "," q("target") ":" q(target) "," q("enforcement") ":" q(enf)
            # A push ruleset takes no ref_name conditions; sending any is an error.
            if (target != "push") {
                out = out "," q("conditions") ":{" q("ref_name") ":{" \
                      q("include") ":" jlist("include") "," q("exclude") ":" jlist("exclude") "}}"
            }
            out = out "," q("bypass_actors") ":[" bypass "]"
            out = out "," q("rules") ":["
            for (i = 1; i <= nrules; i++) out = out (i > 1 ? "," : "") rules[i]
            out = out "]}"
            print out
        }
    ' "$2"
}

# ---- show: no network at all ------------------------------------------------
if [ "$ACTION" = "show" ]; then
    in_conf "$SHOW_NAME" || usage_err "no ruleset named \"$SHOW_NAME\" in $CONF (have: ${CONF_NAMES[*]})"
    ruleset_payload "$SHOW_NAME" "$FLAT" || exit 1
    exit 0
fi

# ---- the target repo --------------------------------------------------------
# A local path becomes a slug through its origin remote; a slug or a URL goes
# through the same sed, which passes a bare owner/name unchanged. One
# conversion, the same one claude/skills/gu-common/lib.sh uses.
to_slug() { printf '%s' "$1" | sed -E 's#^(https://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##'; }

resolve_slug() {
    local t="$1" top url
    if [ -z "$t" ] || [ -d "$t" ]; then
        [ -n "$t" ] || t="$PWD"
        top="$(git -C "$t" rev-parse --show-toplevel 2>/dev/null)" \
            || die "$t is not inside a git repository. Name the repo with --repo owner/name instead."
        url="$(git -C "$top" remote get-url origin 2>/dev/null)" \
            || die "$top has no \"origin\" remote, so there is no repo on GitHub to apply a ruleset to."
        to_slug "$url"
        return 0
    fi
    to_slug "$t"
}

SLUG="$(resolve_slug "$TARGET")" || exit 1
case "$SLUG" in
    */*/*|"") die "cannot read \"$TARGET\" as a GitHub repo; use owner/name" ;;
    */*) ;;
    *) die "cannot read \"$TARGET\" as a GitHub repo; use owner/name" ;;
esac

have gh || die "gh is not installed. Run: ./tools/install_gh.sh"
gh auth status >/dev/null 2>&1 || die "gh is not logged in. Run: gh auth login   (see /gu-auth)"

# Rulesets on the repo, as "id<TAB>name". includes_parents=false keeps an
# organization's own rulesets out: they are inherited, not ours to edit, and a
# name that collided with one would otherwise look like something to update.
ON_REPO="$WORK_TMP/on-repo.tsv"
if ! gh api --paginate "repos/$SLUG/rulesets?includes_parents=false" \
        --jq '.[] | "\(.id)\t\(.name)"' > "$ON_REPO" 2>"$WORK_TMP/err"; then
    err "cannot read the rulesets of $SLUG: $(head -1 "$WORK_TMP/err")"
    die "Check the repo name, and that your token has admin rights on it (gh auth refresh -s admin:repo_hook,repo)."
fi

ruleset_id() { awk -F'\t' -v n="$1" '$2 == n { print $1; exit }' "$ON_REPO"; }

# ---- list -------------------------------------------------------------------
if [ "$ACTION" = "list" ]; then
    info "rulesets in $(basename "$CONF") for $SLUG"
    printf '\n  %-22s %-7s %-10s %s\n' "RULESET" "TARGET" "ENFORCE" "ON THE REPO"
    for n in "${CONF_NAMES[@]}"; do
        t="$(awk -F'\t' -v k="$n.target" '$1 == k { print $2 }' "$FLAT")"; [ -n "$t" ] || t="branch"
        e="$(awk -F'\t' -v k="$n.enforcement" '$1 == k { print $2 }' "$FLAT")"; [ -n "$e" ] || e="active"
        id="$(ruleset_id "$n")"
        if [ -n "$id" ]; then on="yes (id $id)"; else on="no"; fi
        printf '  %-22s %-7s %-10s %s\n' "$n" "$t" "$e" "$on"
    done
    extra="$(awk -F'\t' 'NR==FNR { c[$0]=1; next } !($2 in c) { print "  " $2 " (id " $1 ")" }' \
        <(printf '%s\n' "${CONF_NAMES[@]}") "$ON_REPO")"
    if [ -n "$extra" ]; then
        printf '\n'
        info "on the repo but not in this config - left alone by --enable and --disable:"
        printf '%s\n' "$extra"
    fi
    exit 0
fi

# ---- what to act on ---------------------------------------------------------
case "$ACTION" in
    enable-all)  ACTION="enable";  NAMES=("${CONF_NAMES[@]}") ;;
    disable-all) ACTION="disable"; NAMES=("${CONF_NAMES[@]}") ;;
esac
for n in "${NAMES[@]}"; do
    in_conf "$n" || usage_err "no ruleset named \"$n\" in $CONF (have: ${CONF_NAMES[*]})"
done

fail=0
applied=()
skipped=()
failed=()

# ---- enable -----------------------------------------------------------------
if [ "$ACTION" = "enable" ]; then
    for n in "${NAMES[@]}"; do
        body="$WORK_TMP/$n.json"
        if ! ruleset_payload "$n" "$FLAT" > "$body"; then
            failed+=("$n (config)"); fail=1; continue
        fi
        id="$(ruleset_id "$n")"
        if [ -n "$id" ]; then method="PUT"; endpoint="repos/$SLUG/rulesets/$id"
        else                 method="POST"; endpoint="repos/$SLUG/rulesets"; fi

        if [ "$DRY" -eq 1 ]; then
            printf '\n[dry-run] %s %s\n' "$method" "$endpoint"
            cat "$body"; printf '\n'
            applied+=("$n (dry-run)")
            continue
        fi

        info "$n -> $method $endpoint"
        if ! confirm "Apply ruleset \"$n\" to $SLUG?" Y; then
            skipped+=("$n (declined)"); continue
        fi
        if gh api -X "$method" "$endpoint" --input "$body" >/dev/null 2>"$WORK_TMP/err"; then
            ok "$n applied to $SLUG"
            applied+=("$n")
        else
            # GitHub's own words, not a guess: "push rulesets are only
            # available for organization-owned repositories" is the message
            # this is here to pass through intact.
            err "$n was refused by GitHub ($method $endpoint): $(tr -d '\r' < "$WORK_TMP/err" | head -3 | tr '\n' ' ')"
            failed+=("$n"); fail=1
        fi
    done
fi

# ---- disable ----------------------------------------------------------------
if [ "$ACTION" = "disable" ]; then
    for n in "${NAMES[@]}"; do
        id="$(ruleset_id "$n")"
        if [ -z "$id" ]; then
            info "$n is not on $SLUG; nothing to delete"
            skipped+=("$n (absent)")
            continue
        fi
        if [ "$DRY" -eq 1 ]; then
            printf '\n[dry-run] DELETE repos/%s/rulesets/%s\n' "$SLUG" "$id"
            applied+=("$n (dry-run)")
            continue
        fi
        info "$n -> DELETE repos/$SLUG/rulesets/$id"
        if ! confirm "Delete ruleset \"$n\" (id $id) from $SLUG? Re-create it with --enable $n" Y; then
            skipped+=("$n (declined)"); continue
        fi
        if gh api -X DELETE "repos/$SLUG/rulesets/$id" >/dev/null 2>"$WORK_TMP/err"; then
            ok "$n deleted from $SLUG"
            applied+=("$n")
        else
            err "$n could not be deleted: $(tr -d '\r' < "$WORK_TMP/err" | head -3 | tr '\n' ' ')"
            failed+=("$n"); fail=1
        fi
    done
fi

# ---- summary ----------------------------------------------------------------
printf '\n'
[ "${#applied[@]}" -eq 0 ] || info "Done (${#applied[@]}): ${applied[*]}"
[ "${#skipped[@]}" -eq 0 ] || info "Skipped (${#skipped[@]}): ${skipped[*]}"
if [ "${#failed[@]}" -ne 0 ]; then
    err "Failed (${#failed[@]}): ${failed[*]}"
    printf 'Nothing to undo: a ruleset either exists on GitHub or it does not.\n' >&2
    printf 'Fix the cause and run the same command again - applying by name is create-or-update.\n' >&2
fi
exit "$fail"
