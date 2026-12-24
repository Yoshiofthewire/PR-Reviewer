#!/usr/bin/env bash
# Pure review logic. No network, no filesystem writes, no side effects.
# Sourced by pr-reviewer.sh and by test_pr_reviewer.sh.

# Comma-separated allowlist/denylist membership, spaces tolerated.
repo_allowed() { # repo_allowed <repo>
  local repo="$1" allow="${REPOSITORIES:-}" deny="${EXCLUDE_REPOSITORIES:-}"
  allow="${allow// /}"
  deny="${deny// /}"
  case ",$deny," in *",$repo,"*) return 1 ;; esac
  [[ -z $allow ]] && return 0
  case ",$allow," in *",$repo,"*) return 0 ;; esac
  return 1
}

# Comma-separated branch prefix denylist (e.g. "chore/cleanup-,dependabot/").
branch_excluded() { # branch_excluded <branch-name>
  local branch="$1" prefixes="${EXCLUDE_BRANCH_PREFIXES-}" p
  [[ -n $branch && -n $prefixes ]] || return 1
  local -a list=()
  IFS=, read -ra list <<<"$prefixes"
  for p in "${list[@]}"; do
    p="${p#"${p%%[![:space:]]*}"}"
    p="${p%"${p##*[![:space:]]}"}"
    [[ -n $p && $branch == "$p"* ]] && return 0
  done
  return 1
}

# Branch exclusions apply only to same-repository PRs from an operator-trusted
# author (EXCLUDE_BRANCH_AUTHORS, defaulting to the runner login).
author_trusted_for_branch_skip() { # author_trusted_for_branch_skip <author> <runner>
  local author="$1" runner="$2" allowed="${EXCLUDE_BRANCH_AUTHORS-}" a
  [[ -n $author ]] || return 1
  [[ -z $allowed ]] && allowed="$runner"
  local -a list=()
  IFS=, read -ra list <<<"$allowed"
  for a in "${list[@]}"; do
    a="${a#"${a%%[![:space:]]*}"}"
    a="${a%"${a##*[![:space:]]}"}"
    [[ -n $a && ${author,,} == "${a,,}" ]] && return 0
  done
  return 1
}

state_emit() { # state_emit <persona> <head> <seen> <verdict> [change-fingerprint]
  printf '<!-- pr-reviewer persona=%s head=%s seen=%s verdict=%s%s -->' "$1" "$2" "$3" "$4" \
    "${5:+ files=$5}"
}

state_field() { # state_field <comment-body> <field>
  local body="$1" field="$2" block re
  block=$(grep -o -m1 '<!-- pr-reviewer [^>]*-->' <<<"$body")
  [[ -n $block ]] || return 0
  re="[[:space:]]$field=([^[:space:]]+)"
  [[ $block =~ $re ]] && printf '%s' "${BASH_REMATCH[1]}"
  return 0
}

# ISO 8601 UTC timestamps compare correctly as strings. A new head whose
# change fingerprint matches the reviewed one (a clean merge from the base)
# counts as unchanged.
needs_review() { # needs_review <state-head> <state-seen> <current-head> <newest-reply> [state-fp] [current-fp]
  local state_head="$1" state_seen="$2" cur_head="$3" newest="$4" state_fp="${5:-}" cur_fp="${6:-}"
  [[ -z $state_head ]] && return 0
  [[ $state_head != "$cur_head" && ( -z $state_fp || $state_fp != "$cur_fp" ) ]] && return 0
  [[ -z $newest ]] && return 1
  [[ -z $state_seen ]] && return 0
  [[ $newest > $state_seen ]] && return 0
  return 1
}

seconds_since() { # seconds_since <iso8601-utc> <now-epoch>; prints nothing for a bad timestamp
  jq -rn --arg t "$1" --argjson now "$2" '$now - ($t | fromdateiso8601)' 2>/dev/null
}

# Security only. simplicity/ponytail-review and hostile/hostile-review were
# dropped: they never cleared. code-review was dropped: it conflicted with
# security and added no value.
PERSONA_ORDER=(security)
declare -A PERSONA_SKILL=([security]=security-audit)
declare -A PERSONA_TITLE=([security]="Security review")

signature() { # signature <model> <skill>
  printf '*%s using %s on behalf of Yoshi*' "$1" "$2"
}

render_comment() { # render_comment <persona> <model> <head> <seen> <verdict> <body> [change-fingerprint]
  local persona="$1" model="$2" head="$3" seen="$4" verdict="$5" body="$6" fp="${7:-}" status
  status="changes required"
  [[ $verdict == cleared ]] && status="cleared"
  printf '%s\n## %s - %s (`%s`)\n\n%s\n\n---\n%s\n' \
    "$(state_emit "$persona" "$head" "$seen" "$verdict" "$fp")" \
    "${PERSONA_TITLE[$persona]}" "$status" "${head:0:8}" "$body" \
    "$(signature "$model" "${PERSONA_SKILL[$persona]}")"
}

# Rewrites the state marker and the visible heading's short SHA when carrying an
# existing persona comment forward to a new head with unchanged files.
carry_comment_body() { # carry_comment_body <persona> <new-head> <seen> <verdict> <fp> <prior-body>
  local persona="$1" head="$2" seen="$3" verdict="$4" fp="$5" prior="$6"
  local rest heading tail short="${head:0:8}"
  rest="${prior#*$'\n'}"
  heading="${rest%%$'\n'*}"
  if [[ $rest == *$'\n'* ]]; then
    tail=$'\n'"${rest#*$'\n'}"
  else
    tail=""
  fi
  if [[ $heading == '## '* ]]; then
    if [[ $heading =~ ^(.+)[[:space:]]\(\`[0-9A-Za-z._-]+\`\)$ ]]; then
      heading="${BASH_REMATCH[1]} (\`${short}\`)"
    else
      heading="${heading} (\`${short}\`)"
    fi
  fi
  printf '%s\n%s%s' "$(state_emit "$persona" "$head" "$seen" "$verdict" "$fp")" "$heading" "$tail"
}

render_summary() { # render_summary <head> <seen> <cleared-count> <status-lines>
  local head="$1" seen="$2" cleared="$3" lines="$4" verdict=open
  [[ $cleared -eq ${#PERSONA_ORDER[@]} ]] && verdict=cleared
  printf '%s\n## Autonomous review - %s/%s personas cleared (`%s`)\n\n%s\n\n_Merging remains a human decision; this bot never approves._\n' \
    "$(state_emit summary "$head" "$seen" "$verdict")" \
    "$cleared" "${#PERSONA_ORDER[@]}" "${head:0:8}" "$lines"
}

# Fails closed: anything that isn't unambiguously private (isPrivate:true) is
# treated as public. Over-redacting a private repo is a cosmetic annoyance;
# under-redacting a public one is a disclosure, so ambiguity must resolve to 1.
visibility_flag() { # visibility_flag <gh repo view --json isPrivate output>
  local out
  out=$(jq -r 'if .isPrivate == true then 0 else 1 end' <<<"$1" 2>/dev/null)
  [[ $out == 0 || $out == 1 ]] && printf '%s' "$out" || printf '1'
}

# Publishing an exploitable finding against an unfixed public branch is
# uncoordinated disclosure, so public security reports name severity and file only.
# <report-reference> must be where the caller actually delivered the full finding
# -- a hand-off board URL or a local path -- or empty if every route failed; this
# function performs no I/O itself and never checks that the reference resolves.
redact_findings() { # redact_findings <persona> <is-public 0|1> <body> [report-reference]
  local persona="$1" public="$2" body="$3" ref="${4:-}" line sev="P?" file
  local withheld='Detail withheld: this repository is public, and posting an unfixed finding here would be public disclosure.'
  if [[ $persona != security || $public != 1 ]]; then
    printf '%s' "$body"
    return 0
  fi
  case $ref in
    http://*|https://*)
      printf '%s The full report was posted to the hand-off board at %s, where it is readable by the operator and expires seven days after the last post.\n' \
        "$withheld" "$ref"
      ;;
    ?*)
      printf '%s The full report was written to `%s`.\n' "$withheld" "$ref"
      ;;
    *)
      printf '%s The full report could not be delivered anywhere; check the operator logs.\n' "$withheld"
      ;;
  esac
  while IFS= read -r line; do
    if [[ $line =~ ^\#\#\#[[:space:]]\[(P[0-9])\] ]]; then
      sev="${BASH_REMATCH[1]}"
    elif [[ $line =~ ^-[[:space:]]Location:[[:space:]]\`([^:\`]+) ]]; then
      file="${BASH_REMATCH[1]}"
      printf '\n- %s in `%s`' "$sev" "$file"
    fi
  done <<<"$body"
  printf '\n'
}

# Board slugs are lowercase letters, digits and hyphens, must start with a
# letter or digit, and are capped at 64 characters. One folder per pull request:
# a re-review appends a post to the same folder rather than opening a new one.
handoff_slug() { # handoff_slug <repo> <number>
  local slug
  slug=$(printf 'pr-reviewer-%s-%s' "$1" "$2" |
    tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//')
  slug=${slug:0:64}
  while [[ $slug == *- ]]; do slug=${slug%-}; done
  printf '%s' "$slug"
}

# The board post carries what the public comment cannot: the finding in full.
# It names the pull request and head sha because the reader arrives from the
# board, with no idea which review this is.
handoff_post_body() { # handoff_post_body <repo> <number> <head> <model> <verdict> <body>
  local repo="$1" number="$2" head="$3" model="$4" verdict="$5" body="$6" status
  status="changes required"
  [[ $verdict == cleared ]] && status="cleared"
  printf '## %s#%s - security review %s\n\n- Pull request: https://github.com/%s/pull/%s\n- Head: `%s`\n\nThe pull request is public, so its comment names severity and file only. The finding in full:\n\n%s\n\n---\n%s\n' \
    "$repo" "$number" "$status" "$repo" "$number" "$head" "$body" \
    "$(signature "$model" "${PERSONA_SKILL[security]}")"
}

# Why repo_allowed rejected a repo. Logging only; never gates behaviour.
repo_filter_reason() { # repo_filter_reason <repo>
  local repo="$1" deny="${EXCLUDE_REPOSITORIES:-}"
  deny="${deny// /}"
  case ",$deny," in
    *",$repo,"*) printf 'excluded by EXCLUDE_REPOSITORIES'; return 0 ;;
  esac
  printf 'not in REPOSITORIES allowlist'
}

# Fit a unified diff (stdin) into <max-bytes> whole files at a time: source files
# first in diff order, then files whose path matches <generated-regex>, so built
# bundles are what get left out. Mode "diff" prints the fitted diff; "omitted"
# prints "<source|generated>\t<path>" for each file left out; "overflow" prints
# the full patches of the source files left out, for the extra review passes.
fit_diff() { # fit_diff <max-bytes> <generated-regex> <diff|omitted|overflow>
  LC_ALL=C awk -v max="$1" -v gen="$2" -v mode="$3" '
    function close_section() {
      if (!n) return
      body[n] = cur
      # A rename is generated only when both of git'"'"'s one-path-per-line names are
      # plain (unquoted) and match; build output is renamed on every hash change.
      if (!plain && rfrom != "" && rto != "" && rfrom !~ /^"/ && rto !~ /^"/ &&
          gen != "" && rfrom ~ gen && rto ~ gen) { path[n] = rto; isgen[n] = 1 }
    }
    /^diff --git / {
      close_section()
      n++; cur = $0 "\n"; rfrom = ""; rto = ""
      # Accept only "a/P b/P" with identical halves. Quoted, renamed or otherwise
      # ambiguous headers keep their raw text and are never called generated by
      # the header alone, so a name such as "dist/a.js b/x.go" cannot ride out.
      rest = substr($0, 12); half = (length(rest) - 1) / 2; p = rest; plain = 0
      if (half == int(half) && substr(rest, 1, 2) == "a/" && substr(rest, half + 2, 2) == "b/" &&
          substr(rest, 3, half - 2) == substr(rest, half + 4)) { p = substr(rest, 3, half - 2); plain = 1 }
      path[n] = p; isgen[n] = (plain && gen != "" && p ~ gen)
      next
    }
    n && /^rename from / && cur !~ /\n@@/ { rfrom = substr($0, 13) }
    n && /^rename to / && cur !~ /\n@@/ { rto = substr($0, 11) }
    { if (n) cur = cur $0 "\n"; else pre = pre $0 "\n" }
    END {
      close_section()
      used = length(pre); out = pre
      for (pass = 0; pass < 2; pass++)
        for (i = 1; i <= n; i++) if (isgen[i] == pass) {
          if (used + length(body[i]) <= max) { out = out body[i]; used += length(body[i]) }
          else {
            left = left (pass ? "generated" : "source") "\t" path[i] "\n"
            if (!pass) over = over body[i]
          }
        }
      printf "%s", (mode == "diff" ? out : mode == "overflow" ? over : left)
    }'
}

# The comment note for files fit_diff left out; empty when nothing was.
omission_note() { # omission_note <fit_diff omitted output> <label for source files>
  local kind label names
  [[ -n $1 ]] || return 0
  printf '\n\n> Review input was truncated to stay under the size limit; changes to %s file(s) were left out of the diff.' \
    "$(grep -c '' <<<"$1")"
  for kind in source generated; do
    # File names come from the PR author: strip backticks so none closes the code span.
    names=$(awk -F'\t' -v k="$kind" '$1 == k { n = $2; gsub(/`/, "", n); if (c++ < 20) printf "%s`%s`", (c > 1 ? ", " : ""), n }
      END { if (c > 20) printf ", and %d more", c - 20 }' <<<"$1")
    [[ -n $names ]] || continue
    if [[ $kind == source ]]; then
      label=$2
    else
      label='Generated, not reviewed (CI must rebuild them from source and compare)'
    fi
    printf '\n> - %s: %s' "$label" "$names"
  done
  printf '\n'
}
