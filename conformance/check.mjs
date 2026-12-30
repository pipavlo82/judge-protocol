#!/usr/bin/env node
// Runs the ERC-8183 draft's rules as tests against a deployed escrow, on a local fork of its chain. Nothing is sent to any
// chain and no key is needed. Node 18 or later and Foundry; no npm packages.
//   node conformance/check.mjs --escrow 0x... --rpc https://...
import { spawn, spawnSync } from "node:child_process";
import { createServer } from "node:http";
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, renameSync, rmSync } from "node:fs";
import { homedir } from "node:os";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { RULES, PROPOSED, HOOKS, NOT_HERE, RPC_FAILED, skipped, verdict } from "../contracts/script/conformance-matrix.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const DOCS = "https://github.com/vijaygopalbalasa/judge-protocol/blob/master/docs/CONFORMANCE.md";
const FORGE_STD = { tag: "v1.16.2", commit: "bf647bd6046f2f7da30d0c2bf435e5c76a780c1b" };

const USAGE = `usage: node check.mjs --escrow 0x... --rpc https://...
  --token 0x...   the token it pays in, if the escrow does not say (no paymentToken())
  --block N       measure at this block (default: the newest)
  --hooks         also the draft's optional hooks, for an escrow that has them; they are counted apart
  --proposed      also the nine tests of a deadline for submitted work, which the draft does not have
  --accept a,b    rules this escrow leaves out on purpose, by test name; any other broken rule still fails the run
  --json          print the result as JSON
exit code: 0 every rule is followed or accepted, 1 a rule is not followed, 2 the escrow or one of the rules could not be measured
`;

/** Something that stops the measurement, in words for the person who started it. */
class NotMeasured extends Error {}
class Usage extends Error {}

/** Words from outside (a contract's revert, an error of the RPC or of forge), safe to print: without the RPC address, which
 *  often holds a key, on one line, and never a command to GitHub's runner. */
