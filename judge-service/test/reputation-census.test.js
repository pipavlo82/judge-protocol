// Who writes ERC-8004 reputation. The summary is a pure function of the feedback entries, so anyone with the same
// chain data gets the same numbers; these tests pin what is counted and what makes the census refuse to answer.
import test from "node:test";
import assert from "node:assert/strict";

const { countAgents, summarizeFeedback } = await import("../src/reputation-census-lib.js");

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
