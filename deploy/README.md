# Deploy files, 2026-12-22 — do not merge this branch

For one Docker host that runs the Guide only. Base: #21 at
988f246964423089a397c80de0aad4508f9124bf, plus that host's local parts: the
submodule fetch, the dashboard's Guide state, `CODEX_DENY_READ` and
`NO_CLAUDE_FALLBACK`. Nothing else differs from #21.

`lib/review-core.sh`, `compose.yaml` and the dashboard stay as they are on the
host. The empty `PERSONA_ORDER` is not in these two files: the repository sets
that list in `lib/review-core.sh`, so do not replace that file, and check that it
is empty there before the build (`grep -n '^PERSONA_ORDER' lib/review-core.sh`).

| File | Goes to |
| --- | --- |
| `pr-reviewer.sh`, `pr-agent-worker.sh` | the source directory; always both together |
| `compose.override.lines.yaml` | lines to add to `compose.override.yaml` |
| `standin.sh` | nowhere; it is the test run |

## Deploy

In the source directory, with `D` set to a fresh clone's `deploy` directory:

```sh
(cd "$D" && sha256sum -c SHA256SUMS)
B=../backup-$(date +%Y%m%d-%H%M%S); mkdir -m 700 "$B"
cp -p pr-reviewer.sh pr-agent-worker.sh compose.override.yaml "$B"/
docker compose images reviewer pr-agent          # the image names used below
docker tag pr-reviewers-reviewer pr-reviewers-reviewer:before-20261222
docker tag pr-reviewers-pr-agent pr-reviewers-pr-agent:before-20261222

cat "$D/pr-reviewer.sh" >pr-reviewer.sh          # cat keeps owner and mode
cat "$D/pr-agent-worker.sh" >pr-agent-worker.sh
# add the lines to compose.override.yaml, then:
docker compose config --quiet
docker compose config | grep -E 'TIMEOUT|PRIORITY_FILE'
docker compose build reviewer pr-agent
docker compose stop reviewer pr-agent
docker compose up -d reviewer pr-agent
```

`reviewer` and `pr-agent` must be rebuilt and recreated: the scripts are copied
into their images, so a restart is not enough. `dashboard` is not touched; it
shows the new state as the plain word "pause".

Stop both before starting: with the old worker every Guide counts as failed.
Stopping during a scan drops that scan's jobs; the next scan starts them again.

Check: `docker compose exec reviewer sha256sum pr-reviewer.sh` and
`docker compose exec pr-agent sha256sum /scripts/pr-agent-worker.sh` match
`SHA256SUMS`, and the first scan in `docker compose logs -f reviewer` ends with
the tally.

The priority list is `state/priority-prs`, one `owner/repo#number` per line,
readable by uid 1000. It is read at every scan and needs no restart.

## Back

```sh
docker compose stop reviewer pr-agent
cp -p "$B"/pr-reviewer.sh "$B"/pr-agent-worker.sh "$B"/compose.override.yaml .
docker tag pr-reviewers-reviewer:before-20261222 pr-reviewers-reviewer
docker tag pr-reviewers-pr-agent:before-20261222 pr-reviewers-pr-agent
docker compose up -d --no-build reviewer pr-agent
```

The retry records in `state/pr-reviewer-guide-retry` can stay; the old script
does not read them.

## Test

`./test_pr_reviewer.sh` with these two files in place of the repository's, and
`deploy/standin.sh deploy .`: whole scans with stand-ins for `gh` and pr-agent.
