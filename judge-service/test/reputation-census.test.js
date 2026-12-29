// Who writes ERC-8004 reputation. The summary is a pure function of the feedback entries, so anyone with the same
// chain data gets the same numbers; these tests pin what is counted and what makes the census refuse to answer.
import test from "node:test";
import assert from "node:assert/strict";
import { RpcRequestError, createPublicClient, custom, encodeErrorResult, pad, parseAbi } from "viem";

const { agentExists, countAgents, printable, summarizeFeedback } = await import("../src/reputation-census-lib.js");

const a = (n) => "0x" + n.toString(16).padStart(40, "0");
/** `n` entries from one giver on one agent, indexed from 1 as the registry does. */
const entries = (agent, client, n, o = {}) => Array.from({ length: n }, (_, i) =>
  ({ agent, client, index: i + 1, tag1: "", tag2: "", revoked: false, ...o }));

test("entries, rated agents and who wrote them, largest giver first", () => {
  const r = summarizeFeedback([...entries(0, a(1), 1), ...entries(0, a(2), 2), ...entries(4, a(2), 1)], 10);
  assert.equal(r.agents, 10);
  assert.equal(r.ratedAgents, 2);
  assert.equal(r.entries, 4);
  assert.deepEqual(r.givers, [
    { address: a(2), entries: 3, agents: 2, share: 0.75 },
    { address: a(1), entries: 1, agents: 1, share: 0.25 },
  ]);
});

test("one giver written in two letter cases is one giver", () => {
  const upper = a(0xabc).toUpperCase().replace("0X", "0x");
  const r = summarizeFeedback([...entries(0, a(0xabc), 1), ...entries(1, upper, 1)], 2);
  assert.equal(r.givers.length, 1);
  assert.equal(r.givers[0].entries, 2);
});

test("tags are grouped by the first tag, with the second tags seen under it", () => {
  const r = summarizeFeedback([
    ...entries(0, a(1), 2, { tag1: "liveness", tag2: "liveness-check" }),
    ...entries(1, a(1), 1, { tag1: "liveness", tag2: "slow" }),
    ...entries(2, a(1), 1),
  ], 3);
  assert.deepEqual(r.tags, [
    { tag: "liveness", entries: 3, share: 0.75, second: ["liveness-check", "slow"] },
    { tag: "", entries: 1, share: 0.25, second: [""] },
  ]);
});

test("a revoked entry is counted as revoked and nowhere else", () => {
  const rows = [...entries(0, a(1), 1), ...entries(1, a(2), 1, { revoked: true, tag1: "trust" })];
  const r = summarizeFeedback(rows, 2);
  assert.equal(r.entries, 1);
  assert.equal(r.revoked, 1);
  assert.equal(r.ratedAgents, 1);
  assert.deepEqual(r.givers.map((g) => g.address), [a(1)]);
  assert.deepEqual(r.tags.map((t) => t.tag), [""]);
});

test("no entries at all is an answer, not a division by zero", () => {
  const r = summarizeFeedback([], 3);
  assert.deepEqual({ entries: r.entries, ratedAgents: r.ratedAgents, givers: r.givers, tags: r.tags },
    { entries: 0, ratedAgents: 0, givers: [], tags: [] });
});

// The registry numbers each giver's entries on an agent 1, 2, 3 ... so a hole or a repeat means the read was incomplete.
test("a missing or repeated entry stops the census", () => {
  const three = entries(7, a(1), 3);
  assert.throws(() => summarizeFeedback([three[0], three[2]], 8), /agent 7.*entry 2/);
  assert.throws(() => summarizeFeedback([...three, three[1]], 8), /agent 7.*entry 2/);
});

test("the number of agents is found from which ids exist, in few reads", async () => {
  for (const n of [0, 1, 2, 3, 64, 65, 1866]) {
    let reads = 0;
    const found = await countAgents(async (id) => { reads++; return id < n; });
    assert.equal(found, n);
    assert.ok(reads <= 26, `${n} agents took ${reads} reads`);
  }
});

// The end of the list is where an id does not exist. If anything else were read as "does not exist", a passing RPC error
// would cut the census short and the numbers would still look complete.
const REGISTRY = a(0x8004);
const errors = parseAbi(["error ERC721NonexistentToken(uint256 tokenId)", "error Paused()"]);
const nonexistent = (id) => encodeErrorResult({ abi: errors, errorName: "ERC721NonexistentToken", args: [id] });
/** Asks agentExists about id 7 on a chain whose RPC answers eth_call with `answer`. */
const ask = (answer) => agentExists(createPublicClient({ transport: custom({ request: async ({ method }) => {
  assert.equal(method, "eth_call");
  return answer();
} }, { retryCount: 0 }) }), REGISTRY, 7, 100n);
/** The error viem's HTTP transport throws for an RPC error with this code, message and data. */
const rpcError = (code, message, data) => () => { throw new RpcRequestError({ body: {}, url: "http://rpc.test", error: { code, message, data } }); };

test("an agent exists when the registry names its owner", async () => {
  assert.equal(await ask(() => pad(a(5))), true);
});

test("an agent does not exist when the registry says so, about that id", async () => {
  assert.equal(await ask(rpcError(3, "execution reverted", nonexistent(7n))), false);
  assert.equal(await ask(rpcError(-32000, "execution reverted", nonexistent(7n))), false);
  await assert.rejects(ask(rpcError(3, "execution reverted", nonexistent(8n))), "the answer is about another id");
});

test("any other failure is an error, never the end of the list", async () => {
  await assert.rejects(ask(rpcError(-32603, "Internal error")), "an internal RPC error");
  await assert.rejects(ask(rpcError(-32603, "execution reverted")), "a revert without a reason");
  await assert.rejects(ask(rpcError(3, "execution reverted", encodeErrorResult({ abi: errors, errorName: "Paused" }))), "another revert");
  await assert.rejects(ask(rpcError(-32005, "rate limit exceeded")), "a rate limit");
  await assert.rejects(ask(() => "0x"), "an address with no contract");
});

// Tags are free text that anyone can write on chain, so they must not reach a terminal as they are.
test("a tag is printed without control or direction characters, and not at any length", () => {
  assert.equal(printable("liveness-check"), "liveness-check");
  assert.equal(printable("caf\u00e9 \u4f60\u597d"), "caf\u00e9 \u4f60\u597d", "ordinary text is left alone");
  assert.equal(printable("a\u001b[2Jb\nc"), "a\\u001b[2Jb\\u000ac");
  assert.equal(printable("x\u009b31m\u202ey"), "x\\u009b31m\\u202ey");
  assert.equal(printable("z".repeat(500)), "z".repeat(60) + "...");
});
