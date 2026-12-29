// The published matrix must list every test of the conformance suite, and keep proposed rules out of the count of the
// draft's own.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { TARGETS, RULES, PROPOSED, SETTLE_BY, matrix } from "../../contracts/script/conformance-matrix.mjs";

const suite = fs.readFileSync(new URL("../../contracts/test/conformance/ERC8183Conformance.sol", import.meta.url), "utf8");
const tests = [...suite.matchAll(/function (test_\w+)\(\)/g)].map((m) => m[1]);

test("every test of the conformance suite has exactly one row, under the draft's rules or the proposed ones", () => {
  assert.ok(tests.length > 30);
  assert.deepEqual([...RULES, ...PROPOSED].map(([name]) => name).sort(), [...tests].sort());
  assert.ok(PROPOSED.every(([name]) => name.startsWith("test_proposed_")));
  assert.ok(RULES.every(([name]) => !name.startsWith("test_proposed_")));
});

test("every implementation the suite can measure has a column, and its deadline named for the proposed rules", () => {
  const files = ["Targets.t.sol", "BaseContracts.t.sol"].map((f) => fs.readFileSync(new URL(`../../contracts/test/conformance/${f}`, import.meta.url), "utf8"));
  const measured = [...files.join("\n").matchAll(/^contract (Conformance\w+) is/gm)].map((m) => m[1]).filter((name) => !name.includes("SelfCheck"));
  assert.ok(measured.length >= 8);
  assert.deepEqual(TARGETS.map(([name]) => name).sort(), measured.sort());
  assert.equal(SETTLE_BY.length, TARGETS.length);
});

test("a proposed rule an escrow does not follow never lowers its count of the draft's rules", () => {
  const results = { "test/conformance/Targets.t.sol:ConformanceCircleArcTestnet": { test_results: Object.fromEntries([
    ...RULES.map(([name]) => [`${name}()`, { status: "Success" }]),
    ...PROPOSED.map(([name]) => [`${name}()`, { status: "Failure", reason: "the evaluator could still pay the provider" }]),
  ]) } };
  const { rows, proposedRows, totals } = matrix(results);
  const circle = 1; // the second column
  assert.equal(totals[circle], "29/29");
  assert.equal(rows.length, RULES.length);
  assert.deepEqual(proposedRows.map((r) => r[1 + circle]), PROPOSED.map(() => "FAIL: the evaluator could still pay the provider"));
});
