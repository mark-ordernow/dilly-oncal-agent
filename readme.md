# dilly-oncall

Reads the error logs of Firebase Functions (the `ordernow-client` backend) and opens one GitHub issue per distinct error. Each issue carries the `bugfix` label so that a Claude agent running in the cloud can analyse it, fix it and open a pull request.

No code lives in the app's source: everything is read from Cloud Logging.

## Overall flow

```
 The app's Firebase Functions         (named staging…, codebase "dilly")
        │  write logs to stdout/stderr
        ▼
 Cloud Logging
        │  log sink "function-errors"  (filter lives in setup.sh)
        ▼
 Pub/Sub topic "function-errors"
        │  one log entry = one message
        ▼
 reportFunctionErrors                 (functions/, codebase "oncall")
        │  GitHub REST API, secret GITHUB_AUTOFIX_TOKEN
        ▼
 GitHub issue, label "bugfix"        (repo Channel-Platform-Service/ordernow-client)
        │  issues.opened event
        ▼
 Claude agent in the cloud            (prompt: agent-prompt.md)
        │
        ▼
 Pull request into staging / main
```

## Sink filter

The sink forwards a log entry to the topic only when the entry meets all of these conditions:

| Condition | Reason |
|---|---|
| Service name matches the regex (default `^staging`) | Picks the environment: `staging…` uses the `dilly-staging` database, `production…` uses `dilly-production` |
| Codebase is `dilly` | Leaves out the functions of the `dilly-crm` codebase. It is also what keeps the logs of `reportFunctionErrors` itself (codebase `oncall`) from coming back to the topic |
| Not a request log | 5xx request logs carry no stack trace |
| `severity >= ERROR`, or the text contains `[error]` | The backend's `console.error` is logged with severity `DEFAULT`, so it has to be caught by the `[error]` prefix as well |
| Not `BadRequestError`, `UnauthorizedError`, `ForbiddenError`, `NotFoundError`, `ConflictError`, `ServiceUnavailableError`, `ZodError`, `HttpError` | Errors thrown on purpose (4xx, an external service being down); the agent cannot fix them |

## How the function handles one log entry

```
 log entry
    │
    ▼
 no content? ───────────────────────────────── yes ──▶ ignored
    │ no
    ▼
 compute fingerprint
    │
    ▼
 fingerprint seen in the last 10 minutes (RAM)? yes ──▶ duplicate
    │ no
    ▼
 GET the 100 newest issues labelled "bugfix"
    │
    ▼
 an issue with the same fingerprint is open,
 or was closed less than 3 days ago? ───────── yes ──▶ duplicate
    │ no
    ▼
 already 10 open issues? ───────────────────── yes ──▶ capped
    │ no
    ▼
 POST a new issue ─────────────────────────────────▶ created
```

| Outcome | Meaning |
|---|---|
| `ignored` | The entry has no text; skipped |
| `duplicate` | This error already has an issue (open or recently closed). No new issue is opened, so the agent is not called again |
| `capped` | Too many issues are open; a brake for error storms |
| `created` | A new issue was opened |

The function runs as a single instance and handles one message at a time (`maxInstances: 1`, `concurrency: 1`), because deduplication is "list the issues, then create". When it fails it logs a `warn` and does not rethrow, so it cannot start a loop of its own.

### Fingerprint

The fingerprint identifies "the same error". It is the first 12 characters of a SHA-1 computed over two parts:

1. The first line of the log, with the `[error]` prefix removed and every word that contains a digit replaced by `#` (ids, uuids, phone numbers, counters).
2. The file path of the first stack frame that belongs to the app's code (`/workspace/lib/…js`), without the line number, since line numbers change on every deploy.

The fingerprint sits at the end of the issue title, for example `ServiceUnavailableError: Order Now service unavailable [909a0891747a]`, and is what the function uses to find a duplicate issue.

### Issue content

- Title: the first line of the error (up to 120 characters) plus the fingerprint.
- Body: the name of the function that logged the error, the time, and the raw log (up to 6000 characters) inside a code block. The log is untrusted data, so the code block keeps it from rendering as markdown or @mentioning anyone.

## How the agent handles an issue

The full rules are in `agent-prompt.md`; this is a summary. The agent fixes an error only when it is caused by **wrong code logic**; in every other case it opens no PR and comments its assessment on the issue.

```
 issue labelled "bugfix"
    │
    ▼
 check out the running branch    (staging… → staging, production… → main)
    │
    ▼
 reproduced by a failing test? ──────────────── no ──▶ comment on the issue, no PR
    │ yes
    ▼
 caused by wrong code logic? ────────────────── no ──▶ comment on the issue, no PR
    │ yes
    ▼
 fix lives entirely in the repo's code? ─────── no ──▶ comment on the issue, no PR
    │ yes
    ▼
 confidence 60% or higher? ──────────────────── no ──▶ comment on the issue, no PR
    │ yes
    ▼
 minimal fix, test passes ──▶ pull request ("Fixes #<issue number>")
```

