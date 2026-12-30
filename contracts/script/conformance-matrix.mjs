#!/usr/bin/env node
// Runs the ERC-8183 conformance suite (test/conformance) against every target and prints the matrix as Markdown.
// Two more tables report the draft's optional hooks (HOOKS) and the rules proposed for it (PROPOSED); they never count
// towards the first. Forks use public RPC endpoints unless ARC_TESTNET_RPC, ARC_MAINNET_RPC, BASE_RPC or BSC_RPC are set. Read-only: nothing is
// sent to any chain; every job is created on a local fork.
//   node script/conformance-matrix.mjs > ../docs/conformance-matrix.md
// To repeat an older run, give the heights it printed: BASE_RPC_BLOCK=76803285 and so on, with endpoints that still serve that state.
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const RPC = {
  ARC_TESTNET_RPC: process.env.ARC_TESTNET_RPC || "https://rpc.testnet.arc.io",
  ARC_MAINNET_RPC: process.env.ARC_MAINNET_RPC || "https://rpc.mainnet.arc.io",
  BASE_RPC: process.env.BASE_RPC || "https://mainnet.base.org",
  BSC_RPC: process.env.BSC_RPC || "https://bnb-mainnet.g.alchemy.com/public", // bsc-dataseed drops a block's state within minutes
};

// The targets, in column order, with what each one is and the chain it was read from.
export const TARGETS = [
  ["ConformanceReferenceImplementation", "ERC reference code", null],
  ["ConformanceCircleArcTestnet", "Circle, Arc testnet", "ARC_TESTNET_RPC"],
  ["ConformanceArcBountyArcMainnet", "ArcBounty, Arc mainnet", "ARC_MAINNET_RPC"],
  ["ConformanceG2JobsArcMainnet", "G2 Jobs, Arc mainnet", "ARC_MAINNET_RPC"],
  ["ConformanceVirtualsBase", "Virtuals V3, Base", "BASE_RPC"],
  ["ConformanceBnbChain", "BNB Chain, BSC", "BSC_RPC"],
  ["ConformanceArlBase", "ARL Protocol, Base", "BASE_RPC"],
  ["ConformanceReferencePR2144", "ERC reference code as proposed in ethereum/ERCs#2144", null],
  ["ConformanceReferencePR2144Narrowed", "the same PR narrowed to the expectedBudget check (56c28eb)", null],
  ["ConformanceBaseContracts142e669", "erc-8183/base-contracts at 142e669", null],
  ["ConformanceReferencePR2439", "ERC reference code as proposed in ethereum/ERCs#2439 (9c6e8dd)", null],
];

