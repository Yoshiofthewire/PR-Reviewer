#!/usr/bin/env bash
# Install the user timer. Idempotent: safe to re-run after editing the units.
set -uo pipefail
cd "$(dirname "$0")" || exit 1

# Avoid starting a second security scanner when a dedicated unit is installed.
security_state=$(systemctl --user show pr-reviewer-security.service --property=LoadState --value) || {
  echo "Cannot inspect pr-reviewer-security.service; installation stopped." >&2
  exit 1
}
if [[ $security_state != not-found ]]; then
  echo "pr-reviewer-security.service is present (load state: $security_state); installation stopped to avoid a second reviewer." >&2
  exit 1
fi

units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
mkdir -p "$units" "${XDG_STATE_HOME:-$HOME/.local/state}" || exit 1
install -m644 systemd/pr-reviewer.service systemd/pr-reviewer.timer "$units/" || exit 1
systemctl --user daemon-reload || exit 1
systemctl --user enable --now pr-reviewer.timer || exit 1
systemctl --user list-timers pr-reviewer.timer --no-pager
