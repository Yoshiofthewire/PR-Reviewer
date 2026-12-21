#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")" || exit 1
source lib/review-authorization.sh
bot_trusted() { [[ ${1,,} == ky-bot-omatic\[bot\] ]]; }
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
chmod 700 "$tmp"
approval="$tmp/approved.json"
sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
next=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
repo=Org/Repo
meta() {
  jq -n --arg head "$1" --arg source "$2" --arg author "$3" --arg type "${4:-User}" --argjson id "${5:-7701793}" \
    '{head:{sha:$head,repo:{full_name:$source}},base:{repo:{full_name:"Org/Repo"}},user:{login:$author,type:$type,id:$id}}'
}
assert_allow() { review_authorized_metadata "$repo" 1 "$sha" "$1" "$approval" || { echo "FAIL allow: $2" >&2; exit 1; }; }
assert_deny() { if review_authorized_metadata "$repo" 1 "$sha" "$1" "$approval"; then echo "FAIL deny: $2" >&2; exit 1; fi; }
assert_allow "$(meta "$sha" "$repo" Yoshiofthewire)" trusted
assert_allow "$(meta "$sha" "$repo" 'ky-bot-omatic[bot]' Bot 362695539)" trusted-bot
assert_deny "$(meta "$sha" Other/Fork Yoshiofthewire)" trusted-fork
assert_deny "$(meta "$sha" "" Yoshiofthewire)" deleted-fork
assert_deny "$(meta "$sha" "$repo" Yoshiofthewire User 12345)" same-login-different-id
assert_deny "$(meta "$sha" "$repo" stranger)" unknown-author
assert_deny "$(meta "$sha" "$repo" '')" missing-author
printf '{"org/repo#1":"%s"}\n' "$sha" >"$approval"; chmod 600 "$approval"
assert_allow "$(meta "$sha" Other/Fork Yoshiofthewire)" approved-fork
assert_allow "$(meta "$sha" "$repo" stranger)" approved-author
assert_deny "$(meta "$next" "$repo" stranger)" moved-head
assert_allow "$(meta "$sha" "$repo" '')" approved-missing-author
assert_allow "$(meta "$sha" "" Yoshiofthewire)" approved-deleted-fork
printf '%s\n' '{broken' >"$approval"
assert_deny "$(meta "$sha" "$repo" stranger)" malformed
printf '{"org/repo#1":"%s"}\n' "$sha" >"$approval"; chmod 644 "$approval"
assert_deny "$(meta "$sha" "$repo" stranger)" unsafe-permissions
gh() { return 1; }
export REVIEW_APPROVAL_FILE="$approval"
if review_authorized "$repo" 1 "$sha"; then echo "FAIL API error" >&2; exit 1; fi
echo "authorization tests passed"
