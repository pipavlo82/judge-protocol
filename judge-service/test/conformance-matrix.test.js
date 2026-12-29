// The published matrix must list every test of the conformance suite, and keep the proposed rules and the optional hooks
// out of the count of the draft's own.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { TARGETS, RULES, PROPOSED, HOOKS, SETTLE_BY, matrix } from "../../contracts/script/conformance-matrix.mjs";

const testsIn = (name) => [...fs.readFileSync(new URL(`../../contracts/test/conformance/${name}`, import.meta.url), "utf8").matchAll(/function (test_\w+)\(\)/g)].map((m) => m[1]);
const tests = testsIn("ERC8183Conformance.sol");

test("every test of the conformance suite has exactly one row, under the draft's rules or the proposed ones", () => {
  assert.ok(tests.length > 30);
  assert.deepEqual([...RULES, ...PROPOSED].map(([name]) => name).sort(), [...tests].sort());
  assert.ok(PROPOSED.every(([name]) => name.startsWith("test_proposed_")));
  assert.ok(RULES.every(([name]) => !name.startsWith("test_proposed_")));
});

test("every implementation the suite can measure has a column, and its deadline named for the proposed rules", () => {
  const files = ["Targets.t.sol", "BaseContracts.t.sol", "BnbChain.t.sol"].map((f) => fs.readFileSync(new URL(`../../contracts/test/conformance/${f}`, import.meta.url), "utf8"));
  const measured = [...files.join("\n").matchAll(/^contract (Conformance\w+) is/gm)].map((m) => m[1]).filter((name) => !name.includes("SelfCheck"));
  assert.ok(measured.length >= 10);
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

test("every hook test has exactly one row, in a table of its own", () => {
  assert.deepEqual(HOOKS.map(([name]) => name).sort(), testsIn("ERC8183Hooks.sol").sort());
  assert.ok(HOOKS.length > 15);
  for (const [name, rule, level] of HOOKS) assert.ok(name.includes("hooks_") && rule && level, name);
});

test("hooks are optional: a hook rule an escrow does not follow never lowers its count of the draft's rules", () => {
  const results = { "test/conformance/Targets.t.sol:ConformanceCircleArcTestnet": { test_results: Object.fromEntries([
    ...RULES.map(([name]) => [`${name}()`, { status: "Success" }]),
    ...HOOKS.map(([name]) => [`${name}()`, { status: "Failure", reason: "the hook is not called" }]),
  ]) } };
  const { hookRows, totals } = matrix(results);
  assert.equal(totals[1], "29/29");
  assert.deepEqual(hookRows.map((r) => r[2 + 1]), HOOKS.map(() => "FAIL: the hook is not called"));
});
