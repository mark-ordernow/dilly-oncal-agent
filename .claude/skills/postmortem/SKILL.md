---
name: postmortem
description: Write a blameless postmortem after a `bugfix` issue of ordernow-client has been handled. Use it once the fix PR is merged, when someone says "write a postmortem", "summarise the incident", "incident report for issue #N", or for a periodic review of past incidents.
---

# Postmortem: blameless, and it produces work

Sources: the GitHub issue (title, raw log, creation time, the worker's comment), the merged PR that says `Fixes #<issue>` (root cause, test, review, merge time), and Cloud Logging for how often and how long the error occurred. Read them with `gh issue view`, `gh pr view` and `gcloud logging read`; change nothing.

## Principles
- **Name nobody.** Ask "which system allowed this to happen", not "who caused it".
- Every action item has **an owner role and a date**, otherwise it does not exist.
- Separate what **was fixed** from what **prevents it from happening again**. A postmortem with only a fix is a failed postmortem.

## Required structure
1. **Summary**: 3 sentences: what happened, who was affected, how long it lasted.
2. **Impact**: number of failing requests, time window, which function / endpoint, which environment.
3. **Timeline**: first occurrence in the logs → issue opened → PR opened → merged → deployed. Real times, in local time.
4. **Root cause**: down to the mechanism, not just "missing null check". Why could that reach a deployed environment?
5. **Why it was not caught earlier**: missing test? missing validation? an error class the log filter drops?
6. **What was done**: the fix, which PR.
7. **Prevention**: 2–4 action items, each with an owner role and a deadline.
8. **What we learned**: including what worked well.

## Output
Write `postmortems/<date>-<issue-number>.md` in the dilly-oncall folder, in English. Do not change code while writing a postmortem.
