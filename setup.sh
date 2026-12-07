#!/usr/bin/env bash
# Creates (or updates) the Pub/Sub topic + log sink that route Firebase Functions error logs to reportFunctionErrors.
# Safe to rerun: later runs only update the filter. Run it BEFORE `firebase deploy` (the function needs the topic).
# Needs a project Owner (or Logs Configuration Writer + Pub/Sub Admin + Secret Manager Admin): the Editor role
# cannot create sinks or change IAM. It also needs the GITHUB_AUTOFIX_TOKEN secret to exist (`npm run secret`).
#   ./setup.sh                 # watch the staging* functions (database dilly-staging)
#   ./setup.sh '^production'   # switch to production* (database dilly-production)
#   ./setup.sh '^(staging|production)'   # both
#   ./setup.sh --print-filter  # only print the filter (to try it with `gcloud logging read`)
set -euo pipefail

PROJECT=dillyplatforms
TOPIC=function-errors # must match CONFIG.topic in functions/report.js
SINK=function-errors
PRINT_ONLY=false
[[ "${1:-}" == "--print-filter" ]] && { PRINT_ONLY=true; shift; }
SERVICE_REGEX="${1:-^staging}"

# - only codebase "dilly" (the ordernow-client repo); the project also has ~160 staging* functions from codebase
#   dilly-crm, and an issue for one of those in ordernow-client would give the agent no code to fix.
#   This condition also keeps the logs of reportFunctionErrors itself (codebase "oncall") out of the topic → no infinite loop
# - the backend's stderr has severity DEFAULT, so it is also matched by the "[error]" prefix of all-errors.middleware.ts
# - 5xx request logs carry no stack → dropped
# - 4xx and 503 (OrderNow down) are thrown on purpose and the agent cannot fix them → dropped.
#   The stderr text carries no HTTP status, so they are matched by class name; a bare HttpError is only ever
#   constructed for 409/429 in the backend. LoyaltyQrError needs no entry: its own middleware does not log it.
FILTER=$(cat <<FILTER_EOF
resource.type="cloud_run_revision"
resource.labels.service_name=~"${SERVICE_REGEX}"
labels."firebase-functions-codebase"="dilly"
NOT logName:"run.googleapis.com%2Frequests"
(severity>=ERROR OR textPayload:"[error]")
NOT textPayload:("[error] BadRequestError" OR "[error] UnauthorizedError" OR "[error] ForbiddenError" OR "[error] NotFoundError" OR "[error] ConflictError" OR "[error] ServiceUnavailableError" OR "[error] ZodError" OR "[error] HttpError")
FILTER_EOF
)

if $PRINT_ONLY; then echo "$FILTER"; exit 0; fi

gcloud pubsub topics describe "$TOPIC" --project "$PROJECT" >/dev/null 2>&1 \
  || gcloud pubsub topics create "$TOPIC" --project "$PROJECT"

if gcloud logging sinks describe "$SINK" --project "$PROJECT" >/dev/null 2>&1; then
  gcloud logging sinks update "$SINK" --project "$PROJECT" --log-filter="$FILTER"
else
  gcloud logging sinks create "$SINK" "pubsub.googleapis.com/projects/$PROJECT/topics/$TOPIC" \
    --project "$PROJECT" --log-filter="$FILTER"
fi

# The sink writes with its own service account; grant it publish on this topic only
WRITER=$(gcloud logging sinks describe "$SINK" --project "$PROJECT" --format='value(writerIdentity)')
gcloud pubsub topics add-iam-policy-binding "$TOPIC" --project "$PROJECT" \
  --member="$WRITER" --role=roles/pubsub.publisher >/dev/null

# The function's runtime service account must read the token. `firebase deploy` grants this itself only when the
# deployer may change secret IAM (an Editor may not), so it is done here, next to the other owner-only steps.
RUNTIME_SA="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')-compute@developer.gserviceaccount.com"
gcloud secrets add-iam-policy-binding GITHUB_AUTOFIX_TOKEN --project "$PROJECT" \
  --member="serviceAccount:$RUNTIME_SA" --role=roles/secretmanager.secretAccessor >/dev/null

echo "OK: sink $SINK → topic $TOPIC, watching services matching ${SERVICE_REGEX}"
