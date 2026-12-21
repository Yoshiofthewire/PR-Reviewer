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
      jq -n --arg h "$LIVE_HEAD" '{head:{sha:$h,repo:{full_name:"Org/Repo"}},base:{repo:{full_name:"Org/Repo"}},user:{login:"Yoshiofthewire",type:"User",id:7701793}}' ;;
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
# Drive the real queue and real authorization with only GitHub/model I/O stubbed.
(
  unset -f gh git
  source ./pr-reviewer.sh
  mkdir -p "$tmp/bin" "$tmp/secure" "$tmp/work" "$tmp/events"
  chmod 700 "$tmp/secure"
  export PATH="$tmp/bin:$PATH" TEST_DIR="$tmp" REVIEW_APPROVAL_FILE="$tmp/secure/approved.json"
  export WORK_DIR="$tmp/work" STATUS_DIR="$tmp/events" REVIEW_BACKEND=claude
  export GH_PAUSE=0 DRY_RUN='' PR_AGENT_JOBS='' SETTLE_SECONDS=0 REVIEW_JOBS=1
  export TEST_SHA="$sha"
  cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$TEST_DIR/queue-calls"
case "$1 $2" in
  'pr view') printf '%s||%s\n' "$TEST_SHA" "$TEST_SHA" ;;
  'repo view') echo '{"isPrivate":true}' ;;
  api\ repos/*/pulls/*)
    number=${2##*/}
    source='Org/Repo'; login=stranger; id=123
    case "$number" in
      2) source='Other/Fork'; login=Yoshiofthewire; id=7701793 ;;
      4) login=Yoshiofthewire; id=999 ;;
    esac
    jq -n --arg h "$TEST_SHA" --arg s "$source" --arg login "$login" --argjson id "$id" \
      '{head:{sha:$h,repo:{full_name:$s}},base:{repo:{full_name:"Org/Repo"}},user:{login:$login,id:$id,type:"User"}}' ;;
  'api --paginate') echo '[]' ;;
  api\ repos/*/compare/*)
    case "$*" in *vnd.github.diff*) printf 'diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n' ;; *) printf 'x\tmodified\t%s\t\n' "$TEST_SHA" ;; esac ;;
  'api --method')
    [[ ${TEST_POST_FAIL:-} == 1 ]] && exit 1
    if [[ ${TEST_REVOKE:-} == 1 && ! -f $TEST_DIR/revoked ]]; then
      touch "$TEST_DIR/revoked"; rm -f "$REVIEW_APPROVAL_FILE"
      echo 'rate limit' >&2; exit 1
    fi
    echo posted >>"$TEST_DIR/posts" ;;
  'api rate_limit') : ;;
esac
STUB
  chmod +x "$tmp/bin/gh"
  prepare_checkout() { mkdir -p "$3"; echo "$2" >>"$TEST_DIR/checkouts"; }
  run_persona() { echo model >>"$TEST_DIR/models"; echo 'VERDICT: CLEARED'; }
  printf '{"org/repo#3":"%s"}\n' "$sha" >"$REVIEW_APPROVAL_FILE"; chmod 600 "$REVIEW_APPROVAL_FILE"
  : >"$tmp/queue-calls"; : >"$tmp/checkouts"; : >"$tmp/models"; : >"$tmp/posts"
  queue=$'Org/Repo\t1\tt\tOutside\nOrg/Repo\t2\tt\tFork\nOrg/Repo\t3\tt\tApproved\nOrg/Repo\t4\tt\tWrong ID'
  review_queue bot "$queue" >"$tmp/queue.out" 2>&1
  [[ $(cat "$tmp/checkouts") == 3 && $(wc -l <"$tmp/models") -eq 1 && $(wc -l <"$tmp/posts") -eq 2 ]] || {
    cat "$tmp/queue.out" >&2; echo 'FAIL: queue must review only the approved head' >&2; exit 1; }
  # A completed model result is not a clearance until publication succeeds.
  : >"$STATUS_DIR/events.jsonl"
  TEST_POST_FAIL=1 review_queue bot $'Org/Repo\t3\tt\tApproved' >"$tmp/fail.out" 2>&1
  if grep -q 'security: cleared' "$STATUS_DIR/events.jsonl"; then
    echo 'FAIL: failed publication emitted a cleared event' >&2; exit 1
  fi
  # Replace an approval with a symlink; the real authorization must reject it.
  mv "$REVIEW_APPROVAL_FILE" "$tmp/secure/original.json"
  ln -s "$tmp/secure/original.json" "$REVIEW_APPROVAL_FILE"
  review_authorized Org/Repo 3 "$sha" && { echo 'FAIL: replaced approval accepted' >&2; exit 1; }
  rm "$REVIEW_APPROVAL_FILE"; mv "$tmp/secure/original.json" "$REVIEW_APPROVAL_FILE"
  export REVIEW_AUTH_HEAD="$sha" TEST_REVOKE=1
  : >"$tmp/posts"; : >"$tmp/queue-calls"
  echo body >"$tmp/body"
  upsert_comment Org/Repo 3 '' "$tmp/body" >/dev/null 2>&1 && { echo 'FAIL: revoked retry posted' >&2; exit 1; }
  [[ $(grep -c '^api --method' "$tmp/queue-calls") -eq 1 && ! -s $tmp/posts ]] || {
    echo 'FAIL: revoked approval did not prevent the second write attempt' >&2; exit 1; }
) || exit 1

echo 'authorization queue tests passed'
