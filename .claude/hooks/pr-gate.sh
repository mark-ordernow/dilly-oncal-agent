#!/usr/bin/env bash
# PreToolUse(Bash): the test gate. "Done" is not something the agent declares: `gh pr create` is blocked until
# the fix branch is committed, carries a test, and that test is green. Exit 2 = blocked.
# (The reference oncall-agent gates on Stop; here the worktree is already removed by then, so the gate sits on the PR.)
CMD=$(node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(JSON.parse(s).tool_input?.command||"")}catch{}})')
printf '%s' "$CMD" | grep -Eq 'gh[[:space:]]+pr[[:space:]]+create' || exit 0
deny() { echo "BLOCKED by hook pr-gate: $1" >&2; exit 2; }
LOG=/tmp/dilly-oncall-pr-gate.log

shopt -s nullglob
FOUND=0
for WT in "$CLAUDE_PROJECT_DIR"/worktrees/*/; do
  cd "$WT" || continue
  [[ "$(git branch --show-current)" == bugfix/* ]] || continue
  FOUND=1
  [ -z "$(git status --porcelain)" ] || deny "uncommitted changes in $WT: commit the fix and its test first"
  # the base is whichever of staging / main the branch is closest to
  BASE=$(for b in staging main; do echo "$(git rev-list --count "origin/$b..HEAD" 2>/dev/null || echo 99999) origin/$b"; done | sort -n | head -1 | cut -d' ' -f2)
  TESTS=$(git diff --name-only --diff-filter=AM "$BASE"...HEAD -- 'functions/src/test/*.test.ts' | sed 's|^functions/||')
  [ -n "$TESTS" ] || deny "the branch has no test under functions/src/test/: add the test that reproduces the error"
  # shellcheck disable=SC2086 — TESTS is a list of paths, word splitting is wanted
  if ! (cd functions && npx vitest run $TESTS) >"$LOG" 2>&1; then
    echo "BLOCKED by hook pr-gate: tests are FAILING, no PR yet. Make them green first:" >&2
    tail -30 "$LOG" >&2
    exit 2
  fi
done
[ "$FOUND" -eq 1 ] || deny "no worktree on a bugfix/ branch under $CLAUDE_PROJECT_DIR/worktrees/: open the PR from the fix worktree"
exit 0
