# PR Reviewer

## Purpose

- Review open pull requests across owned and organization repositories from a
  local machine, through the `security` persona reviewer.
- Resolve each finding over time as the author pushes fixes or replies.

## Ownership

- `lib/review-core.sh` owns pure logic: filtering, state codec, re-review
  decision, rendering, redaction. No network, no writes.
- `pr-reviewer.sh` owns GitHub I/O, checkout lifecycle, and persona dispatch.
- `test_pr_reviewer.sh` owns dependency-free checks. It stubs `gh`, `git`,
  `codex`, and `claude` on `PATH`; it never reaches the network.
- `verify_isolation.sh` owns proof that the sandboxing still holds. It costs
  tokens and is never run by the tick or the test suite.
- `systemd/` and `install.sh` own scheduling on a bare host; `compose.yaml`,
  `docker/`, and `tick-loop.sh` own it in Docker.
- `pr-agent-worker.sh` owns the pr-agent container's side of the job hand-off.
- `README.md` owns operator setup.

## Local Contracts

- Codex is the primary runner; Claude is the fallback on failure or empty output.
  Sign results with the model that actually succeeded. Codex must run outside
  the checkout with user config/rules, project instructions, discovered skills,
  hooks, plugins, apps, browsing, and delegation disabled. Supply only the trusted
  security skill explicitly. Keep the read-only OS sandbox, approval `never`,
  and an empty inherited command environment. Verify both runners with
  `./verify_isolation.sh` after invocation changes.
- The Claude fallback invocation is load-bearing and must stay exactly
  `--no-session-persistence --strict-mcp-config --setting-sources user --tools "Skill,Read,Grep,Glob"`.
  Dropping `--strict-mcp-config` restores Gmail, Firebase, and Playwright code
  execution, which `--tools` does not filter. Dropping `--setting-sources user`
  lets a `CLAUDE.md` in the checkout issue instructions. Adding `--safe-mode`
  removes the skills. Change any of these only with a fresh
  `./verify_isolation.sh` run as evidence.
- Never call `gh pr review --approve`. Comments only.
- Review state lives in the comment body; GitHub is the only source of truth.
  Add no local state file. The one exception is retry timing for a failed Guide,
  under `$XDG_STATE_HOME/pr-reviewer-guide-retry`: it says when to try again,
  never what a review found, and losing it only means an earlier retry.
- Keep exactly one comment per persona per pull request, plus one summary and,
  when `PR_AGENT_JOBS` is set, one pr-agent advisory. The advisory never gates,
  never counts as a reply, and is skipped on public repositories unless
  `PR_AGENT_PUBLIC` is set. A failed advisory counts as failed in the tally.
- Review order is `PRIORITY_FILE`, then newest first, then pull requests whose
  Guide failed at their current head. Without failures and without that file it
  is the discovery order, unchanged.
- Keep 2 x `CONFIG__AI_TIMEOUT` < `PR_AGENT_RUN_TIMEOUT` < `PR_AGENT_TIMEOUT`:
  pr-agent tries a timed-out call once more. The test suite checks the defaults.
- `STATUS_DIR` is the dashboard's feed, written through `log_pr` and
  `status_event`. It is display only: never read it back to decide a review, and
  never write findings to it; the dashboard has no login.
- pr-agent runs in its own container without a GitHub token. Only
  `pr-reviewer.sh` talks to GitHub.
- In Docker the GitHub token lives in `GH_CONFIG_DIR`, never in the environment,
  and `HIDE_FROM_MODELS` masks that directory from both model CLIs.
- The summary tallies the persona comments saved at the current head and is
  rewritten whenever it differs from that tally, so a failed summary write is
  repaired on a later tick without another model call. Record failed review
  attempts in the tick log and leave the head eligible for retry.
- Findings carry severity, a changed-file location, failure mode, fix direction,
  and verification.
- Every comment, note, or reply posted into a pull request must identify the
  model and say it is posting for Yoshi, not as Yoshi. Sign it
  `<model> using <skill> on behalf of Yoshi` and never write as though Yoshi
  authored the text. This covers persona comments, the summary, and any ad-hoc
  note a run adds; a reader must never have to guess whether a human wrote it.
  Persona, summary, and pr-agent advisory comments must also display the
  reviewed head's 8-character short SHA visibly (and keep it updated when
  carrying a comment forward) so readers can confirm head currency without
  reading raw HTML markers.
- On public repositories the `security` persona publishes severity and file only.
  The unredacted finding goes to the hand-off board when `HANDOFF_URL` and
  `HANDOFF_TOKEN` are set, and to a mode-600 local file otherwise, on a board
  failure, or under `DRY_RUN`. The comment must name the route that actually
  succeeded; never claim a destination that was not written.
- The board is a delivery channel, not the record: everything there expires
  seven days after a folder's last post. Nothing may depend on reading it back,
  and review state stays in the GitHub comment.
- A re-review of a withheld finding therefore knows only its severity and file.
  The persona re-audits that file at the current head and answers RESOLVED when
  no defect of that severity remains there; "detail unavailable" is never a
  reason for UNRESOLVED.
- `DRY_RUN` must make no outward-facing write, so it never posts to the board.
- Never review archived repositories or draft pull requests.
- `WORK_DIR` basename must be exactly `pr-reviewer`; the reaper refuses to delete
  from directories it cannot confirm are its own, because earlier versions would
  happily wipe operator files if pointed anywhere broad.

## Work Guidance

- Reach for `gh`, `jq`, `git`, `codex`, `claude`, and `curl` (board posting only). Add no
  other dependencies.
- Run without `set -e`; propagate errors with explicit `|| return 1`.
- Isolate failures per pull request. One bad pull request must not end the tick.
- Ticks must be idempotent. Reap stale checkouts rather than assuming the last
  run finished.
- Never silently truncate. A capped tick logs what it deferred; a truncated diff
  says so in the comment and names every file left out.
- `fit_diff` fills `MAX_DIFF_BYTES` whole files at a time, source before
  `GENERATED_PATHS` output. Source that does not fit is reviewed from its own
  patches in extra passes of the same persona (up to `MAX_REVIEW_PASSES`), so
  deletions and removed lines are seen. `split_overflow` breaks passes only
  between files or hunks and repeats the file and hunk headers, and every extra
  pass gets the full changed-file list; the verdict clears only if every pass
  clears and no source was left unread. Generated files left out are listed as
  not reviewed, never as reviewed.

## Verification

- `./test_pr_reviewer.sh`
- `shellcheck -S warning` on each of `pr-reviewer.sh`, `lib/review-core.sh`,
  `test_pr_reviewer.sh`, `install.sh`, `verify_isolation.sh`, `tick-loop.sh`, and
  `pr-agent-worker.sh` individually.
  Linting them together previously masked a real SC2034 warning.
- `bash -n pr-reviewer.sh lib/review-core.sh install.sh verify_isolation.sh`
- `./verify_isolation.sh` after any change to the persona invocation; for the
  Docker stack, `docker compose run --rm reviewer ./verify_isolation.sh`.
- `DRY_RUN=1 ./pr-reviewer.sh` before any behaviour change goes live.

## Child DOX Index

- None.
