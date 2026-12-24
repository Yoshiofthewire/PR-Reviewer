#!/usr/bin/env bash
# Runs inside the pr-agent container: review every job pr-reviewer.sh has marked
# ready, up to PR_AGENT_JOBS_CONCURRENCY at a time. The container holds the model
# key and nothing else; no GitHub token.
set -uo pipefail
# pr-agent asks the same model twice when a call times out, so the whole job
# needs more than twice the model timeout, or the second try never finishes.
limit=${PR_AGENT_RUN_TIMEOUT:-660} model=${CONFIG__AI_TIMEOUT:-120}
concurrency=${PR_AGENT_JOBS_CONCURRENCY:-4}
[[ $concurrency =~ ^[1-9][0-9]*$ ]] || concurrency=4

run_one_job() {
  local job="$1" rc
  # pr-reviewer.sh counts its wait from here.
  touch "$job/started"
  (cd "$job/repo" && LOCAL__REVIEW_PATH="$job/review.md" \
    timeout "$limit" python /app/pr_agent/cli.py --pr_url base review) \
    >"$job/log" 2>&1
  rc=$?
  printf "%s\n" "$rc" >"$job/exit-code"
  touch "$job/done"
}

pids=()
reap_worker_slots() {
  local pid still=()
  while [[ ${#pids[@]} -ge $concurrency ]]; do
    still=()
    for pid in "${pids[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        still+=("$pid")
      else
        wait "$pid" || true
      fi
    done
    pids=("${still[@]}")
    [[ ${#pids[@]} -ge $concurrency ]] && sleep 0.2
  done
}

# Longest-waiting first, so a job pr-reviewer.sh put last also runs last. Job
# names come from mktemp, so splitting the list on whitespace is safe.
# shellcheck disable=SC2012,SC2045
for ready in $(ls -tr "${PR_AGENT_JOBS:-/jobs}"/job.*/ready 2>/dev/null); do
  job=${ready%/ready}
  [[ -e $ready && ! -e $job/done ]] || continue
  [[ $limit -gt $((2 * model)) ]] ||
    echo "WARNING: PR_AGENT_RUN_TIMEOUT ($limit) leaves no room for a retry after CONFIG__AI_TIMEOUT ($model)" >&2
  reap_worker_slots
  run_one_job "$job" &
  pids+=("$!")
done
for pid in "${pids[@]}"; do
  wait "$pid" || true
done
exit 0
