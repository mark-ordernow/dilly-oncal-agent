// Firebase Functions error logs → GitHub issue labelled "bugfix" → cloud agent fixes it and opens a PR.
// Cloud Logging sink (filters error entries) → Pub/Sub topic → this function. Nothing lives in the app's source.
// The sink filter must never match this function's own logs (it only takes codebase "dilly"; this one is "oncall"),
// or one failure here would feed itself forever.
import { logger } from 'firebase-functions/logger';
import { defineSecret } from 'firebase-functions/params';
import { onMessagePublished } from 'firebase-functions/v2/pubsub';
import { CONFIG, createReporter } from './report.js';

// Fine-grained token: Issues read/write on CONFIG.repo, nothing else
const GITHUB_AUTOFIX_TOKEN = defineSecret('GITHUB_AUTOFIX_TOKEN');
const REGION = 'australia-southeast1';

async function github(method, path, body) {
  const res = await fetch(`https://api.github.com/repos/${CONFIG.repo}${path}`, {
    method,
    headers: {
      accept: 'application/vnd.github+json',
      authorization: `Bearer ${GITHUB_AUTOFIX_TOKEN.value()}`,
      'x-github-api-version': '2022-11-28',
    },
    body: body && JSON.stringify(body),
    signal: AbortSignal.timeout(20_000),
  });
  if (!res.ok) throw new Error(`GitHub ${method} ${path.split('?')[0]}: HTTP ${res.status}`);
  return res.json();
}

const report = createReporter({
  // the issues endpoint also returns pull requests → drop them
  listIssues: async () =>
    (await github('GET', `/issues?labels=${CONFIG.label}&state=all&sort=created&direction=desc&per_page=100`))
      .filter((i) => !i.pull_request),
  createIssue: (issue) => github('POST', '/issues', issue),
});

export const reportFunctionErrors = onMessagePublished(
  {
    topic: CONFIG.topic,
    region: REGION,
    secrets: [GITHUB_AUTOFIX_TOKEN],
    maxInstances: 1, // one message at a time: dedupe is "list the issues, then create"
    concurrency: 1,
    retry: false,
    memory: '256MiB',
  },
  async (event) => {
    try {
      const outcome = await report(event.data.message.json);
      if (outcome === 'created' || outcome === 'capped') logger.info('[reportFunctionErrors]', { outcome });
    } catch (e) {
      // warn, not error, and no rethrow: an ERROR entry or a retry from this function itself is the loop to avoid
      logger.warn('[reportFunctionErrors] failed', { err: e instanceof Error ? e.message : String(e) });
    }
  },
);