// Each test, the rule it checks (quoted or paraphrased from the Specification section) and whether it is a SHALL.
export const RULES = [
  ["test_createJob_opensAJobForTheCaller", "createJob opens an Open job with client = caller", "SHALL"],
  ["test_createJob_revertsWithoutAnEvaluator", "createJob reverts if the evaluator is zero", "SHALL"],
  ["test_createJob_revertsWhenExpiryIsNotInTheFuture", "createJob reverts unless expiredAt is in the future", "SHALL"],
  ["test_setProvider_clientOnlyOnceAndNeverZero", "setProvider: client only, once, never zero (when a job may start without one)", "SHALL"],
  ["test_fund_revertsWhileTheProviderIsUnset", "fund reverts while the provider is unset", "SHALL"],
  ["test_setBudget_theClientMaySetIt", "setBudget may be called by the client", "SHALL"],
  ["test_setBudget_theProviderMaySetIt", "setBudget may be called by the provider", "SHALL"],
  ["test_setBudget_revertsForAnyoneElse", "setBudget reverts for anyone else", "SHALL"],
  ["test_setBudget_revertsOnceFunded", "setBudget reverts once the job is not Open", "SHALL"],
  ["test_fund_revertsForAnyoneButTheClient", "fund reverts unless the caller is the client", "SHALL"],
  ["test_fund_revertsWhenTheBudgetIsZero", "fund reverts if the budget is zero", "SHALL"],
  ["test_fund_revertsWhenTheBudgetIsNotTheExpectedOne", "fund reverts if budget != expectedBudget (front-running guard)", "SHALL"],
  ["test_fund_movesExactlyTheBudgetIntoEscrow", "fund pulls exactly the budget into escrow and sets Funded", "SHALL"],
  ["test_fund_revertsOnceFunded", "fund reverts unless the job is Open", "SHALL"],
  ["test_submit_revertsForAnyoneButTheProvider", "submit reverts unless the caller is the provider", "SHALL"],
  ["test_submit_revertsUnlessFunded", "submit reverts unless the job is Funded", "SHALL"],
  ["test_submit_recordsTheWorkAndEmitsTheDeliverable", "submit sets Submitted and emits the deliverable", "SHALL"],
  ["test_complete_revertsForAnyoneButTheEvaluator", "complete reverts unless the caller is the evaluator", "SHALL"],
  ["test_complete_revertsUnlessSubmitted", "complete reverts unless the job is Submitted", "SHALL"],
  ["test_complete_paysTheProviderFromTheEscrow", "complete pays the provider (fees only on completion)", "SHALL"],
  ["test_reject_anOpenJobByTheClientOnly", "reject of an Open job: client only", "SHALL"],
  ["test_reject_aFundedJobByTheEvaluatorRefundsInFull", "reject of a Funded job: evaluator only, full refund", "SHALL"],
  ["test_reject_aSubmittedJobByTheEvaluatorRefundsInFull", "reject of a Submitted job: evaluator only, full refund", "SHALL"],
  ["test_claimRefund_revertsBeforeExpiry", "claimRefund reverts before expiredAt", "SHALL"],
  ["test_claimRefund_aFundedJobAtExpiryRefundsInFull", "claimRefund of a Funded job at expiredAt refunds in full", "SHALL"],
  ["test_claimRefund_aSubmittedJobAtExpiryRefundsInFull", "claimRefund of a Submitted job at expiredAt refunds in full", "SHALL"],
  ["test_claimRefund_revertsForOpenOrSettledJobs", "claimRefund reverts unless the job is Funded or Submitted", "SHALL"],
  ["test_completed_isFinal", "Completed is terminal, and its money moves once", "SHALL"],
  ["test_rejectedAndExpired_areFinal", "Rejected and Expired are terminal, and their money moves once", "SHALL"],
  ["test_should_claimRefund_anyoneMayTriggerIt", "anyone may trigger a refund after expiry", "RECOMMENDED"],
];

// The draft's optional hooks (ERC8183Hooks.sol). "stated" is a sentence or a table of the draft without SHALL, MUST or SHOULD.
export const HOOKS = [
  ["test_hooks_setProvider_isCalledAround", "setProvider: the hook is called before and after it", "SHALL"],
  ["test_hooks_setBudget_isCalledAround", "setBudget: the hook is called before and after it", "SHALL"],
  ["test_hooks_fund_isCalledAround", "fund: the hook is called before and after it", "SHALL"],
  ["test_hooks_submit_isCalledAround", "submit: the hook is called before and after it", "SHALL"],
  ["test_hooks_complete_isCalledAround", "complete: the hook is called before and after it", "SHALL"],
  ["test_hooks_reject_isCalledAround", "reject: the hook is called before and after it", "SHALL"],
  ["test_hooks_setProvider_data", "setProvider: data is abi.encode(provider, optParams)", "stated"],
  ["test_hooks_setBudget_data", "setBudget: data is abi.encode(amount, optParams)", "stated"],
  ["test_hooks_fund_data", "fund: data is optParams as it is", "stated"],
  ["test_hooks_submit_data", "submit: data is abi.encode(deliverable, optParams)", "stated"],
  ["test_hooks_complete_data", "complete: data is abi.encode(reason, optParams)", "stated"],
  ["test_hooks_reject_data", "reject: data is abi.encode(reason, optParams)", "stated"],
  ["test_hooks_aRefusalBeforeStopsTheCall", "a hook that reverts in beforeAction stops the call", "stated"],
  ["test_hooks_aRefusalAfterUndoesTheCall", "a hook that reverts in afterAction undoes the call", "stated"],
  ["test_hooks_aJobWithoutAHookWorks", "a job without a hook works as if there were no hooks", "SHALL"],
  ["test_hooks_claimRefund_isNeverHooked", "claimRefund never calls the hook, so no hook can block a refund", "SHALL"],
  ["test_hooks_reentry_aJobIsPaidOnce", "a hook that calls back into the escrow cannot get one job paid twice", "SHALL"],
  ["test_hooks_theHookHasNoPowers", "the hook itself cannot change a job", "MUST"],
  ["test_should_hooks_theirGasIsLimited", "hook calls have a gas limit", "SHOULD"],
];

