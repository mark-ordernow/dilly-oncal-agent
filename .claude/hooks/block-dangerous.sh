#!/usr/bin/env bash
# PreToolUse(Bash): the rule layer of the worker. It does not depend on Claude "remembering" the rules.
# It reads the WHOLE command string, so it also catches `git -C <dir> …`, `&&` chains and pipes.
# Exit 2 = blocked; the text on stderr is shown to the agent.
# Allows the WORK (push a bugfix/ branch, open a PR), blocks the SHORTCUTS.
CMD=$(node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{process.stdout.write(JSON.parse(s).tool_input?.command||"")}catch{}})')
deny() { echo "BLOCKED by hook block-dangerous: $1. Command: $CMD" >&2; exit 2; }
has() { printf '%s' "$CMD" | grep -Eq -- "$1"; }
count() { printf '%s' "$CMD" | grep -oE -- "$1" | wc -l; }

has '(^|[;&|[:space:]])rm[[:space:]]+-[a-zA-Z]*r'                   && deny "recursive delete (remove a worktree with: git worktree remove)"
has '(^|[;&|[:space:]])sudo[[:space:]]'                             && deny "sudo"
has 'curl[^|]*\|[[:space:]]*(ba|z)?sh'                              && deny "piping the internet into a shell"
has '(^|[;&|[:space:]])(cat|less|head|tail|source)[[:space:]]+[^|;&]*\.env' && deny "reading an env file"
has '(^|[;&|[:space:]])(firebase|gcloud)[[:space:]]'                && deny "touching the real Firebase / Google Cloud project"
has 'npm[^;&|]*[[:space:]]run[[:space:]]+(deploy|e2e)'              && deny "deploy and e2e are not the agent's to run"
has 'gh[[:space:]]+pr[[:space:]]+merge'                             && deny "the agent never merges; a human reviews the PR"
has 'gh[[:space:]]+issue[[:space:]]+(close|delete)'                 && deny "the agent never closes an issue"

# Every push must be exactly `git push -u origin bugfix/<slug>`: no force, no refspec, no other branch.
# ponytail: the word "push" inside a git commit message also counts as a push and is blocked; reword the message
ALL=$(count 'git[^;&|]*[[:space:]]push([[:space:]]|$)')
GOOD=$(count 'git[^;&|]*[[:space:]]push[[:space:]]+(-u[[:space:]]+|--set-upstream[[:space:]]+)?origin[[:space:]]+bugfix/[A-Za-z0-9._/-]+[[:space:]]*($|[;&|])')
[ "$ALL" -eq "$GOOD" ] || deny "the only push allowed is: git push -u origin bugfix/<slug>"
exit 0
