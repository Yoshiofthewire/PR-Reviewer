# PR Reviewer

Reviews every open, non-draft pull request in repositories you own or that
belong to an organization you are in. Each pull request is reviewed by the
`security` persona, which posts and maintains its own comment.

| Persona | Skill | Looks for |
| --- | --- | --- |
| `security` | `security-audit` | Exploitable defects the change introduces |

The `simplicity` (`ponytail-review`) and `hostile` (`hostile-review`) personas
were removed: they never cleared, so the gate was never passable. The
`code-review` persona was removed: it conflicted with `security` and added no value.

The persona re-reviews when the head SHA changes or when anyone replies after
its last comment. A reply is any of the three places GitHub keeps them — an
issue comment, an inline comment on the diff, or a submitted review — because
answering a finding in the Files-changed tab has to count as answering it. An
inline reply reaches the persona with the `path:line` it hangs off; a review
reaches it with its state; a bodiless approval is not a reply. Still not
triggers: editing the pull request description or title, and anything at all on
a closed pull request.

A pull request is reviewed once it has been quiet for `SETTLE_SECONDS`, so a fix
push and the reply announcing it, or a run of quick pushes, cost one review
rather than one each. A new head whose changed files are byte-identical to the
reviewed ones (a clean merge from the base, or from a stacked parent) carries
the existing review forward: the comment's marker moves to the new head and no
model runs. Any change to a file the pull request touches is reviewed again.
The fingerprint, checkout, and diff are all read for the head SHA captured at
the start, and a head that moves mid-tick is left for the next tick, so a push
racing the reviewer cannot pair one revision's review with another's head.

It marks each prior finding RESOLVED, UNRESOLVED, or WITHDRAWN, so a correct
rebuttal can clear a finding without a commit. When nothing actionable remains
it reports CLEARED. A second comment tracks the tally after a persona comment is
saved, and is repaired on a later tick if writing it failed. If a review attempt
produces no result, the tick log records the failure and the reviewer retries in
a later tick.

The reviewer posts comments only and never approves a pull request.

For separate, explicit approval of all open, non-draft Dependabot PRs, use
`approve-dependabot.sh` with an authenticated `gh` account that can review the
repository. It defaults to the current repository, skips archived repositories,
and continues after individual approval failures. It does not merge PRs.

```sh
DRY_RUN=1 ./approve-dependabot.sh owner/repo  # preview
./approve-dependabot.sh owner/repo           # approve
```

## Setup

Requires bash 4+, `gh`, `jq`, `git`, and the `codex` CLI. Keep `claude`
installed and authenticated for automatic fallback. `curl` is needed for the
isolation check and to post findings to a hand-off board. macOS ships bash 3.2, which cannot run this;
`brew install bash` is enough, and the script re-execs itself under it wherever
your PATH happens to put it. `gh` must be logged in with `repo` and `read:org`:

```sh
gh auth login
codex login
./verify_isolation.sh   # proves the sandboxing still holds; costs a few tokens
DRY_RUN=1 ./pr-reviewer.sh
./install.sh
```

`install.sh` enables a systemd user timer that runs a tick every five minutes.
It stops before installing anything if `pr-reviewer-security.service` is present
or its status cannot be checked. Where that service is installed, use it instead
of starting a second reviewer. Otherwise, run a tick on demand with
`systemctl --user start pr-reviewer.service`, or review
every PR that needs it in one go, ignoring `MAX_PRS_PER_TICK`, with
`./pr-reviewer.sh --all`. Read the logs with `journalctl --user -u pr-reviewer.service`.

## Docker

`compose.yaml` runs every reviewer on one host with no CLI logins: both model
CLIs and pr-agent reach their models through one OpenAI- and Anthropic-compatible
gateway (CLIProxyAPI or similar).

```sh
cp .env.example .env && chmod 600 .env                    # gateway URL and key
mkdir -m 700 gh && gh auth token | GH_CONFIG_DIR=$PWD/gh gh auth login --with-token
docker compose build
docker compose run --rm reviewer ./verify_isolation.sh    # costs a few tokens
docker compose run --rm -e DRY_RUN=1 reviewer ./pr-reviewer.sh
docker compose up -d
docker compose logs -f
```

Run one reviewer instance for the GitHub account. Before starting Docker, stop
any existing systemd timer or macOS LaunchAgent for that reviewer.

