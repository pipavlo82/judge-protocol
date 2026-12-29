# Who writes ERC-8004 reputation? A full count on four chains

ERC-8004 lets anyone leave feedback about a registered agent, except the agent's own owner and operators. A score is
therefore worth as much as whoever wrote it. This counts every entry in the official ReputationRegistry
(`0x8004BAa17C55a88189AE136b182e5fdA19dE9b63`, the same address on every chain) for every registered agent, and asks who
wrote them. Not a sample. Read on 2026-12-29.

| | Avalanche C-Chain | Gnosis | Arbitrum One | Polygon |
| --- | --- | --- | --- | --- |
| Block | 104,336,814 | 50,029,745 | 537,623,954 | 99,866,706 |
| Registered agents | 1,866 | 4,255 | 1,737 | 760 |
| Agents with at least one entry | 1,782 | 2,081 | 109 | 173 |
| Entries | 14,639 | 4,341 | 1,080 | 642 |
| Addresses that wrote them | 12 | 1 | 36 | 42 |
| Share of the largest | 63.0% | 100% | 36.9% | 47.7% |
| Tagged `trust` or `liveness` | 97.0% | 100% | 1.4% | 25.1% |
| Ratings of a task (`agent_rating:`, `worker_rating:` and similar) | 1.8% | 0% | 88.7% | 67.9% |

## Findings

- **On Avalanche and Gnosis almost all reputation is bulk screening.** The entries are tagged `trust` / `oracle-screening`
  and `liveness` / `liveness-check`. On Gnosis one address wrote all of them. On Avalanche the same address wrote 63.0%,
  and the three largest wrote 95.0%.
- **On Arbitrum and Polygon most entries rate a task**, but they cover few agents: 24 on Arbitrum and 19 on Polygon.
- **Ratings of a task on Avalanche:** 262 entries on 17 agents, all written by one address.

An agent with a long feedback list on Avalanche or Gnosis has mostly been screened and checked for being online, not rated
for a task. The registry's `getSummary` makes a reader name the addresses they trust before it answers. This count shows
how short the list to choose from is.

## Definitions

- registered agents: ids that exist in the IdentityRegistry, found by bisection, since ids are given out in order from 0
- entry: one feedback item that has not been revoked (Arbitrum has one more that was)
- wrote it: the address the registry stored as the client. That is an address, not a person or a company: one service may
  write for many customers, and one operator may use several addresses

## Reproduce it

It needs no keys and only reads.

```bash
git clone https://github.com/vijaygopalbalasa/judge-protocol && cd judge-protocol
npm ci --prefix judge-service
node judge-service/src/reputation-census.mjs --rpc https://avalanche-c-chain-rpc.publicnode.com --block 104336814
```

`--block` needs an RPC that still serves the state of that block; leave it out to read the latest one. `--testnet` reads the
testnet registries and `--out <file>` writes every entry. For Arbitrum use `https://arb1.arbitrum.io/rpc`: a chain with
four blocks a second outruns an RPC that keeps only recent state.

Two checks guard the numbers. Every agent has to be read, and the entries of each address on an agent have to run 1, 2, 3
with no hole, as the registry numbers them. If either fails, the command prints no numbers and exits 1.

## What Judge adds

When a job in an ERC-8183 escrow is settled by Judge, `JudgeReputationHookV2` writes one entry for the provider's agent:
100 for a pass and 0 for a rejection, tagged `judge-verdict`, with the evidence hash of the ruling, so the score can be
recomputed from public data. It runs on Arc testnet and on Avalanche's Fuji testnet, so far on our own test jobs. None of the
entries counted here come from it.