// Not in the draft: one deadline for submitted work, proposed on Ethereum Magicians (t/27902, post 516) and in
// ethereum/ERCs#2439.
export const PROPOSED = [
  ["test_proposed_complete_worksUntilSettleBy", "complete works one second before settleBy"],
  ["test_proposed_complete_revertsFromSettleBy", "complete reverts at settleBy"],
  ["test_proposed_reject_revertsFromSettleBy", "reject of submitted work reverts at settleBy"],
  ["test_proposed_claimRefund_revertsBeforeSettleBy", "claimRefund of submitted work reverts one second before settleBy"],
  ["test_proposed_claimRefund_opensAtSettleBy", "claimRefund of submitted work succeeds at settleBy"],
  ["test_proposed_oneBlock_theOrderDoesNotDecideWhoIsPaid", "complete and claimRefund in one block at settleBy: either order ends the same way"],
  ["test_proposed_submit_revertsFromExpiredAt", "submit reverts at expiredAt (our addition, in ethereum/ERCs#2439 since d8bbfe7)"],
  ["test_proposed_reject_ofAFundedJobRevertsFromExpiredAt", "reject of a Funded job reverts at expiredAt (achemperety's addition, in ethereum/ERCs#2439 since 9c6e8dd)"],
  ["test_proposed_settleBy_saysWhenTheRefundOpensIfLater", "settleBy(jobId) says when the refund of submitted work opens, if that is later than expiredAt (in ethereum/ERCs#2439 since 9c6e8dd)"],
];

// Where each target keeps the evaluator's deadline (_settleBy in its test contract).
export const SETTLE_BY = ["expiredAt", "expiredAt", "expiredAt", "submission + review window", "expiredAt + 15 minutes", "expiredAt", "expiredAt", "expiredAt", "expiredAt", "expiredAt + 1 hour", "expiredAt"];

/** The results in what `forge test --json` prints. When an RPC fails, forge puts log lines of its own before them. */
export function resultsIn(out, err = "") {
  const line = out.split("\n").find((l) => l.startsWith("{"));
  if (!line) throw new Error(`forge did not run the tests: ${(err || out).trim().slice(0, 600)}`);
  return JSON.parse(line);
}

function runForge(forks) {
  const env = { ...process.env, ...forks, ERC8183_CONFORMANCE: "1", ERC8183_PROPOSED: "1", ERC8183_HOOKS: "1" };
  const cwd = fileURLToPath(new URL("..", import.meta.url));
  let out;
  let err = "";
  try {
    out = execFileSync("forge", ["test", "--match-path", "test/conformance/*", "--json"], { cwd, env, encoding: "utf8", maxBuffer: 256 * 1024 * 1024, stdio: ["ignore", "pipe", "pipe"] });
  } catch (e) {
    out = e.stdout ?? ""; // forge exits non-zero when any test fails; failures are the data here
    err = e.stderr || e.message;
  }
  return resultsIn(out, err);
}

async function blockOf(url) {
  const res = await fetch(url, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "eth_blockNumber", params: [] }) });
  return Number(BigInt((await res.json()).result));
}

/** The block each network is forked at, chosen before the run, so that the page names the blocks that were measured. Set
 *  <name>_BLOCK (say BASE_RPC_BLOCK) to repeat an older run. A network whose height cannot be read is left out, and its
 *  targets say "not run". Pavlo Tvardovskyi found, reviewing PR #46, that the heights used to be read after the run. */
export async function pinForks(rpc, env = process.env, newest = blockOf) {
  const forks = {};
  const blocks = {};
  for (const [name, url] of Object.entries(rpc)) {
    const key = `${name}_BLOCK`;
    let height = env[key];
    if (height === undefined) {
      try {
        height = await newest(url);
      } catch {
        forks[name] = "";
        blocks[name] = "unknown";
        continue;
      }
    }
    if (!/^[1-9][0-9]*$/.test(String(height)) || !Number.isSafeInteger(Number(height))) throw new Error(`${key}: ${JSON.stringify(height)} is not a block number`);
    forks[name] = url;
    forks[key] = blocks[name] = String(height);
  }
  return { forks, blocks };
}

// Why a test of the suite skips itself because its rule does not apply, in its own words.
export const NOT_HERE = [
  "a job cannot start without a provider here",
  "the hook is not called here",
  "this escrow has no hooks",
  "createJob takes no hook here",
  "the hook is stored and never called: a kernel without hooks, which the draft allows",
];

// What forge says when the RPC fails it. The test it was in then ends as a failure, whatever the escrow does.
export const RPC_FAILED = /database error|failed to get (account|storage|block|full block|transaction)|could not instantiate forked environment/i;

/** Why a test skipped itself, or undefined if it did not. Foundry 1.7.0 and 1.7.1 call it failed if a call had reverted before the
 *  skip, and leave their own word for a skip in front of the reason. */
