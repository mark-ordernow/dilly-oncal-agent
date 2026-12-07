#!/usr/bin/env bash
# PreToolUse(Write|Edit): scans the CONTENT about to be written. A real-looking secret is blocked before it
# touches the disk, not after it was committed. Exit 2 = blocked.
exec node -e '
let s = "";
process.stdin.on("data", (d) => (s += d)).on("end", () => {
  let t = {};
  try { t = JSON.parse(s).tool_input || {}; } catch {}
  const body = [t.content, t.new_string].filter(Boolean).join("\n");
  const rules = {
    "Anthropic API key": /sk-ant-[A-Za-z0-9_-]{20,}/,
    "GitHub token": /gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}/,
    "AWS access key": /AKIA[0-9A-Z]{16}/,
    "private key": /-----BEGIN [A-Z ]*PRIVATE KEY-----/,
    "connection string with a password": /(postgres(ql)?|mysql|mongodb(\+srv)?):\/\/[^:\s]+:[^@\s]+@/,
  };
  for (const [name, re] of Object.entries(rules)) {
    if (re.test(body)) {
      console.error(`BLOCKED by hook no-secrets: about to write a ${name} into ${t.file_path}. Read it from the environment, never hardcode it.`);
      process.exit(2);
    }
  }
});'
