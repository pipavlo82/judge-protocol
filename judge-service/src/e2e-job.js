// The job src/e2e.js runs: a small text job of its own, or yours from a JSON file (E2E_JOB):
//
//   { "title": "what the client wants", "criteria": { ... }, "pass": <delivery>, "reject": <delivery> }
//
// "pass" is what the provider hands in on the normal path and "reject" on the --reject path. A string is delivered as it
// is, anything else as JSON. The job is checked here with the judge's own checks before e2e.js sends a transaction: one
// the judge would refuse, or that would end the other way, would only lock the budget until the job expires.
import fs from "node:fs";
import { dryRunEvaluate } from "./evaluate.js";

const BUILT_IN = {
  title: "Analyze ERC-8183 escrow on Arc.",
  criteria: { version: 1, jobType: "doc", passThreshold: 100, checks: [
    { kind: "length", params: { min: 10, max: 5000 }, weight: 1 },
    { kind: "contains", params: { all: ["ERC-8183", "USDC"] }, weight: 1 },
  ] },
  pass: "This analysis covers ERC-8183 escrow mechanics and USDC settlement on Arc in sufficient detail to satisfy the acceptance criteria.",
  reject: "Low-effort filler with no relevant content whatsoever.",
};

function read(file) {
  const text = fs.readFileSync(file, "utf8");
  try { return JSON.parse(text); } catch (e) { throw new Error(`${file} is not valid JSON: ${e.message}`); }
}

/** `file`: a job file, or nothing for the built-in job. `reject`: take the delivery that must be rejected. */
export async function e2eJob({ file, reject = false } = {}) {
  const job = file ? read(file) : BUILT_IN;
  const where = file || "the built-in job";
  const key = reject ? "reject" : "pass";
  if (typeof job?.title !== "string" || !job.title.trim() || job.title.includes("```")) {
    throw new Error(`${where}: "title" must be a text without a code fence`);
  }
  if (job[key] === undefined) throw new Error(`${where} has no "${key}" delivery`);
  const isText = typeof job[key] === "string";
  const payload = isText ? job[key] : JSON.stringify(job[key]);

  const { status, body } = await dryRunEvaluate({ criteria: job.criteria, deliverable: payload }, { allowLiveProbes: true });
  if (status !== 200) throw new Error(`${where}: the judge would refuse the criteria or the delivery: ${body.reason ?? body.error}`);
  if (body.pass !== !reject) {
    const failed = body.results.filter((r) => !r.pass).map((r) => `${r.kind}: ${r.detail}`).join("; ");
    throw new Error(`${where}: "${key}" would ${body.pass ? "pass" : `be rejected (${failed})`}`);
  }
  // Backticks go in as \u0060 (the same JSON), so no term can close the block early.
  const block = JSON.stringify(job.criteria).replace(/`/g, "\\u0060");
  return {
    description: [job.title, "```judge-criteria", block, "```"].join("\n"),
    payload,
    mediaType: isText ? "text/plain" : "application/json",
  };
}
