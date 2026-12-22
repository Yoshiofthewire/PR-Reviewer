#!/usr/bin/env bash
# Whole scans with the two deploy files, real git, and stand-ins for gh and
# pr-agent: three pull requests, the first always times out, the third is on the
# priority list. No network. Usage: standin.sh <dir with the two files> <repo root>
set -uo pipefail
FILES=$(cd "$1" && pwd) ROOT=$(cd "$2" && pwd)
T=$(mktemp -d); worker=""
trap '[[ -n $worker ]] && kill "$worker" 2>/dev/null; rm -rf "$T"' EXIT
bad=0
want() { if [[ $2 == "$3" ]]; then echo "  ok: $1"; else echo "  FAIL: $1 (want '$2', got '$3')"; bad=1; fi; }

there() { [[ -e $T/$1 ]] && echo yes || echo no; }

mkdir -p "$T"/{app/lib,worker,bin,wbin,jobs,status,state,home,remotes,comments}
cp "$FILES/pr-reviewer.sh" "$T/app/"; cp "$FILES/pr-agent-worker.sh" "$ROOT/tick-loop.sh" "$T/worker/"
# This host runs the Guide only.
sed 's/^PERSONA_ORDER=(security)$/PERSONA_ORDER=()/' "$ROOT/lib/review-core.sh" >"$T/app/lib/review-core.sh"
grep -q '^PERSONA_ORDER=()$' "$T/app/lib/review-core.sh" || { echo "cannot empty PERSONA_ORDER"; exit 1; }

# Remotes stand in for GitHub; git rewrites the URLs.
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1
git config --global url."file://$T/remotes/".insteadOf https://github.com/
git config --global user.name t; git config --global user.email t@localhost
git config --global init.defaultBranch main
new_repo() { # new_repo <owner/name>: base commit on main; prints the work tree
  local w="$T/remotes/$1"
  mkdir -p "$w"; git -C "$w" init -q; git -C "$w" config uploadpack.allowAnySHA1InWant true
  echo base >"$w/file"; git -C "$w" add file; git -C "$w" commit -qm base; echo "$w"
}
change() { echo "$2" >>"$1/file"; git -C "$1" commit -qam "$2"; }
SUB=$(new_repo Busnes-app/sub); sub_old=$(git -C "$SUB" rev-parse HEAD); change "$SUB" two; sub_new=$(git -C "$SUB" rev-parse HEAD)
for n in 1 2 3; do
  w=$(new_repo "acme/r$n")
  if [[ $n == 2 ]]; then # this one moves a submodule
    printf '[submodule "sub"]\n\tpath = sub\n\turl = https://github.com/Busnes-app/sub\n' >"$w/.gitmodules"
    git -C "$w" add .gitmodules; git -C "$w" update-index --add --cacheinfo "160000,$sub_old,sub"; git -C "$w" commit -qm sub
  fi
  git -C "$w" rev-parse HEAD >"$T/base$n"
  if [[ $n == 2 ]]; then git -C "$w" update-index --cacheinfo "160000,$sub_new,sub"; git -C "$w" commit -qm bump; else change "$w" change; fi
  git -C "$w" rev-parse HEAD >"$T/head$n"; echo '[]' >"$T/comments/$n"
done

cat >"$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "auth status") ;;
  "api user --jq .login") echo bot ;;
  "api user/orgs"*) echo acme ;;
  "search prs"*) jq -n '[range(1;4) | {repository:{nameWithOwner:"acme/r\(.)"}, number:., updatedAt:"2026-01-0\(4-.)T00:00:00Z", title:"Change \(.)", isDraft:false, author:{login:"dev",type:"User"}}]' ;;
  "pr view --repo acme/r"*" --jq .headRefOid") cat "$T/head$5" ;;
  "pr view --repo acme/r"*) echo "$4#$5" >>"$T/looked"; echo "$(cat "$T/head$5")|2026-01-01T00:00:00Z|$(cat "$T/base$5")" ;;
  "repo view"*) echo '{"isPrivate":true}' ;;
  *compare*merge_base*) n=${2#repos/acme/r}; cat "$T/base${n%%/*}" ;;
  "api --paginate repos/acme/r"*"/issues/"*) n=${3#repos/acme/r}; cat "$T/comments/${n%%/*}" ;;
  "api --paginate"*) echo '[]' ;;
  "api --method POST"*) n=${4#repos/acme/r}; n=${n%%/*}
    jq --arg u "c$n" '[{url:$u,user:{login:"bot"},updated_at:"2026-01-02T00:00:00Z",body:.body}]' "$6" >"$T/comments/$n" ;;
  "api --method PATCH"*) n=${4#c}
    jq --arg u "c$n" '[{url:$u,user:{login:"bot"},updated_at:"2026-01-02T00:00:00Z",body:.body}]' "$6" >"$T/comments/$n" ;;
  *) echo "stand-in gh: unexpected: $*" >&2; exit 1 ;;
