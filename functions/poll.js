// Local stand-in for the log sink + reportFunctionErrors: reads recent error logs with gcloud and opens the
// issues with gh, using the same filter (setup.sh) and the same dedupe rules (report.js).
// Run by the desktop scheduled task; uses the gcloud and gh sign-ins of this machine, no token of its own.
//   node poll.js [--dry-run] [freshness]   # freshness: how far back to read, default 24h
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { CONFIG, createReporter } from './report.js';

const PROJECT = 'dillyplatforms';
const args = process.argv.slice(2);
const dryRun = args.includes('--dry-run');
const freshness = args.find((a) => !a.startsWith('--')) ?? '24h';

const run = (cmd, cmdArgs, input) => execFileSync(cmd, cmdArgs, { encoding: 'utf8', input, maxBuffer: 64 * 1024 * 1024 });
const filter = run(fileURLToPath(new URL('../setup.sh', import.meta.url)), ['--print-filter']);

// ponytail: newest 200 entries per run; an error storm bigger than that is capped by CONFIG.maxOpenIssues anyway
const entries = JSON.parse(run('gcloud', ['logging', 'read', filter, '--project', PROJECT,
  `--freshness=${freshness}`, '--limit=200', '--format=json'])).reverse(); // oldest first

const report = createReporter({
  listIssues: async () => JSON.parse(run('gh', ['api',
    `repos/${CONFIG.repo}/issues?labels=${CONFIG.label}&state=all&sort=created&direction=desc&per_page=100`]))
    .filter((i) => !i.pull_request),
  createIssue: async (issue) => {
    if (dryRun) return console.log(`would create: ${issue.title}`);
    const created = JSON.parse(run('gh', ['api', `repos/${CONFIG.repo}/issues`, '--input', '-'], JSON.stringify(issue)));
    console.log(`created #${created.number}: ${issue.title}`);
  },
});

const counts = {};
for (const entry of entries) {
  const outcome = await report(entry);
  counts[outcome] = (counts[outcome] ?? 0) + 1;
}
console.log(`${entries.length} log entries in the last ${freshness}:`, JSON.stringify(counts));