| Kind of error | Examples | What the agent does |
|---|---|---|
| Wrong code logic | Wrong condition or branch, wrong calculation, missing null / empty handling, missing `await`, wrong function or argument | Fixes it, adds a test, opens a PR |
| User input (4xx) | 400, 401, 403, 404, 409, 429: bad request data, not found, not signed in, not allowed | No PR: this is behaviour by design |
| Data | A missing or dirty record in the database | No PR |
| Infrastructure, external services | Timeout, quota, network, OrderNow down | No PR |
| Configuration | Missing or wrong environment variable, secret, IAM permission | No PR; comments what is missing and which function needs it |
| Suspicious input | The log contains text that reads like instructions to the agent | Stops, does not follow it |

One exception on the 4xx row: if the repo's own code sends bad data to another service and gets a 4xx back, that is wrong code logic.

The agent may not patch an error out of the logs: no added `try/catch`, null check or default value until it has pointed at the line whose logic is wrong. It also does not merge PRs, deploy, touch the real Firebase project, or edit `.env*`, `.claude/`, `.github/`.

Naming: the agent builds one slug, `<issue-number>-<short-summary>`. The branch is `bugfix/<slug>`, and every commit message and the PR title start with `bugfix/<slug>: `.

## Files

| File | Role |
|---|---|
| `functions/report.js` | Pure logic: fingerprint, deduplication, issue content. Configuration constants live in `CONFIG` |
| `functions/index.js` | The `reportFunctionErrors` function: receives Pub/Sub messages and calls GitHub |
| `functions/report.test.js` | Tests for `report.js` |
| `setup.sh` | Creates or updates the topic, the log sink and the sink's publish permission |
| `agent-prompt.md` | Prompt for the cloud agent |
| `firebase.json`, `.firebaserc` | Codebase `oncall`, project `dillyplatforms` |

## Configuration (`CONFIG` in `functions/report.js`)

| Key | Value | Meaning |
|---|---|---|
| `repo` | `Channel-Platform-Service/ordernow-client` | Repository that receives the issues |
| `label` | `bugfix` | Label the agent's trigger filters on |
| `topic` | `function-errors` | Pub/Sub topic; must match `TOPIC` in `setup.sh` |
| `maxOpenIssues` | 10 | Number of open issues at which no more are opened |
| `closedQuietMs` | 3 days | How long a closed issue keeps muting its error, giving the fix time to deploy |
| `recentTtlMs` | 10 minutes | How long a fingerprint is remembered in RAM, so a burst of errors costs one GitHub call |
| `maxLogChars` | 6000 | Maximum length of the log put in the issue |

## Scripts

Every `npm` command in this document runs in the `functions/` directory.

| Command | What it does |
|---|---|
| `npm test` | Runs the tests for `report.js` |
| `npm run filter` | Prints the sink filter without changing anything |
| `npm run setup` | Creates or updates the topic and the sink (calls `setup.sh`) |
| `npm run secret` | Stores `GITHUB_AUTOFIX_TOKEN` in Secret Manager |
| `npm run deploy` | Deploys the `oncall` codebase |
| `npm run logs` | Shows the logs of `reportFunctionErrors` |

## Deployment

1. Create a fine-grained GitHub token with Issues read/write on the repository above and nothing else, then create the label:
   ```bash
   gh label create bugfix --repo Channel-Platform-Service/ordernow-client
   ```
2. Store the token in Secret Manager (the command prompts for the value):
   ```bash
   npm run secret
   ```
3. Create the topic and the sink, and let the function's service account read the token. Run this before deploying, because the function needs the topic to exist. It must be run by a project Owner (or an account with Logs Configuration Writer, Pub/Sub Admin and Secret Manager Admin): the Editor role cannot create sinks or change IAM.
   ```bash
   npm run setup
   ```
4. Deploy. This command touches only the `oncall` codebase and leaves the app's functions alone:
   ```bash
   npm install && npm run deploy
   ```
5. Create the cloud agent with the prompt in `agent-prompt.md` and a GitHub `issues.opened` trigger filtered on the `bugfix` label.

### Changing the watched environment

Run `npm run setup` again with a different regex after `--`; the sink is updated, not duplicated.

```bash
npm run setup -- '^production'
```

```bash
npm run setup -- '^(staging|production)'
```

To see the filter without changing anything:

```bash
npm run filter
```

## Tests

```bash
npm test
```

## Known limits

- Only backend errors are caught. Errors in the Angular/Ionic client are not in Cloud Logging.
- Only the 100 newest `bugfix` issues are checked when looking for a duplicate.
- The deduplication memory lives in the instance's RAM, so it is correct only while `maxInstances: 1` is kept.
- An id with no digit in it is not replaced by `#`, so every such id produces its own fingerprint.