export function clean(words, rpc = "", most = 600) {
  let t = String(words);
  for (const part of secretParts(rpc)) t = t.replaceAll(part, "(the RPC address)");
  t = t.replace(/[\p{C}\p{Zl}\p{Zp}]+/gu, " ").replace(/:(?=:)/g, ": ").replace(/##(?=\[)/g, "# #").trim();
  return t.length > most ? `${t.slice(0, most)}...` : t;
}

/** The RPC address as it may turn up in an error: whole, or any part long enough to be a key. */
function secretParts(rpc) {
  const parts = [];
  try {
    const u = new URL(rpc);
    parts.push(u.pathname + u.search, u.password, u.username, ...u.pathname.split("/"), ...u.searchParams.values());
  } catch {
    // not a URL: only the whole of it
  }
  const whole = [rpc, ...(parts.length ? [new URL(rpc).href] : [])].filter(Boolean);
  return [...whole, ...parts.filter((p) => p.length >= 8)].sort((a, b) => b.length - a.length);
}

/** Foundry's own binary: other tools are called "forge" too. */
export function foundry(name) {
  for (const path of [name, join(homedir(), ".foundry", "bin", name)]) {
    const r = spawnSync(path, ["--version"], { encoding: "utf8" });
    if (r.status === 0 && new RegExp(`^${name}\\b`, "i").test(r.stdout)) return path;
  }
  throw new NotMeasured(`Foundry's ${name} was not found. Install it from https://getfoundry.sh`);
}

const git = (...args) => spawnSync("git", args, { encoding: "utf8" });

export function checkCommit(dir, commit) {
  const head = (git("-C", dir, "rev-parse", "HEAD").stdout ?? "").trim();
  if (head !== commit) throw new NotMeasured(`${dir} is at ${head || "no commit"}, not the commit this was tested with (${commit}): delete it and run this again`);
}

/** The repository's own forge-std if its submodules are there, else a copy at the same commit, fetched once. */
function forgeStd() {
  const submodule = join(here, "..", "contracts", "lib", "forge-std");
  if (existsSync(join(submodule, "src", "Test.sol"))) return submodule;
  const own = join(here, "lib", "forge-std");
  if (!existsSync(own)) {
    mkdirSync(dirname(own), { recursive: true });
    const fresh = mkdtempSync(`${own}-`); // under its real name only once it is known to be the right one
    try {
      const clone = git("clone", "-q", "--depth", "1", "--branch", FORGE_STD.tag, "https://github.com/foundry-rs/forge-std", fresh);
      if (clone.status !== 0) throw new NotMeasured(`could not fetch forge-std ${FORGE_STD.tag}: ${clone.stderr || clone.error}`);
      checkCommit(fresh, FORGE_STD.commit);
      if (!existsSync(own)) renameSync(fresh, own); // another run may have been faster
    } finally {
      rmSync(fresh, { recursive: true, force: true });
    }
  }
  checkCommit(own, FORGE_STD.commit);
  return own;
}

function settings(argv, env) {
  const s = {
    escrow: env.ERC8183_ESCROW, rpc: env.ERC8183_RPC, token: env.ERC8183_TOKEN, block: env.ERC8183_BLOCK,
    accept: env.ERC8183_ACCEPT, json: false,
    proposed: /^(1|true)$/i.test(env.ERC8183_PROPOSED ?? ""), hooks: /^(1|true)$/i.test(env.ERC8183_HOOKS ?? ""),
  };
  for (let i = 0; i < argv.length; i++) {
    const [, name, value] = argv[i].match(/^--([a-z]+)(?:=(.*))?$/s) ?? [];
    if (["proposed", "hooks", "json"].includes(name) && value === undefined) s[name] = true;
    else if (["escrow", "rpc", "token", "block", "accept"].includes(name) && (value ?? argv[i + 1]) !== undefined) s[name] = value ?? argv[++i];
    else throw new Usage(name ? `--${name}: unknown, or its value is missing` : `argument ${i + 1} has no name, like --escrow`);
  }
  const address = /^0x[0-9a-fA-F]{40}$/;
  if (!address.test(s.escrow ?? "")) throw new Usage("--escrow has to be an address, 0x and 40 hex digits (in a workflow file it needs quotes)");
  if (!s.rpc) throw new Usage("--rpc is missing: the RPC address of the chain the escrow is on");
  if (s.token && !address.test(s.token)) throw new Usage("--token has to be an address, 0x and 40 hex digits");
  if (s.block && !/^\d+$/.test(s.block)) throw new Usage("--block has to be a number");
  s.accept = (s.accept ?? "").split(/[\s,]+/).filter(Boolean);
  const known = new Set([...RULES, ...HOOKS, ...PROPOSED].map(([test]) => test));
  const unknown = s.accept.filter((t) => !known.has(t));
  if (unknown.length) throw new Usage(`--accept: there is no rule called ${unknown.join(", ")}`);
  return s;
}

/** What the RPC says to one request, as it came. */
async function post(rpc, body, ms) {
  const res = await fetch(rpc, { method: "POST", headers: { "content-type": "application/json" }, body, signal: AbortSignal.timeout(ms) });
  return { status: res.status, text: await res.text() };
}

async function ask(rpc, method) {
  let body;
  try {
    body = JSON.parse((await post(rpc, JSON.stringify({ jsonrpc: "2.0", id: 1, method, params: [] }), 20_000)).text);
  } catch {
    throw new NotMeasured("the RPC does not answer");
  }
  if (typeof body?.result !== "string") throw new NotMeasured(`the RPC refuses ${method}${body?.error?.message ? `: ${body.error.message}` : ""}`);
  return Number(BigInt(body.result));
}

// What the fork is made of. Forge asks other things too, such as what kind of node this is. It can do without those, or says so.
const READ = /"(eth_get(?:Balance|TransactionCount|Code|StorageAt|BlockByNumber|BlockByHash))"/;

/** Whether this answers a read. A node that does not have a block says null, and forge then says which one is missing. */
const answers = (read, said) => (read.includes("Block") ? typeof said?.result === "object" : /^0x[0-9a-f]*$/i.test(said?.result));

/** One request of forge, passed on. A read that the RPC is too busy for is asked again, for less than the 45 seconds that forge
 *  waits for it. `gaveOut` says why there is no answer to a read. */
async function passOn(rpc, body) {
  const read = body.match(READ)?.[1];
  const end = Date.now() + 40_000;
  for (let wait = 500; ; wait *= 2) {
    const answer = await post(rpc, body, Math.max(1, end - Date.now())).catch((e) => ({ status: 502, text: String(e.cause?.message ?? e.message) }));
    if (!read) return answer;
    let said = [];
    try {
      said = [].concat(JSON.parse(answer.text));
    } catch {
      // not JSON, so not an answer
    }
    if (answer.status === 200 && said.length && said.every((x) => answers(read, x))) return answer;
    const error = said.find((x) => x?.error)?.error;
    const busy = [429, 503].includes(answer.status) || [429, -32005].includes(error?.code) || /rate limit|too many requests|header not found/i.test(error?.message);
    if (busy && wait <= 4_000 && Date.now() + wait < end) await new Promise((r) => setTimeout(r, wait));
    else return { ...answer, gaveOut: `${read}: ${answer.status === 200 ? "" : `HTTP ${answer.status} `}${error?.message ?? answer.text}` };
  }
}

/** Forge reads the chain through this, at an address of this computer. Most of all its versions 1.8 to 1.10 can take a read without
 *  an answer for a call that reverts, and a test that expects a revert may then pass without having checked anything. With one
 *  read refused at a time, each of nine versions from 1.5.1 to 1.11.0 finished some run as if nothing had happened. So whatever forge
 *  makes of it, one such read ends the run. */
async function relay(rpc, gaveOut) {
  const server = createServer((req, res) => {
    let body = "";
    req.setEncoding("utf8").on("data", (part) => (body += part)).on("end", () => passOn(rpc, body).then((answer) => {
      if (answer.gaveOut) gaveOut(answer.gaveOut);
      res.writeHead(answer.status, { "content-type": "application/json" }).end(answer.text);
    }).catch((e) => gaveOut(String(e)))); // a mistake in here, which must not end in the exit code of a broken rule
  });
  await new Promise((ready) => server.listen(0, "127.0.0.1", ready));
  return server;
}

async function runForge(s, block) {
  // -vv: without it forge leaves the logs of test_forms out of the JSON.
  const args = ["test", "--root", here, "--match-contract", "^DeployedEscrow$", "--json", "-vv", "--remappings", `forge-std/=${join(forgeStd(), "src")}/`];
  const path = foundry("forge");
  let forge, why;
  const server = await relay(s.rpc, (reason) => {
    why ??= reason;
    forge?.kill();
  });
  const env = {
    ...process.env, ERC8183_ESCROW: s.escrow, ERC8183_RPC: `http://127.0.0.1:${server.address().port}`, ERC8183_BLOCK: String(block),
    ERC8183_TOKEN: s.token, ERC8183_PROPOSED: s.proposed ? "true" : "false", ERC8183_HOOKS: s.hooks ? "true" : "false",
    NO_PROXY: [process.env.NO_PROXY || process.env.no_proxy, "127.0.0.1"].filter(Boolean).join(","),
  };
  if (!s.token) delete env.ERC8183_TOKEN;
  forge = spawn(path, args, { env, stdio: ["ignore", "pipe", "pipe"] });
  let out = "", err = "";
  forge.stdout.setEncoding("utf8").on("data", (part) => (out += part));
  forge.stderr.setEncoding("utf8").on("data", (part) => (err += part));
  await new Promise((done) => forge.on("error", (e) => done((err += e))).on("close", done));
  server.close();
  if (why !== undefined) throw new NotMeasured(`the RPC failed during the run, so try again or use another one: ${why}`);
  const line = out.split("\n").find((l) => l.startsWith("{"));
  const suite = line && Object.entries(JSON.parse(line)).find(([name]) => name.endsWith(":DeployedEscrow"));
  if (!suite) throw new NotMeasured(`forge did not run the tests: ${err || out}`);
  return suite[1].test_results;
}

// What test_forms logs, in the shape it has to have.
const CALL = /^[A-Za-z]+\([a-z0-9,]*\)$/;
// Why the hook tests cannot tell whether an escrow has hooks, in their own words.
const NO_TELLING = ["not measured: createJob refuses the hook of the test", "not measured: no job gets through with the hook of the test"];
const LEARNED = {
  createJob: CALL, setProvider: /^$|^[A-Za-z]+\([a-z0-9,]*\)$/, setBudget: CALL, fund: CALL, submit: CALL, complete: CALL, reject: CALL,
  claimRefund: CALL, read: CALL, token: /^0x[0-9a-fA-F]{40}$/, hook: /^(none|needed)$/, refundDelay: /^(never|\d+)$/,
};

/** The escrow and its token can log such lines too, while the job is played. Those come first, so the last one of each name is
 *  the test's own, and nothing but these names in this shape is used. */
function readLearned(logs) {
  const said = new Map(logs.map((l) => [l.slice(0, l.indexOf(": ")), l.slice(l.indexOf(": ") + 2)]));
  return Object.fromEntries(Object.entries(LEARNED).map(([name, shape]) => {
    if (!shape.test(said.get(name) ?? "?")) throw new NotMeasured(`forge did not say how the escrow is called (${name} is missing); is this a version of Foundry before 1.5?`);
    return [name, said.get(name)];
  }));
}

function read(results, s) {
  // One such failure is enough: nothing else from that run can be trusted either.
  const gaveOut = Object.values(results).map((x) => String(x.reason ?? "")).find((why) => RPC_FAILED.test(why));
  if (gaveOut) throw new NotMeasured(`the RPC failed during the run, so try again or use another one: ${gaveOut}`);
  const setUp = results["setUp()"];
  if (setUp) throw new NotMeasured(String(setUp.reason ?? "setUp failed").replace(/^not measured: /, ""));
  const { token, hook, refundDelay, ...forms } = readLearned(results["test_forms()"]?.decoded_logs ?? []);
  const rule = (level) => ([test, text]) => {
    const said = verdict(results[`${test}()`]);
    const r = { test, rule: text, level, result: said.startsWith("FAIL") ? "fail" : said };
    if (r.result === "fail") r.why = clean(said.slice("FAIL: ".length), s.rpc);
    if (r.why?.startsWith("not measured: ")) Object.assign(r, { result: "not measured", why: r.why.slice("not measured: ".length) });
    if (r.result === "not run") Object.assign(r, { result: "not measured", why: "forge did not run it" });
    // A job may start without a provider here, but no known form of setProvider works: a gap in this tool, or a broken rule.
    // It cannot tell, so it does not say "broken".
    if (test === "test_setProvider_clientOnlyOnceAndNeverZero" && !forms.setProvider) Object.assign(r, { result: "not measured", why: "no known form of setProvider works" });
    if (r.why) r.accepted = s.accept.includes(test);
    return r;
  };
  // The first hook test applies to every escrow that has hooks. If it was skipped, all of them were, for the same reason.
  const first = skipped(results["test_hooks_aJobWithoutAHookWorks()"]);
  const noHooks = s.hooks && [...NOT_HERE, ...NO_TELLING].includes(first) ? first : "";
  const rules = [...RULES.map((r) => rule(r[2])(r)), ...(s.hooks && !noHooks ? HOOKS.map(rule("HOOKS")) : []), ...(s.proposed ? PROPOSED.map(rule("PROPOSED")) : [])];
  const count = (level) => {
    const of = rules.filter((r) => r.level === level && r.result !== "n/a" && r.result !== "not measured");
    return { passed: of.filter((r) => r.result === "pass").length, of: of.length };
  };
  // The gas limit is a SHOULD, so it is told apart from the rules.
  const gas = rules.find((r) => r.test === "test_should_hooks_theirGasIsLimited");
  const hookRules = count("HOOKS");
  if (gas && gas.result !== "n/a") Object.assign(hookRules, { passed: hookRules.passed - (gas.result === "pass"), of: hookRules.of - 1, gasLimit: gas.result === "pass" });
  return {
    shall: count("SHALL"), recommended: count("RECOMMENDED"), proposed: s.proposed ? count("PROPOSED") : null,
    hooks: !s.hooks ? null : noHooks ? { ...hookRules, why: noHooks } : hookRules,
    token, needsAHook: hook === "needed", forms,
    refundOfSubmittedWork: refundDelay === "never" ? "never" : refundDelay === "0" ? "from expiredAt" : `${refundDelay} seconds after expiredAt`,
    rules,
  };
}

const failed = (r) => r.rules.filter((x) => x.result === "fail");
const unmeasured = (r) => r.rules.filter((x) => x.result === "not measured");
const nowPasses = (r, s) => r.rules.filter((x) => x.result === "pass" && s.accept.includes(x.test));
const hooksUnmeasured = (r) => /^not measured: /.test(r.hooks?.why ?? "");

function hooksLine({ passed, of, gasLimit, why }) {
  if (!why) return `${passed} of ${of} rules followed, ${gasLimit ? "with a gas limit (recommended)" : "no gas limit (recommended)"}`;
  return why.startsWith("not measured: ") ? `${why}. If this escrow has no hooks, leave --hooks out.` : `they do not apply, ${why}`;
}

const counts = (r) => `${r.shall.passed} of ${r.shall.of} SHALL rules followed${unmeasured(r).length ? `, ${unmeasured(r).length} not measured` : ""}`;

function text(r, s) {
  const lines = [`ERC-8183 conformance of ${r.escrow}`, `chain ${r.chainId}, block ${r.block}, on a local fork: nothing was sent to any chain`, ""];
  lines.push(`${counts(r)}, ${r.recommended.passed} of ${r.recommended.of} recommended${r.proposed ? `, ${r.proposed.passed} of ${r.proposed.of} proposed (not in the draft)` : ""}`);
  if (r.hooks) lines.push(`Hooks (optional in the draft): ${hooksLine(r.hooks)}`);
  if (r.needsAHook) lines.push("This escrow takes no job without a hook, so every job of this run had one that does nothing.");
  lines.push("");
  for (const x of failed(r)) lines.push(`  FAIL  ${x.rule}${{ PROPOSED: " (proposed, not in the draft)", HOOKS: " (hooks)" }[x.level] ?? ""}${x.accepted ? " (accepted)" : ""}`, `        ${x.why}`, `        ${x.test}`);
  for (const x of unmeasured(r)) lines.push(`  ?     ${x.rule}${x.accepted ? " (accepted)" : ""}`, `        not measured: ${x.why}`, `        ${x.test}`);
  for (const x of r.rules.filter((y) => !y.why)) lines.push(`  ${x.result === "pass" ? "ok " : "n/a"}   ${x.rule}`);
  lines.push("", `Submitted work is refunded: ${r.refundOfSubmittedWork}`, `Called as: ${Object.values(r.forms).filter(Boolean).join(", ")}`);
  for (const x of nowPasses(r, s)) lines.push(`${x.test} is on the accepted list, but it passes: it can come off`);
  if (unmeasured(r).some((x) => !x.accepted)) lines.push("", "A rule that could not be measured keeps this from passing. Check it by hand, then accept it by its name.");
  if (failed(r).length) lines.push("", "A rule not followed is a difference from the draft, not by itself a vulnerability. What the common ones mean:", `${DOCS}#what-each-difference-means`);
  return lines.join("\n") + "\n";
}

/** Outside words in Markdown: as code, so that nothing in them is a link, a picture or the end of the table. */
const quoted = (why) => `\`${why.replaceAll("`", "'").replaceAll("|", "/")}\``;

function markdown(r, s) {
  const open = (x, what) => `${x.accepted ? `${what}, accepted` : `**${what}**`}: ${quoted(x.why)}`;
  const cell = (x) => (x.result === "fail" ? open(x, "not followed") : x.why ? open(x, "not measured") : x.result === "pass" ? "followed" : "does not apply");
  const table = (levels) => ["| Rule | Result |", "| --- | --- |", ...r.rules.filter((x) => levels.includes(x.level)).map((x) => `| ${x.rule} | ${cell(x)} |`)];
  const lines = [`### ERC-8183: ${counts(r)}`, "", `\`${r.escrow}\` on chain ${r.chainId}, block ${r.block}, on a local fork. A rule not followed is a difference from the draft, not by itself a vulnerability: [what the common ones mean](${DOCS}#what-each-difference-means).`, "", ...table(["SHALL", "RECOMMENDED"])];
  if (r.needsAHook) lines.push("", "This escrow takes no job without a hook, so every job of this run had one that does nothing.");
  if (r.hooks) lines.push("", `**Hooks, optional in the draft:** ${hooksLine(r.hooks)}`, "", ...(r.hooks.why ? [] : table(["HOOKS"])));
  if (r.proposed) lines.push("", `**Proposed, not in the draft:** ${r.proposed.passed} of ${r.proposed.of}`, "", ...table(["PROPOSED"]));
  for (const x of nowPasses(r, s)) lines.push("", `\`${x.test}\` is on the accepted list, but it passes: it can come off.`);
  return lines.join("\n") + "\n";
}

/** In GitHub Actions: the table on the run's page, and values for later steps. */
function toGitHub(env, md, outputs) {
  if (env.GITHUB_STEP_SUMMARY) appendFileSync(env.GITHUB_STEP_SUMMARY, md);
  if (env.GITHUB_OUTPUT) appendFileSync(env.GITHUB_OUTPUT, Object.entries(outputs).map(([k, v]) => `${k}=${v}\n`).join(""));
}

async function main() {
  let s = { rpc: "" };
  try {
    s = settings(process.argv.slice(2), process.env);
    const chainId = await ask(s.rpc, "eth_chainId");
    const block = s.block ? Number(s.block) : await ask(s.rpc, "eth_blockNumber");
    const r = { measured: true, escrow: s.escrow, chainId, block, ...read(await runForge(s, block), s) };
    process.stdout.write(s.json ? JSON.stringify(r, null, 2) + "\n" : text(r, s));
    toGitHub(process.env, markdown(r, s), { measured: true, passed: r.shall.passed, of: r.shall.of, failed: failed(r).map((x) => x.test).join(","), unmeasured: unmeasured(r).map((x) => x.test).join(",") });
    const open = r.rules.filter((x) => x.why && !x.accepted);
    return open.some((x) => x.result === "fail") ? 1 : open.length || hooksUnmeasured(r) ? 2 : 0;
  } catch (e) {
    if (e instanceof Usage) {
      process.stderr.write(`${e.message}\n\n${USAGE}`);
      return 2;
    }
    // Also for a mistake in this file: whatever stopped it, no rule was found to be broken.
    const why = clean(e instanceof NotMeasured ? e.message : `this tool failed: ${e.stack ?? e}`, s.rpc);
    if (s.json) process.stdout.write(JSON.stringify({ measured: false, escrow: s.escrow, why }, null, 2) + "\n");
    else process.stderr.write(`Not measured: ${why}\n`);
    toGitHub(process.env, `### ERC-8183: not measured\n\n${quoted(why)}\n`, { measured: false });
    return 2;
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.exitCode = await main();
