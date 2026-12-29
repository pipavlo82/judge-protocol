// Vercel starts a deployment for every push to the repository and runs vercel.json's ignoreCommand in this folder first:
// exit 0 skips the build, exit 1 builds. These tests run that command against real commits.
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const { ignoreCommand } = JSON.parse(readFileSync(new URL("../vercel.json", import.meta.url), "utf8"));
const BUILD = 1, SKIP = 0;
const options = { skip: process.platform === "win32" && "the command runs in Vercel's Linux shell" };

// Inside a git hook, GIT_DIR and friends point at the real repository. They must never reach the commands below.
const env = Object.fromEntries(Object.entries(process.env).filter(([name]) => !name.startsWith("GIT_")));

/** A repository with paypal/ and web/ in one first commit. commit(file) changes a file and returns the new commit. */
function repository(t) {
  const dir = mkdtempSync(join(tmpdir(), "judge-pay-vercel-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const git = (...args) => execFileSync("git", ["-c", "user.name=test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false", ...args],
    { cwd: dir, env, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();
  let n = 0;
  const commit = (...files) => {
    for (const f of files) writeFileSync(join(dir, f), String(++n));
    git("add", ".");
    git("commit", "-q", "-m", files.join(" "));
    return git("rev-parse", "HEAD");
  };
  mkdirSync(join(dir, "paypal"));
  mkdirSync(join(dir, "web"));
  git("init", "-q", "-b", "master");
  const first = commit("paypal/app.js", "web/page.js");
  /** What Vercel would do with the last commit. previous is the last commit it deployed on this branch, if any. */
  const decision = (previous = "") => spawnSync("sh", ["-c", String(ignoreCommand)],
    { cwd: join(dir, "paypal"), env: { ...env, VERCEL_GIT_PREVIOUS_SHA: previous } }).status;
  return { git, commit, first, decision };
}

test("a push that changes nothing in this folder is skipped", options, (t) => {
  const r = repository(t);
  r.commit("web/page.js");
  assert.equal(r.decision(), SKIP);
  assert.equal(r.decision(r.first), SKIP);
});

test("a push that changes this folder is built", options, (t) => {
  const r = repository(t);
  r.commit("paypal/app.js");
  assert.equal(r.decision(), BUILD);
  assert.equal(r.decision(r.first), BUILD);
});

test("a change that is not in the last commit of the push still counts", options, (t) => {
  const r = repository(t);
  r.commit("paypal/app.js");
  r.commit("web/page.js");
  assert.equal(r.decision(r.first), BUILD);
});

test("a merge counts everything it brings in", options, (t) => {
  const r = repository(t);
  r.git("switch", "-q", "-c", "feature");
  r.commit("paypal/app.js");
  r.commit("web/page.js");
  r.git("switch", "-q", "master");
  r.git("merge", "-q", "--no-ff", "-m", "merge", "feature");
  assert.equal(r.decision(), BUILD);
});

test("it builds when Vercel's shallow clone no longer holds the last deployed commit", options, (t) => {
  const r = repository(t);
  r.commit("web/page.js");
  assert.equal(r.decision("0123456789abcdef0123456789abcdef01234567"), BUILD);
});