esac
STUB
cat >"$T/wbin/python" <<'STUB'
#!/usr/bin/env bash
pr=$(git log -1 --format=%s); n=${pr##*#}
echo "acme/r$n#$n" >>"$T/ran"
[[ $n == 2 ]] && git cat-file -e "$(git rev-parse pr:sub)" 2>/dev/null && touch "$T/submodule.seen"
[[ $n == 1 && ! -e $T/r1.works ]] && exec sleep 60
printf '## PR Reviewer Guide\nNo major issues detected\n' >"$LOCAL__REVIEW_PATH"
STUB
printf '#!/bin/sh\nexit 1\n' >"$T/bin/codex"
chmod +x "$T"/bin/* "$T"/wbin/*
export T PR_AGENT_JOBS="$T/jobs"
PATH="$T/wbin:$PATH" TICK_SECONDS=1 PR_AGENT_RUN_TIMEOUT=6 CONFIG__AI_TIMEOUT=2 \
  "$T/worker/tick-loop.sh" "$T/worker/pr-agent-worker.sh" & worker=$!

echo 'acme/r3#3' >"$T/state/priority-prs"
scan() { # scan <title>
  echo; echo "=== $1"; : >"$T/ran"; : >"$T/looked"
  env PATH="$T/bin:$PATH" XDG_STATE_HOME="$T/state" STATUS_DIR="$T/status" WORK_DIR="$T/pr-reviewer" \
    PRIORITY_FILE="$T/state/priority-prs" PR_AGENT_TIMEOUT=30 GUIDE_RETRY_SECONDS=25 MAX_PRS_PER_TICK=10 \
    "$T/app/pr-reviewer.sh" >"$T/log" 2>&1
  code=$?
  sed 's/^/  | /' "$T/log"
  # The check pass goes through every PR in scan order; only the first look counts.
  order=$(awk '!s[$0]++' "$T/looked" | paste -sd' '); ran=$(sort "$T/ran" | paste -sd' ')
  tally=$(tail -1 "$T/log"); echo "  order: $order"; echo "  given to pr-agent: $(paste -sd' ' "$T/ran")"
}
scan "scan 1: r1 times out, r3 is on the priority list"
want "order" 'acme/r3#3 acme/r1#1 acme/r2#2' "$order"
want "tally" 'pr-reviewer · 2 reviewed · 0 up to date · 0 deferred · 1 failed' "$tally"
want "exit code" 1 "$code"
want "pr-agent can read the submodule's new commit" yes "$(there submodule.seen)"
failed_at=$SECONDS
scan "scan 2, right after: r1 pauses and is last"
want "order" 'acme/r3#3 acme/r2#2 acme/r1#1' "$order"
want "nothing is given to pr-agent" '' "$ran"
want "tally" 'pr-reviewer · 0 reviewed · 2 up to date (VERBOSE=1 to list) · 1 paused · 0 deferred · 0 failed' "$tally"
want "exit code" 0 "$code"
want "dashboard state of r3" 'No major issues detected at' "$(jq -r 'select(.a == "guide" and .pr == "acme/r3#3").d' "$T/status/events.jsonl" | sed 's/ at .*/ at/')"
[[ $((SECONDS - failed_at)) -lt 26 ]] && sleep $((26 - SECONDS + failed_at))
scan "scan 3, after the pause: only r1 is tried again"
want "given to pr-agent" 'acme/r1#1' "$ran"
want "tally" 'pr-reviewer · 0 reviewed · 2 up to date (VERBOSE=1 to list) · 0 deferred · 1 failed' "$tally"
change "$T/remotes/acme/r1" fix; git -C "$T/remotes/acme/r1" rev-parse HEAD >"$T/head1"; touch "$T/r1.works"
scan "scan 4: r1 has a new head, so no pause and its normal place"
want "order" 'acme/r3#3 acme/r1#1 acme/r2#2' "$order"
want "tally" 'pr-reviewer · 1 reviewed · 2 up to date (VERBOSE=1 to list) · 0 deferred · 0 failed' "$tally"

echo; echo "=== kept local parts of the persona runner"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" >"$T/codex.args"; cat >/dev/null; exit 1\n' >"$T/bin/codex"
printf '#!/usr/bin/env bash\ntouch "$T/claude.ran"\n' >"$T/bin/claude"; chmod +x "$T/bin/claude"
echo skill >"$T/SKILL.md"; echo task >"$T/task"; mkdir "$T/co"
runner() { rm -f "$T/claude.ran"; ( export PATH="$T/bin:$PATH" SECURITY_SKILL_FILE="$T/SKILL.md"; for v; do export "${v?}"; done; source "$T/app/pr-reviewer.sh"; run_persona security "$T/co" "$T/task" ) >/dev/null 2>&1; }
runner CODEX_DENY_READ=/a:/b NO_CLAUDE_FALLBACK=1
want "CODEX_DENY_READ reaches Codex" 'permissions.reviewer.filesystem={":root"="read", "/a"="none", "/b"="none"}' "$(grep '^permissions' "$T/codex.args")"
want "NO_CLAUDE_FALLBACK stops the fallback" no "$(there claude.ran)"
runner
want "without them: read-only sandbox" read-only "$(grep -A1 -x -- --sandbox "$T/codex.args" | tail -1)"
want "and the fallback runs" yes "$(there claude.ran)"
echo; [[ $bad -eq 0 ]] && echo "stand-in run passed" || echo "stand-in run FAILED"
exit "$bad"
