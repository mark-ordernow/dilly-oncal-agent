#!/usr/bin/env bash
# PreToolUse(Write|Edit): the worker writes only inside its fix worktree and never edits the rules that bind it
# (hooks, settings, the worker itself), CI, or environment files. Exit 2 = blocked.
FILE=$(node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(JSON.parse(s).tool_input?.file_path||"")}catch{}})')
[ -z "$FILE" ] && exit 0
deny() { echo "BLOCKED by hook protect-self: $1. File: $FILE" >&2; exit 2; }

case "$FILE" in
  */../*)                               deny "path with .." ;;
  "$CLAUDE_PROJECT_DIR"/worktrees/*)    ;;
  *)                                    deny "only files inside $CLAUDE_PROJECT_DIR/worktrees/ may be written; everything else belongs to a human" ;;
esac
case "$FILE" in
  */.claude/*|*/.github/*)              deny "agent rules and CI are off limits, report to a human instead" ;;
  */.env|*/.env.*|*.env)                deny "environment files are off limits" ;;
esac
exit 0
