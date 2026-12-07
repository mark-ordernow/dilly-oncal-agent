#!/usr/bin/env bash
# Local worker: opens an interactive Claude session on this machine for the unhandled `bugfix` issues.
# Run it by hand in a terminal (an interactive session needs one, so it cannot run from launchd/cron).
# It spends no tokens while the queue is empty: Claude is started only when an open `bugfix` issue has no comment yet.
#   ./worker.sh
set -euo pipefail
cd "$(dirname "$0")"

REPO=Channel-Platform-Service/ordernow-client
APP_DIR=/Users/mark/Desktop/projects/dilly/ordernow-client
MAX_ISSUES=2 # per run; the rest wait for the next run

# One run at a time: a fix can take longer than the schedule interval.
# ponytail: mkdir lock; a run killed with SIGKILL leaves it behind until reboot clears /tmp (or `rmdir` it by hand)
LOCK=/tmp/dilly-oncall-worker.lock
mkdir "$LOCK" 2>/dev/null || { echo "another run is in progress"; exit 0; }
trap 'rmdir "$LOCK"' EXIT

# Stand-in for the log sink + reportFunctionErrors: opens the issues from this machine.
# Delete this line once that function is deployed; until then both can run side by side (same dedupe).
node functions/poll.js

# The queue: open issues created from a log (title ends with a fingerprint) that nobody commented on yet.
# The worker's own comment is what takes an issue off the queue.
ISSUES=$(gh issue list --repo "$REPO" --label bugfix --state open --limit 50 --json number,title,comments,createdAt \
  --jq "[.[] | select((.comments | length) == 0 and (.title | test(\"\\\\[[0-9a-f]{12}\\\\]\$\")))] | sort_by(.createdAt) | .[:$MAX_ISSUES] | map(\"#\(.number)\") | join(\" \")")
if [[ -z "$ISSUES" ]]; then echo "queue empty"; exit 0; fi
echo "handling $ISSUES"

# The flags: limited tools and rules. dontAsk never stops to ask: it refuses everything that is not allowed here.
# The hooks in .claude/worker-settings.json are the inner layer: they read the whole command and block the shortcuts.
# --setting-sources project keeps this machine's personal plugins and hooks out of the run.
PROMPT=$(cat worker-prompt.md)
claude "${PROMPT//\{\{ISSUES\}\}/$ISSUES}" \
  --settings .claude/worker-settings.json \
  --setting-sources project \
  --strict-mcp-config --mcp-config '{"mcpServers":{}}' \
  --add-dir "$APP_DIR" \
  --permission-mode dontAsk \
  --tools "Skill,Bash,Read,Edit,Write,Grep,Glob" \
  --allowedTools Skill Read Grep Glob Edit Write "Bash(git *)" "Bash(gh *)" "Bash(npm *)" "Bash(npx *)"
