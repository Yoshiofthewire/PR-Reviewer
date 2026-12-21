#!/usr/bin/env bash
# The caller supplies GitHub API metadata, never PR-authored text.
review_authorized_metadata() { # repo number sha metadata-json approval-file
  local repo="$1" number="$2" sha="$3" data="$4" approvals="$5"
  local head base source author author_type uid mode owner parent parent_owner parent_mode trusted candidate author_id login trusted_id
  local -a trusted_authors
  [[ $sha =~ ^[0-9a-f]{40}$ && $number =~ ^[1-9][0-9]*$ ]] || return 1
  head=$(jq -er '.head.sha | select(type == "string")' <<<"$data") || return 1
  base=$(jq -er '.base.repo.full_name | select(type == "string")' <<<"$data") || return 1
  source=$(jq -r 'if (.head.repo.full_name | type) == "string" then .head.repo.full_name else "" end' <<<"$data") || return 1
  author=$(jq -r 'if (.user.login | type) == "string" then .user.login else "" end' <<<"$data") || return 1
  author_id=$(jq -r 'if (.user.id | type) == "number" then (.user.id | tostring) else "" end' <<<"$data") || return 1
  author_type=$(jq -r 'if (.user.type | type) == "string" then .user.type else "" end' <<<"$data") || return 1
  [[ $head == "$sha" && ${base,,} == "${repo,,}" ]] || return 1
  if [[ ${source,,} == "${repo,,}" ]]; then
    trusted=${TRUSTED_REVIEW_AUTHORS:-Yoshiofthewire:7701793,ky-bot-omatic[bot]:362695539}
    IFS=, read -ra trusted_authors <<<"$trusted"
    for candidate in "${trusted_authors[@]}"; do
      candidate=${candidate//[[:space:]]/}
      login=${candidate%:*}; trusted_id=${candidate##*:}
      [[ $candidate == *:* && $trusted_id =~ ^[1-9][0-9]*$ && $author_id == "$trusted_id" &&
         ${author,,} == "${login,,}" ]] || continue
      if [[ $author_type == User ]] ||
         { [[ $author_type == Bot ]] && { [[ -n ${REVIEW_BOT_PRS:-} ]] || bot_trusted "$author"; }; }; then
        return 0
      fi
    done
  fi
  [[ -f $approvals && ! -L $approvals ]] || return 1
  owner=$(stat -c '%u' "$approvals" 2>/dev/null || stat -f '%u' "$approvals" 2>/dev/null) || return 1
  mode=$(stat -c '%a' "$approvals" 2>/dev/null || stat -f '%OLp' "$approvals" 2>/dev/null) || return 1
  uid=$(id -u) || return 1
  [[ $owner == "$uid" && ( $mode == 600 || $mode == 400 ) ]] || return 1
  parent=${approvals%/*}
  [[ $parent != "$approvals" && -d $parent && ! -L $parent ]] || return 1
  parent_owner=$(stat -c '%u' "$parent" 2>/dev/null || stat -f '%u' "$parent" 2>/dev/null) || return 1
  parent_mode=$(stat -c '%a' "$parent" 2>/dev/null || stat -f '%OLp' "$parent" 2>/dev/null) || return 1
  [[ $parent_owner == "$uid" || $parent_owner == 0 ]] || return 1
  [[ $parent_mode =~ ^[0-7]{3,4}$ ]] && (( (8#$parent_mode & 022) == 0 )) || return 1
  jq -e --arg key "${repo,,}#$number" --arg sha "$sha" '
    type == "object" and
    all(to_entries[]; (.key | test("^[a-z0-9_.-]+/[a-z0-9_.-]+#[1-9][0-9]*$")) and
        (.value | type == "string" and test("^[0-9a-f]{40}$"))) and .[$key] == $sha
  ' "$approvals" >/dev/null 2>&1
}

review_authorized() { # repo number exact-head
  local metadata
  metadata=$(gh api "repos/$1/pulls/$2") || return 1
  review_authorized_metadata "$1" "$2" "$3" "$metadata" "${REVIEW_APPROVAL_FILE:-$HOME/.config/pr-reviewer/approved-heads.json}"
}