export function skipped(result) {
  if (result?.status === "Skipped") return result.reason ?? "";
  return result?.status === "Failure" ? String(result.reason).match(/^FOUNDRY::SKIP(.*)$/s)?.[1] : undefined;
}

/** What a test's result says: "pass", "n/a", "not run", or "FAIL: " and what happened. A test that was skipped for any other reason
 *  than the suite's own did not check its rule, so it does not count as one that does not apply. */
export function verdict(result) {
  if (!result || RPC_FAILED.test(result.reason ?? "")) return "not run";
  if (result.status === "Success") return "pass";
  const skip = skipped(result);
  if (skip !== undefined) return NOT_HERE.includes(skip) ? "n/a" : "not run";
  const reason = String(result.reason ?? "failed");
  const must = reason.match(/^this call must succeed: (.*)$/);
  return must ? `FAIL: ${must[1]} reverts` : `FAIL: ${reason}`;
}

export function matrix(results) {
  const bySuite = Object.fromEntries(Object.entries(results).map(([k, v]) => [k.split(":").pop(), v.test_results]));
  const cell = (suite, test) => verdict(bySuite[suite]?.[`${test}()`]);
  const rows = RULES.map(([test, rule, level]) => [rule, level, ...TARGETS.map(([s]) => cell(s, test))]);
  const totals = TARGETS.map(([s]) => {
    const shall = RULES.filter(([, , l]) => l === "SHALL").map(([t]) => cell(s, t));
    if (shall.includes("not run")) return "not measured"; // 0/29 would say that the escrow follows nothing
    return `${shall.filter((c) => c === "pass").length}/${shall.filter((c) => c !== "n/a").length}`;
  });
  const proposedRows = PROPOSED.map(([test, rule]) => [rule, ...TARGETS.map(([s]) => cell(s, test))]);
  const hookRows = HOOKS.map(([test, rule, level]) => [rule, level, ...TARGETS.map(([s]) => cell(s, test))]);
  const unmeasured = TARGETS.filter(([s]) => [...RULES, ...PROPOSED, ...HOOKS].some(([test]) => cell(s, test) === "not run")).map(([, label]) => label);
  return { rows, proposedRows, hookRows, totals, unmeasured };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { forks, blocks } = await pinForks(RPC);
  const { rows, proposedRows, hookRows, totals, unmeasured } = matrix(runForge(forks));
  if (unmeasured.length) {
    console.error(`Not measured, or not all of it: ${unmeasured.join("; ")}. Do not publish this page, run it again.`);
    process.exitCode = 2;
  }
  const head = ["Rule", "Level", ...TARGETS.map(([, label]) => label)];
  const line = (cells) => `| ${cells.join(" | ")} |`;
  console.log(`Measured ${new Date().toISOString().slice(0, 10)} on forks of Arc testnet (block ${blocks.ARC_TESTNET_RPC}), Arc mainnet (block ${blocks.ARC_MAINNET_RPC}), Base (block ${blocks.BASE_RPC}) and BSC (block ${blocks.BSC_RPC}).\n`);
  console.log(line(head));
  console.log(line(head.map(() => "---")));
  for (const r of rows) console.log(line(r.map((c) => c.replaceAll("|", "/"))));
  console.log(line(["SHALL rules passed", "", ...totals]));

  console.log("\n## Hooks, optional in the draft\n");
  console.log("An escrow without hooks follows the draft, so these never count towards the 29. \"stated\" marks what the draft says without a SHALL, MUST or SHOULD. n/a: G2 Jobs and ARL Protocol have no hooks, and where the hook is not called there is no data to read.\n");
  console.log(line(head));
  console.log(line(head.map(() => "---")));
  for (const r of hookRows) console.log(line(r.map((c) => c.replaceAll("|", "/"))));

  console.log("\n## Proposed, not in the draft: one deadline for submitted work\n");
  console.log("From [Ethereum Magicians t/27902, post 516](https://ethereum-magicians.org/t/erc-8183-agentic-commerce/27902/516) and [ethereum/ERCs#2439](https://github.com/ethereum/ERCs/pull/2439). A failure here is not a departure from the draft, which has no such rule.\n");
  const proposedHead = ["Rule", ...TARGETS.map(([, label]) => label)];
  console.log(line(proposedHead));
  console.log(line(proposedHead.map(() => "---")));
  console.log(line(["settleBy is", ...SETTLE_BY]));
  for (const r of proposedRows) console.log(line(r.map((c) => c.replaceAll("|", "/"))));
}
