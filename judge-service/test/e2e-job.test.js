// The job src/e2e.js runs. It is checked before anything is sent: a job the judge would refuse, or whose outcome is not
// the one asked for, would only lock the budget until the job expires.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { e2eJob } from "../src/e2e-job.js";
import { extractCriteria } from "../src/criteria.js";
import { runAllChecks } from "../src/checkers/index.js";

const dir = fs.mkdtempSync(path.join(os.tmpdir(), "e2e-job-"));
test.after(() => fs.rmSync(dir, { recursive: true, force: true }));
let n = 0;
const file = (job) => {
  const f = path.join(dir, `job-${n++}.json`);
  fs.writeFileSync(f, typeof job === "string" ? job : JSON.stringify(job));
  return f;
};
const LIST = {
  title: "List two chains as JSON.",
  criteria: { version: 1, checks: [{ kind: "json", params: { shape: { type: "array", minItems: 2, uniqueItems: true, items: { type: "string" } } } }] },
  pass: ["Avalanche", "Arc"],
  reject: ["Avalanche", "Avalanche"],
};
const passes = async (job) => (await runAllChecks(extractCriteria(job.description), { content: Buffer.from(job.payload, "utf8"), source: "inline" })).pass;

test("without a file it is the built-in text job, and each path has the outcome it is named for", async () => {
  const pass = await e2eJob(), reject = await e2eJob({ reject: true });
  assert.equal(pass.description, reject.description, "the client writes one job; only the delivery differs");
  assert.match(pass.description, /^Analyze ERC-8183 escrow on Arc\.\n```judge-criteria\n/);
  assert.equal(await passes(pass), true);
  assert.equal(await passes(reject), false);
  assert.equal(pass.mediaType, "text/plain");
});

test("a job file sets the title, the criteria and both deliveries; anything but text is delivered as JSON", async () => {
  const f = file(LIST);
  const pass = await e2eJob({ file: f }), reject = await e2eJob({ file: f, reject: true });
  assert.ok(pass.description.startsWith("List two chains as JSON.\n"));
  assert.deepEqual(extractCriteria(pass.description), LIST.criteria);
  assert.deepEqual(JSON.parse(pass.payload), LIST.pass);
  assert.deepEqual(JSON.parse(reject.payload), LIST.reject);
  assert.equal(pass.mediaType, "application/json");
  assert.equal(await passes(pass), true);
  assert.equal(await passes(reject), false);
  const text = await e2eJob({ file: file({ title: "Say hi.", criteria: { checks: [{ kind: "contains", params: { all: ["hi"] } }] }, pass: "hi there" }) });
  assert.equal(text.payload, "hi there");
  assert.equal(text.mediaType, "text/plain");
});

test("a backtick in a criteria term cannot close the block early", async () => {
  const criteria = { checks: [{ kind: "contains", params: { all: ["```sh"] } }] };
  const job = await e2eJob({ file: file({ title: "Show a command.", criteria, pass: "```sh\nls\n```" }) });
  assert.deepEqual(extractCriteria(job.description), criteria);
});

test("a job that could not end as asked is refused before anything is sent", async () => {
  const cases = [
    [{ ...LIST, pass: LIST.reject }, {}, /"pass" would be rejected/],
    [{ ...LIST, reject: LIST.pass }, { reject: true }, /"reject" would pass/],
    [{ ...LIST, criteria: { checks: [{ kind: "code-test" }] } }, {}, /the judge would refuse the criteria/],
    [{ ...LIST, criteria: undefined }, {}, /criteria/],
    [{ ...LIST, reject: undefined }, { reject: true }, /has no "reject"/],
    [{ ...LIST, title: "" }, {}, /"title"/],
    [{ ...LIST, title: "a ``` fence" }, {}, /"title"/],
    ["not json", {}, /is not valid JSON/],
  ];
  for (const [job, options, why] of cases) await assert.rejects(e2eJob({ file: file(job), ...options }), why, String(why));
  await assert.rejects(e2eJob({ file: path.join(dir, "missing.json") }), /ENOENT/);
});
