#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source ./pr-reviewer.sh
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
moved=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
LIVE_HEAD=$moved
export STATUS_DIR="$tmp/status" PR_AGENT_JOBS="$tmp/jobs" WORK_DIR="$tmp/pr-reviewer"
mkdir -p "$STATUS_DIR" "$PR_AGENT_JOBS"
export REVIEW_AUTH_HEAD="$sha"
export DRY_RUN=1
calls="$tmp/calls"
: >"$calls"
gh() {
  printf '%s\n' "$*" >>"$calls"
  case "$1 $2" in
    "pr view") printf '%s||%s\n' "$sha" "$sha" ;;
    api\ repos/*/pulls/*)
      jq -n --arg h "$LIVE_HEAD" '{head:{sha:$h,repo:{full_name:"Org/Repo"}},base:{repo:{full_name:"Org/Repo"}},user:{login:"Yoshiofthewire",type:"User"}}' ;;
    api\ repos/*/compare/*) printf '%s\n' "$sha" ;;
    *) return 1 ;;
  esac
}
git() {
  printf 'git %s\n' "$*" >>"$calls"
  case "$1" in
    init) mkdir -p "${@: -1}" ;;
    -C) case "$3" in commit-tree) printf '%s\n' "$sha" ;; esac ;;
  esac
}
review_pr Org/Repo 1 bot check >/dev/null 2>&1
[[ $? == 3 ]] || { echo "FAIL: changed head should wait before checkout" >&2; exit 1; }
if grep -Eq '(^git |compare/)' "$calls"; then echo "FAIL: fetched before approval" >&2; exit 1; fi
grep -q "Head $sha" "$STATUS_DIR/events.jsonl" || { echo "FAIL: missing wait status" >&2; exit 1; }
: >"$calls"
LIVE_HEAD=$sha
review_authorized Org/Repo 1 "$sha" || { echo "FAIL: initial head authorization" >&2; exit 1; }
LIVE_HEAD=$moved
advise_pr_agent Org/Repo 1 "$sha" "$sha" '[]' bot >/dev/null 2>&1
[[ $? == 1 ]] || { echo "FAIL: moved head enqueued" >&2; exit 1; }
grep -q "fetch -q --depth=1 https://github.com/Org/Repo $sha" "$calls" || { echo "FAIL: fetch was not pinned" >&2; exit 1; }
[[ -z $(find "$PR_AGENT_JOBS" -name ready -print) ]] || { echo "FAIL: ready after head moved" >&2; exit 1; }
: >"$calls"
upsert_comment Org/Repo 1 "" "$tmp/body" >/dev/null 2>&1
[[ $? == 1 ]] || { echo "FAIL: moved head published" >&2; exit 1; }
grep -q -- '--method' "$calls" && { echo "FAIL: issued publication request" >&2; exit 1; }
echo "authorization integration tests passed"
