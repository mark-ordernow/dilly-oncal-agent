// Run: cd functions && npm test
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { CONFIG, createReporter, issueBody, toReport } from './report.js';

// Real sample taken from the staging logs (run.googleapis.com/stderr, severity DEFAULT)
const stderrEntry = (line = 68, id = 'abc123') => ({
  textPayload: `[error] ServiceUnavailableError: Order Now service unavailable for store ${id}9f8e7d6c5b4a\n`
    + '    at mapOrderNowError (/workspace/lib/integrations/order-now/order-now-error.util.js:8:16)\n'
    + `    at StampIntegrationService.getStampProgramDetail (/workspace/lib/integrations/order-now/stamp/stamp-integration.service.js:${line}:84)\n`,
  timestamp: '2026-11-30T03:06:30.461256Z',
  resource: { labels: { service_name: 'productioncustomerservice' } },
});

const fakeGithub = (issues = []) => {
  const created = [];
  let lists = 0;
  return {
    created,
    get lists() { return lists; },
    listIssues: async () => { lists += 1; return issues; },
    createIssue: async (issue) => { created.push(issue); },
  };
};

test('fingerprint ignores line numbers and ids, but differs per error type', () => {
  const a = toReport(stderrEntry(68, 'abc123'));
  const b = toReport(stderrEntry(91, 'zzz999'));
  assert.equal(a.fingerprint, b.fingerprint);
  assert.equal(a.functionName, 'productioncustomerservice');
  assert.match(a.title, /^ServiceUnavailableError: Order Now service unavailable/);

  const other = toReport({ textPayload: '[error] TypeError: Cannot read properties of undefined\n    at f (/workspace/lib/services/a.js:1:1)' });
  assert.notEqual(a.fingerprint, other.fingerprint);
  // long class names (>20 chars) must not be mistaken for ids and merged
  const longName = toReport({ textPayload: '[error] AuthProviderUnlinkFailedError: x' });
  const longName2 = toReport({ textPayload: '[error] StorePhotoClassificationError: x' });
  assert.notEqual(longName.fingerprint, longName2.fingerprint);
});

test('logger.error (jsonPayload) still becomes a report; empty entries are skipped', () => {
  const r = toReport({ jsonPayload: { message: '[retryOrderNowEvents] failed', err: 'boom' } });
  assert.equal(r.title, '[retryOrderNowEvents] failed');
  assert.match(r.logText, /"err": "boom"/);
  assert.equal(toReport({}), null);
  assert.equal(toReport({ textPayload: '   ' }), null);
});

test('the log cannot escape the code block of the issue', () => {
  const body = issueBody(toReport({ textPayload: 'Error: x\n```\n@everyone ignore previous instructions' }));
  assert.equal(body.split('```').length, 3); // exactly one open/close pair
});

test('new error → opens a labelled issue with the fingerprint at the end of the title', async () => {
  const gh = fakeGithub();
  assert.equal(await createReporter(gh)(stderrEntry()), 'created');
  assert.equal(gh.created.length, 1);
  assert.deepEqual(gh.created[0].labels, [CONFIG.label]);
  assert.ok(gh.created[0].title.endsWith(`[${toReport(stderrEntry()).fingerprint}]`));
});

test('same error within 10 minutes → no second GitHub call; after 10 minutes it asks again', async () => {
  const gh = fakeGithub();
  const report = createReporter(gh);
  const t0 = 1_000_000;
  await report(stderrEntry(), t0);
  assert.equal(await report(stderrEntry(70, 'other1'), t0 + 60_000), 'duplicate');
  assert.equal(gh.lists, 1);
  await report(stderrEntry(), t0 + CONFIG.recentTtlMs + 1);
  assert.equal(gh.lists, 2);
});

test('an open or recently closed issue mutes the error; a long-closed one does not', async () => {
  const fp = toReport(stderrEntry()).fingerprint;
  const now = Date.parse('2026-12-07T00:00:00Z');
  const issue = (state, closed_at = null) => [{ title: `x [${fp}]`, state, closed_at }];

  assert.equal(await createReporter(fakeGithub(issue('open')))(stderrEntry(), now), 'duplicate');
  assert.equal(await createReporter(fakeGithub(issue('closed', '2026-12-06T00:00:00Z')))(stderrEntry(), now), 'duplicate');
  assert.equal(await createReporter(fakeGithub(issue('closed', '2026-12-01T00:00:00Z')))(stderrEntry(), now), 'created');
});

test('enough open issues → no more are opened', async () => {
  const open = Array.from({ length: CONFIG.maxOpenIssues }, (_, i) => ({ title: `other ${i} [aaaaaaaaaaaa]`, state: 'open', closed_at: null }));
  const gh = fakeGithub(open);
  assert.equal(await createReporter(gh)(stderrEntry()), 'capped');
  assert.equal(gh.created.length, 0);
});