| Container | Runs | Holds |
| --- | --- | --- |
| `reviewer` | `pr-reviewer.sh` every `TICK_SECONDS` (120) | GitHub login, gateway key |
| `pr-agent` | [pr-agent](https://github.com/The-PR-Agent/pr-agent) `review` on request | gateway key only |
| `dashboard` | a static status page on `DASHBOARD_BIND` (`127.0.0.1:8091`) | nothing |

The dashboard shows when the scanner last ran and is next due, every open pull
request with its state and verdicts, and the last 200 review events. It reads a
feed the reviewer writes to a shared volume: pull request names, titles and
verdicts, never findings. It has no login, so it listens on the host only
unless `DASHBOARD_BIND` names another address; point that at a trusted network.

It follows the system's light or dark theme. The button at the top right
switches between them, and the choice is remembered in that browser.

Beside the security persona, the reviewer hands pr-agent a two-commit copy of the
change over a shared volume and posts what comes back as one more comment (the
Guide), marked advisory. It never gates and is refreshed only when the head
changes. When the security review is already current or carried forward, or the
host runs no personas, a scan still brings a missing or outdated Guide up to date.

A Guide that fails counts as failed in the scan's tally, and the scan exits
non-zero like for any other failure. That pull request then goes to the end of
the next scans, and the Guide is not tried again at the same head for
`GUIDE_RETRY_SECONDS`, twice as long after each further failure up to
`GUIDE_RETRY_MAX_SECONDS`. Such a scan logs when the next try is and counts the
pull request as paused. A new head, or a Guide that succeeds, clears this.
Security reviews are never paused.

pr-agent takes one job at a time and asks its model a second time when a call
times out, so these limits have to fit inside each other:

| Variable | Container | Default | Limits |
| --- | --- | --- | --- |
| `CONFIG__AI_TIMEOUT` | `pr-agent` | 300 | One model call |
| `PR_AGENT_RUN_TIMEOUT` | `pr-agent` | 660 | One whole job: more than two model calls |
| `PR_AGENT_TIMEOUT` | `reviewer` | 720 | The reviewer's wait for a job, not counting time pr-agent spends on other jobs: more than `PR_AGENT_RUN_TIMEOUT` |

pr-agent logs a warning when the first two do not fit. Set all three in `.env`.

Public repositories get it only with `PR_AGENT_PUBLIC=1`: unlike the security
persona, pr-agent's findings are published in full. Its security section is
switched off either way.

All containers run as uid 1000 with a read-only root and no capabilities. The
reviewer alone runs with `seccomp=unconfined`: Codex's sandbox needs user
namespaces, which Docker's default filter refuses. The GitHub login lives in
`./gh`, mounted at `/gh`, and both model CLIs run with that directory masked, so
a pull request that talks a model into reading files cannot reach the token. The
gateway key is in the environment of the model CLIs and is not hidden from them.

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `REPOSITORIES` | empty | Comma-separated allowlist; empty means all |
| `EXCLUDE_REPOSITORIES` | empty | Comma-separated denylist; wins over the allowlist |
| `REVIEW_BOT_LOGINS` | empty | Comma-separated bot logins whose PRs are reviewed anyway, such as your own GitHub App (`my-app` matches `my-app[bot]` and `app/my-app`); other bots stay skipped. `REVIEW_BOT_PRS=1` reviews every bot |
| `MAX_PRS_PER_TICK` | 5 | Pull requests reviewed per tick; up-to-date and settling ones do not count, and only PRs that need a review are deferred; `--all` lifts the cap for one run |
| `REVIEW_JOBS` | 3 | Reviews run at once |
| `PRIORITY_FILE` | `~/.config/pr-reviewer/priority-prs`; `./state/priority-prs` in Docker | Pull requests to review first, in this order, one `owner/repo#number` per line; read at every scan. `#` starts a comment line. Without the file, or with an empty one, the newest come first. Lines that name no pull request in the scan are ignored and logged together in one line. A pull request whose Guide failed at its current head stays last even when listed |
| `GUIDE_RETRY_SECONDS` | 600 | Pause before a failed Guide is tried again at the same head; doubles with each further failure |
| `GUIDE_RETRY_MAX_SECONDS` | 7200 | Longest such pause |
| `SETTLE_SECONDS` | 300 | Quiet time after the last push, comment, or review before a pull request is reviewed |
| `GH_PAUSE` | 60 | Base pause in seconds before retrying a rate-limited GitHub call (×attempt, up to five attempts; waits for the reset when the hourly quota is spent) |
| `MAX_DIFF_BYTES` | 180000 | Diff budget per review pass in bytes, filled whole files at a time with source first. Source that does not fit is reviewed from its own patches in extra passes; the comment lists every file left out of the first pass |
| `MAX_REVIEW_PASSES` | 5 | Most extra passes per persona. A pull request whose source needs more is not reviewed past the first pass and cannot clear; the comment says to split it |
| `CODEX_REFUSAL_WAIT` | 15 | Seconds before asking again when OpenAI refuses a response with its hardware-key error. Only the refused pass runs again, at most three attempts, the second wait twice as long; any other failure ends the review as before |
| `GENERATED_PATHS` | `(^\|/)dist/.*[.](js\|css\|html\|map)$\|[.]min[.](js\|css)$\|[.]map$` | awk regex for built bundles, dropped before any source file when the diff is over budget and listed as not reviewed. Quoted (unusual) file names are always source. Use brackets, not backslashes |
| `DRY_RUN` | unset | Print comment bodies instead of posting them |
| `HANDOFF_URL` | empty | Hand-off board base URL; unset means deliver full findings to a local file instead |
| `HANDOFF_TOKEN` | empty | Bearer token for that board; both must be set for board delivery |
| `REVIEW_BACKEND` | `codex` | `codex` (Claude fallback) or `claude` (Claude only); `--backend codex\|claude` overrides it. For the timer, set it in `~/.config/pr-reviewer/env`, which overrides the unit |
| `CODEX_MODEL` | `gpt-6.1-sol` | Primary review model |
| `CLAUDE_MODEL` | `claude-opus-5-5` | Claude fallback model |
| `SECURITY_SKILL_FILE` | `$CODEX_HOME/skills/security-audit/SKILL.md` (home defaults to `~/.codex`) | Trusted local skill supplied to Codex; install its companion files alongside it |
| `REASONING_EFFORT` | `high` | Effort for every persona |
| `WORK_DIR` | `$XDG_RUNTIME_DIR/pr-reviewer`, or `/tmp/pr-reviewer` | Throwaway checkout directory; basename must be `pr-reviewer` because the reaper refuses to delete from directories it cannot confirm are its own |

An unchanged pull request costs nothing beyond five API calls; only a changed
one spends tokens.

Codex is tried first for each review. If it is missing, fails, or returns no
final message, the runner retries once with Claude. If both fail, no persona
comment is replaced and the tick continues with other PRs. Findings do not
trigger fallback. Comments and delivered reports identify the model that
actually produced the review. Both runners use `REASONING_EFFORT`.

## How PR code is contained

Each review reads a throwaway shallow clone of the PR head. Codex starts in
a separate empty directory so checkout configuration cannot load. It ignores
user configuration and execution rules, suppresses automatic instruction and
skill discovery, and receives the trusted security skill explicitly. Plugins,
apps, hooks, browser/computer tools, web search, and delegation are disabled.
The command environment inherits no operator variables or login-shell setup.

Codex uses the OS read-only sandbox with approval set to `never`: it can run
commands to read context, but cannot write files or access the network through
those commands. This differs from Claude's tool allowlist, which exposes no
shell at all. `verify_isolation.sh` exercises the production Codex invocation
against hostile instruction/config files and attempts actual writes and
network access. Run it on every operator machine; sandbox support is required.

Claude retains this invocation:

```
claude -p --no-session-persistence --strict-mcp-config --setting-sources user \
       --tools "Skill,Read,Grep,Glob" --model <m> --effort <e> --system-prompt <sp>
```

Three properties this relies on were measured, not assumed, and are re-checked by
`./verify_isolation.sh`:

- `--safe-mode` strips user skills, so it cannot be used here.
- Without `--setting-sources user`, a `CLAUDE.md` inside the checkout is obeyed
  as instructions.
- `--tools` alone does not restrict MCP tools; without `--strict-mcp-config` a
  reviewer is offered Gmail, Firebase deploy, and Playwright code execution.

Belt and braces: `CLAUDE.md`, `AGENTS.md`, `.claude/`, `.codex/`, and `.agents/` in the
checkout are renamed with a `.quarantined` suffix before review, so they are
readable as data but are not auto-loaded. The runner owns the comment envelope
and model signature; neither reviewer receives GitHub write tools.

On public repositories the `security` persona posts severity and file only.
Posting an unfixed exploitable finding to a public comment is disclosure. The
full finding is delivered out of band instead, and the comment names wherever it
actually went — never an empty promise that something exists.

Delivery order:

1. **The hand-off board (MySlop)**, when `HANDOFF_URL` and `HANDOFF_TOKEN` are
   set. One folder per pull request (`pr-reviewer-<owner>-<repo>-<number>`); each
   review appends a post to it, so the folder reads as that pull request's
   history. The comment links to the folder. The board is login-gated for the
   human, and its content **expires seven days after the last post** — it is a
   delivery channel, not the record.
2. **A local file**, when the board is unconfigured, when a board call fails, or
   under `DRY_RUN` (posting is an outward-facing write, so a dry run never makes
   one). Written to
   `${XDG_STATE_HOME:-$HOME/.local/state}/pr-reviewer/<owner>-<repo>-<number>-<sha>.md`,
   mode 600, before redaction. A dry run says on stderr where the post would have
   gone.

If both routes fail, the comment says the report could not be delivered and the
tick reports a failure.

Set the board credentials where the timer can read them but other users cannot:

```sh
mkdir -p ~/.config/pr-reviewer
cat >~/.config/pr-reviewer/env <<'EOF'
HANDOFF_URL=https://myslop.example
HANDOFF_TOKEN=<the UUID minted for this machine>
EOF
chmod 600 ~/.config/pr-reviewer/env
```

`systemd/pr-reviewer.service` reads that file if it exists and starts fine
without it.

Every invocation takes an flock at `${XDG_STATE_HOME:-$HOME/.local/state}/pr-reviewer.lock`
before doing any work, whether started by the timer or run directly, so a slow
tick cannot have its checkout deleted out from under it by a concurrent one. A
second concurrent run exits quietly.

## Development

```sh
./test_pr_reviewer.sh
for f in pr-reviewer.sh lib/review-core.sh test_pr_reviewer.sh install.sh verify_isolation.sh; do
  shellcheck -S warning "$f"
done
```
