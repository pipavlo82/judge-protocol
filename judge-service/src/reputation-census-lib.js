// Who writes ERC-8004 reputation on a chain: a pure function of the ReputationRegistry's entries.
//
// An entry is { agent, client, index, tag1, tag2, revoked }, where client is the address that gave the feedback and
// index is the registry's own number for it (each client's entries on an agent run 1, 2, 3 ...).
import { BaseError, ContractFunctionRevertedError, parseAbi, parseAbiItem } from "viem";
import { scanRanges } from "./census-lib.js";

const IDENTITY_ABI = parseAbi([
  "function ownerOf(uint256 agentId) view returns (address)",
  "error ERC721NonexistentToken(uint256 tokenId)",
]);

/**
 * Whether the IdentityRegistry holds agent `id` at `blockNumber`. Only the registry's own ERC721NonexistentToken, about this
 * id, means no. Everything else is thrown: viem reports some plain RPC failures as reverts, and reading one of those as
 * "does not exist" would end the list early without a trace.
 */
export async function agentExists(client, identity, id, blockNumber) {
  try {
    await client.readContract({ address: identity, abi: IDENTITY_ABI, functionName: "ownerOf", args: [BigInt(id)], blockNumber });
    return true;
  } catch (e) {
    const revert = e instanceof BaseError ? e.walk((x) => x instanceof ContractFunctionRevertedError) : null;
    if (revert?.data?.errorName === "ERC721NonexistentToken" && revert.data.args[0] === BigInt(id)) return false;
    throw e;
  }
}

/**
 * On-chain text made safe to print: anyone can write a tag, so control characters (which can drive a terminal) and
 * direction marks (which can reorder a line) are shown as escapes, and long text is cut.
 */
export function printable(text, max = 60) {
  const cut = text.length > max ? text.slice(0, max) + "..." : text;
  return cut.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, (c) => [...Array(c.length).keys()]
    .map((i) => "\\u" + c.charCodeAt(i).toString(16).padStart(4, "0")).join(""));
}

/**
 * How many agents an IdentityRegistry holds, from exists(id). Ids are given out in order from 0, so this doubles until
 * an id is missing, then bisects.
 */
export async function countAgents(exists) {
  if (!(await exists(0))) return 0;
  let lo = 0, hi = 1; // lo exists; hi is the next candidate
  while (await exists(hi)) { lo = hi; hi *= 2; }
  while (hi - lo > 1) {
    const mid = Math.floor((lo + hi) / 2);
    if (await exists(mid)) lo = mid; else hi = mid;
  }
  return lo + 1;
}

/** Throws unless every client's entries on every agent run 1..n with no hole and no repeat. */
function checkComplete(rows) {
  const indexes = new Map();
  for (const r of rows) {
    const key = `agent ${r.agent}, client ${r.client.toLowerCase()}`;
    if (!indexes.has(key)) indexes.set(key, []);
    indexes.get(key).push(r.index);
  }
  for (const [key, list] of indexes) {
    list.sort((x, y) => x - y);
    list.forEach((index, i) => {
      if (index !== i + 1) throw new Error(`${key}: entry ${Math.min(index, i + 1)} is missing or repeated`);
    });
  }
}

/** What the ReputationRegistry emits for every new entry. */
export const FEEDBACK_EVENT = parseAbiItem("event NewFeedback(uint256 indexed agentId, address indexed clientAddress, uint64 feedbackIndex, int128 value, uint8 valueDecimals, string indexed indexedTag1, string tag1, string tag2, string endpoint, string feedbackURI, bytes32 feedbackHash)");

/** The entries written in blocks `from` to `to`, both included, oldest first. Throws if one of those blocks cannot be read. */
export async function entriesBetween(client, reputation, from, to, { span = 5_000, ...scan } = {}) {
  const { totals, failed } = await scanRanges(from, to, async (a, b) => ({ logs: await client.getLogs({
    address: reputation, event: FEEDBACK_EVENT, fromBlock: BigInt(a), toBlock: BigInt(b) }) }), { span, ...scan });
  if (failed.length) throw new Error(`block ${failed[0][0]} could not be read`);
  return (totals.logs ?? []).map((l) => ({ block: Number(l.blockNumber), logIndex: l.logIndex, tx: l.transactionHash, agent: Number(l.args.agentId),
    client: l.args.clientAddress, tag1: l.args.tag1, tag2: l.args.tag2 }))
    .sort((x, y) => x.block - y.block || x.logIndex - y.logIndex);
}

export function summarizeFeedback(rows, agents) {
  checkComplete(rows);
  const live = rows.filter((r) => !r.revoked);
  const givers = new Map(), tags = new Map();
  for (const r of live) {
    const address = r.client.toLowerCase();
    const giver = givers.get(address) ?? { entries: 0, agents: new Set() };
    giver.entries++; giver.agents.add(r.agent);
    givers.set(address, giver);
    const tag = tags.get(r.tag1) ?? { entries: 0, second: new Set() };
    tag.entries++; tag.second.add(r.tag2);
    tags.set(r.tag1, tag);
  }
  const mostFirst = (x, y) => y.entries - x.entries;
  return {
    agents,
    ratedAgents: new Set(live.map((r) => r.agent)).size,
    entries: live.length,
    revoked: rows.length - live.length,
    givers: [...givers].map(([address, g]) =>
      ({ address, entries: g.entries, agents: g.agents.size, share: g.entries / live.length })).sort(mostFirst),
    tags: [...tags].map(([tag, t]) =>
      ({ tag, entries: t.entries, share: t.entries / live.length, second: [...t.second] })).sort(mostFirst),
  };
}
