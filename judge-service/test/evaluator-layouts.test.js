// JudgeEvaluatorBaseLayout.sol must be JudgeEvaluator.sol line for line, except how it reads a job and its deadline.
// It is a copy so that neither contract carries the other's Job layout, and this test makes sure the copy never drifts:
// undo the documented differences and the two files must match exactly.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SRC = path.join(path.dirname(fileURLToPath(import.meta.url)), "..", "..", "contracts", "src");
const original = fs.readFileSync(path.join(SRC, "JudgeEvaluator.sol"), "utf8");
const variant = fs.readFileSync(path.join(SRC, "JudgeEvaluatorBaseLayout.sol"), "utf8");

function undo(s) {
  const noteStart = s.indexOf("\n/// @dev    JudgeEvaluatorBaseLayout:");
  const noteEnd = s.indexOf("\ncontract JudgeEvaluatorBaseLayout is ");
  assert.ok(noteStart > 0 && noteEnd > noteStart, "the variant's header note is where it should be");
  s = s.slice(0, noteStart) + s.slice(noteEnd);
  s = s.replace("\ncontract JudgeEvaluatorBaseLayout is ", "\ncontract JudgeEvaluator is ");
  const readerStart = s.indexOf("\n    /*//////////////////////////////////////////////////////////////\n                    JOB READ (erc-8183/base-contracts layout)");
  assert.ok(readerStart > 0, "the variant's job reader block is present");
  const close = s.lastIndexOf("}");
  s = s.slice(0, readerStart) + s.slice(close);
  const pairs = [
    ["        BaseJob memory job = _readJob(jobId);", "        IACP.Job memory job = acp.getJob(jobId);"],
    ["        if (job.status >= uint8(IACP.JobStatus.Submitted)) revert NotOpen();", "        if (uint8(job.status) >= uint8(IACP.JobStatus.Submitted)) revert NotOpen();"],
    ["        BaseJob memory job = _readJob(v.jobId);", "        IACP.Job memory job = acp.getJob(v.jobId);"],
    ["        _notAParty(_readJob(jobId), msg.sender);", "        _notAParty(acp.getJob(jobId), msg.sender);"],
    ["    function _notAParty(BaseJob memory job, address who)", "    function _notAParty(IACP.Job memory job, address who)"],
    ["        if (job.status != uint8(IACP.JobStatus.Submitted)) revert JobNotSubmitted();", "        if (job.status != IACP.JobStatus.Submitted) revert JobNotSubmitted();"],
    ["        if (!paused && _readJob(jobId).status >= uint8(IACP.JobStatus.Submitted)) revert PauseRequired();",
     "        if (!paused && uint8(acp.getJob(jobId).status) >= uint8(IACP.JobStatus.Submitted)) revert PauseRequired();"],
    // This escrow opens the refund of submitted work later than expiredAt, so the deadline starts from that later time.
    ["_settleBy(v.jobId, uint256(job.expiredAt) + _gracePeriod())", "_settleBy(v.jobId, job.expiredAt)"],
    // The one rule only the base layout can enforce: its escrow records when the provider submitted.
    ["    error VerdictBeforeSubmission();\n", ""],
    ["        // A verdict signed before the provider submitted cannot have judged this submission.\n        if (v.timestamp < job.submittedAt) revert VerdictBeforeSubmission();\n", ""],
  ];
  for (const [from, to] of pairs) {
    assert.equal(s.split(from).length, 2, `exactly one changed read: ${from.split("\n")[0].trim()}`);
    s = s.replace(from, to);
  }
  return s;
}

test("JudgeEvaluatorBaseLayout differs from JudgeEvaluator only in how it reads a job", () => {
  assert.equal(undo(variant).trimEnd(), original.trimEnd());
});

test("the original JudgeEvaluator still reads the published 9-field layout", () => {
  assert.equal(original.split("acp.getJob(").length - 1, 4);
  assert.ok(!original.includes("_readJob"));
});
