// The published matrix must list every test of the conformance suite, and keep the proposed rules and the optional hooks
// out of the count of the draft's own.
import { test } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import { TARGETS, RULES, PROPOSED, HOOKS, SETTLE_BY, matrix, pinForks, resultsIn } from "../../contracts/script/conformance-matrix.mjs";

const testsIn = (name) => [...fs.readFileSync(new URL(`../../contracts/test/conformance/${name}`, import.meta.url), "utf8").matchAll(/function (test_\w+)\(\)/g)].map((m) => m[1]);
const tests = testsIn("ERC8183Conformance.sol");

test("every test of the conformance suite has exactly one row, under the draft's rules or the proposed ones", () => {
  assert.ok(tests.length > 30);
  assert.deepEqual([...RULES, ...PROPOSED].map(([name]) => name).sort(), [...tests].sort());
  assert.ok(PROPOSED.every(([name]) => name.startsWith("test_proposed_")));
  assert.ok(RULES.every(([name]) => !name.startsWith("test_proposed_")));
});

test("every implementation the suite can measure has a column, and its deadline named for the proposed rules", () => {
  const files = ["Targets.t.sol", "BaseContracts.t.sol", "BnbChain.t.sol", "ArlProtocol.t.sol"].map((f) => fs.readFileSync(new URL(`../../contracts/test/conformance/${f}`, import.meta.url), "utf8"));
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

test("a target that was not measured gets no count: a network that failed is not an escrow that follows nothing", () => {
  const all = Object.fromEntries([...RULES, ...PROPOSED, ...HOOKS].map(([name]) => [`${name}()`, { status: "Success" }]));
  const suite = (name) => `test/conformance/${name === "ConformanceBnbChain" ? "BnbChain" : "Targets"}.t.sol:${name}`;
  const { rows, totals, unmeasured } = matrix({
    [suite("ConformanceCircleArcTestnet")]: { test_results: all },
    [suite("ConformanceVirtualsBase")]: { test_results: { "setUp()": { status: "Failure", reason: "BASE_RPC is not at the block asked for" } } },
    [suite("ConformanceBnbChain")]: { test_results: { ...all, [`${RULES[0][0]}()`]: { status: "Failure", reason: "database error: failed to get account for 0xEa4D: missing trie node" } } },
    [suite("ConformanceG2JobsArcMainnet")]: { test_results: { ...all, [`${PROPOSED[0][0]}()`]: { status: "Failure", reason: "database error: failed to get storage for 0xac1d at 0" } } },
  });
  const at = (name) => TARGETS.findIndex(([s]) => s === name);
  assert.equal(totals[at("ConformanceCircleArcTestnet")], "29/29");
  assert.equal(totals[at("ConformanceVirtualsBase")], "not measured");
  assert.equal(totals[at("ConformanceBnbChain")], "not measured");
  assert.equal(rows[0][2 + at("ConformanceBnbChain")], "not run");
  assert.equal(totals[at("ConformanceG2JobsArcMainnet")], "29/29");
  // whoever runs it has to hear about every one of them, also when only a table without a count is affected
  for (const [name, label] of TARGETS) assert.equal(unmeasured.includes(label), name !== "ConformanceCircleArcTestnet", label);
});

test("when a network fails, forge prints log lines of its own before the results: they are found all the same", () => {
  const results = { "test/conformance/BnbChain.t.sol:ConformanceBnbChain": { test_results: { "setUp()": { status: "Failure", reason: "database error" } } } };
  const log = "\u001b[2m2026-12-29T20:55:03Z\u001b[0m ERROR sharedbackend: failed to get account: missing trie node {address}\n";
  assert.deepEqual(resultsIn(log + JSON.stringify(results) + "\n"), results);
  assert.deepEqual(resultsIn(JSON.stringify(results)), results);
  // and a run that never got to the tests says so, with forge's words
  assert.throws(() => resultsIn("", "Error: Compiler run failed"), /did not run the tests: Error: Compiler run failed/);
});

test("each network's height is read once, before the run, and handed to it: the page names the blocks it measured", async () => {
  const asked = [];
  const { forks, blocks } = await pinForks({ BASE_RPC: "http://base", BSC_RPC: "http://bsc" }, {}, async (url) => 100 + asked.push(url));
  assert.deepEqual(asked, ["http://base", "http://bsc"]);
  assert.deepEqual(blocks, { BASE_RPC: "101", BSC_RPC: "102" });
  assert.deepEqual(forks, { BASE_RPC: "http://base", BASE_RPC_BLOCK: "101", BSC_RPC: "http://bsc", BSC_RPC_BLOCK: "102" });
});

test("a height given in the environment is measured again, and the network is not asked for a newer one", async () => {
  const { forks, blocks } = await pinForks({ BASE_RPC: "http://base" }, { BASE_RPC_BLOCK: "76803285" }, async () => assert.fail("asked for the newest block"));
  assert.equal(blocks.BASE_RPC, "76803285");
  assert.equal(forks.BASE_RPC_BLOCK, "76803285");
});

test("a network whose height cannot be read is left out of the run, so no result is printed for a block nobody can name", async () => {
  const { forks, blocks } = await pinForks({ BASE_RPC: "http://down", BSC_RPC: "http://bsc" }, {}, async (url) => { if (url === "http://down") throw new Error("no answer"); return 7; });
  assert.deepEqual(blocks, { BASE_RPC: "unknown", BSC_RPC: "7" });
  assert.deepEqual(forks, { BASE_RPC: "", BSC_RPC: "http://bsc", BSC_RPC_BLOCK: "7" });
});

test("a height that is no block number is refused before anything runs", async () => {
  for (const bad of ["", "0", "-5", "1e3", "0x10", "latest", "12.5", "99999999999999999999"]) {
    await assert.rejects(pinForks({ BASE_RPC: "http://base" }, { BASE_RPC_BLOCK: bad }, async () => 1), /BASE_RPC_BLOCK/, JSON.stringify(bad));
  }
  await assert.rejects(pinForks({ BASE_RPC: "http://base" }, {}, async () => NaN), /BASE_RPC_BLOCK/);
});

test("every fixture that forks a network goes through the helper that reads the height", () => {
  const dir = new URL("../../contracts/test/conformance/", import.meta.url);
  const forking = fs.readdirSync(dir).filter((f) => f.endsWith(".sol") && /createSelectFork|createFork/.test(fs.readFileSync(new URL(f, dir), "utf8")));
  assert.deepEqual(forking, ["PinnedFork.sol"]);
});
