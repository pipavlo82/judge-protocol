#!/usr/bin/env node
// Who writes ERC-8004 reputation on a chain? Reads every feedback entry about every registered agent, no sampling.
//
//   node judge-service/src/reputation-census.mjs --rpc <url> [--testnet] [--since N] [--block N] [--out <file.jsonl>]
//
// --rpc <url>       JSON-RPC endpoint of the chain to read
// --testnet         use the ERC-8004 team's testnet registries instead of the mainnet ones
// --identity <a>, --reputation <a>   other registries
// --block N         read the chain as it was at block N (default: the latest block), so a run can be repeated
// --since N         instead of the full count, list what was written from block N on, up to --block
// --out <file>      also write every entry, one JSON line each
//
// It needs no keys and only reads. The definitions are in reputation-census-lib.js. If an agent cannot be read, or a
// giver's entries on an agent have a hole, it prints no numbers and exits 1. The same goes for a block --since cannot read.
import fs from "node:fs";
import { createPublicClient, http, parseAbi } from "viem";
import { fetchAll } from "./census-lib.js";
import { agentExists, countAgents, entriesBetween, printable, summarizeFeedback } from "./reputation-census-lib.js";

const argv = process.argv.slice(2);
const opt = (name, dflt) => { const i = argv.indexOf(name); return i > -1 ? argv[i + 1] : dflt; };
const RPC = opt("--rpc");
if (!RPC) { console.error("usage: node judge-service/src/reputation-census.mjs --rpc <url> [--testnet] [--since N] [--block N] [--out <file.jsonl>]"); process.exit(2); }
// The same addresses on every chain the ERC-8004 team deployed to (erc-8004/erc-8004-contracts README).
const REGISTRIES = argv.includes("--testnet")
  ? { identity: "0x8004A818BFB912233c491871b3d84c89A494BD9e", reputation: "0x8004B663056A597Dffe9eCcC1965A193B7388713" }
  : { identity: "0x8004A169FB4a3325136EB29fA0ceB6D2e539a432", reputation: "0x8004BAa17C55a88189AE136b182e5fdA19dE9b63" };
const IDENTITY = opt("--identity", REGISTRIES.identity), REPUTATION = opt("--reputation", REGISTRIES.reputation);
const MULTICALL3 = "0xcA11bde05977b3631167028862bE2a173976CA11";
const OUT = opt("--out");

const abi = parseAbi([
  "function readAllFeedback(uint256 agentId, address[] clientAddresses, string tag1, string tag2, bool includeRevoked) view returns (address[] clients, uint64[] feedbackIndexes, int128[] values, uint8[] valueDecimals, string[] tag1s, string[] tag2s, bool[] revokedStatuses)",
]);
const client = createPublicClient({ transport: http(RPC, { retryCount: 6, retryDelay: 800, timeout: 40_000 }) });
const chainId = await client.getChainId();
const blockNumber = opt("--block") ? BigInt(opt("--block")) : await client.getBlockNumber();

const writeOut = (rows) => { if (OUT) fs.writeFileSync(OUT, rows.map((r) => JSON.stringify(r) + "\n").join("")); };

if (opt("--since")) {
  const since = Number(opt("--since"));
  const found = await entriesBetween(client, REPUTATION, since, Number(blockNumber));
  writeOut(found);
  const day = async (n) => new Date(1000 * Number((await client.getBlock({ blockNumber: BigInt(n) })).timestamp)).toISOString().slice(0, 10);
  console.log(`chain ${chainId}, blocks ${since} (${await day(since)}) to ${blockNumber} (${await day(blockNumber)}): ${found.length} new entries`);
  for (const e of found.slice(-20)) console.log(`  ${await day(e.block)}  agent ${e.agent}  ${printable(e.tag1) || "(none)"} / ${printable(e.tag2) || "(none)"}  by ${e.client}  ${e.tx}`);
  if (found.length > 20) console.log(`  and ${found.length - 20} earlier ones`);
  process.exit(0);
}

async function readBatch(ids) {
  const res = await client.multicall({ multicallAddress: MULTICALL3, allowFailure: false, blockNumber,
    contracts: ids.map((id) => ({ address: REPUTATION, abi, functionName: "readAllFeedback", args: [BigInt(id), [], "", "", true] })) });
  return ids.map((id, n) => {
    const [clients, indexes, values, decimals, tag1s, tag2s, revoked] = res[n];
    return { id, entries: clients.map((c, i) => ({ agent: id, client: c, index: Number(indexes[i]), value: String(values[i]),
      decimals: decimals[i], tag1: tag1s[i], tag2: tag2s[i], revoked: revoked[i] })) };
  });
}

const agents = await countAgents((id) => agentExists(client, IDENTITY, id, blockNumber));
console.log(`chain ${chainId}, block ${blockNumber}: ${agents} agents`);
const rows = [];
const { failed } = await fetchAll(Array.from({ length: agents }, (_, id) => id), readBatch,
  { batch: 25, onRecords: (records) => { for (const r of records) rows.push(...r.entries); } });
if (failed.length) {
  console.error(`INCOMPLETE: ${failed.length} agents could not be read (${failed.slice(0, 10).join(", ")}${failed.length > 10 ? ", ..." : ""})`);
  process.exit(1);
}
const s = summarizeFeedback(rows, agents);
writeOut(rows);

const pct = (x) => (100 * x).toFixed(2).padStart(6) + "%";
console.log(`${s.entries} entries about ${s.ratedAgents} agents, written by ${s.givers.length} addresses (${s.revoked} more were revoked)\n`);
console.log("Who wrote them");
let sum = 0;
for (const g of s.givers.slice(0, 12)) { sum += g.share; console.log(`  ${g.address} ${String(g.entries).padStart(7)} ${pct(g.share)}  on ${g.agents} agents  (running total ${pct(sum).trim()})`); }
if (s.givers.length > 12) console.log(`  and ${s.givers.length - 12} more`);
console.log("\nFirst tag (second tags)");
for (const t of s.tags.slice(0, 15)) console.log(`  ${String(t.entries).padStart(7)} ${pct(t.share)}  ${printable(t.tag) || "(none)"}  (${t.second.slice(0, 3).map((x) => printable(x) || "none").join(", ")}${t.second.length > 3 ? ` and ${t.second.length - 3} more` : ""})`);
if (s.tags.length > 15) console.log(`  and ${s.tags.length - 15} more`);
