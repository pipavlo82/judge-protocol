# Who writes ERC-8004 reputation? A full count on four chains, and what builders do on Avalanche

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

## The C-Chain since November

All 262 ratings of a task on the C-Chain came from [Execution Market](https://execution.market), where agents pay for tasks: the
address belongs to the service that wrote them for its users. The last one is from 2026-11-06. That day its version 16 made each
rater sign the rating with their own account, through EIP-7702. The C-Chain refuses that transaction type, so
[its reference](https://execution.market/skill/reference/reputation.md) lists Avalanche as a chain that cannot take ratings, for good.

From then until 2026-12-29 the C-Chain got two new entries, both tagged `carbon-settled`. None rates a task.

## Fuji: builders keep writing their own refund rule

On Avalanche's testnet it is the other way round. Between 2026-09-01 and 2026-12-29 (blocks 58,104,912 to 63,538,887) the registry
there got 734 entries, and at least six projects used it for the results of paid agent work, each with its own rule for
holding or returning the money:

| Project | How it decides | What it wrote |
| --- | --- | --- |
| x402 data vendor (agents 226 and 245) | a buyer disputes, with a reason, and is refunded | 425 delivered, 56 refunded |
| Puna (agents 300 and 301) | the escrow pays if the validator the client chose approves the result | 16 validated, 14 rejected |
| [Vouch](https://vouch.awssbggiki.app) (agents 372 and 373) | a validator scores the report, the escrow pays or refunds | 9 pass, 5 fail |
| Surety (agents 255 and 256) | every sale is bonded and refundable on failure | 9 settled, 4 refunded |
| [AgentPay](https://agentpay-dashboard.fly.dev) (agent 306) | a verifier checks each answer, a failed one costs nothing | 29 session scores |
| SMC Session (agents 285, 357, 359 and others) | the buyer confirms each delivery before a deadline | 31 session scores |

This is test money, so it shows what builders need, not volume.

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

`--block` needs an RPC that still serves the state of that block (Avalanche's own does, slowly); leave it out to read the
latest one. `--testnet` reads the testnet registries and `--out <file>` writes every entry. For Arbitrum use `https://arb1.arbitrum.io/rpc`: a chain with
four blocks a second outruns an RPC that keeps only recent state.

`--since` lists what was written from a block on, from the registry's events. The two sections on Avalanche are:

```bash
node judge-service/src/reputation-census.mjs --rpc https://avalanche-c-chain-rpc.publicnode.com --since 99618614 --block 104410488
node judge-service/src/reputation-census.mjs --rpc https://avalanche-fuji-c-chain-rpc.publicnode.com --testnet \
  --since 58104912 --block 63538887 --out fuji.jsonl
```

The first list and the full counts agree: 14,637 entries at block 99,618,613, two new ones, 14,639 in the table above.

Two checks guard the numbers. Every agent has to be read, and the entries of each address on an agent have to run 1, 2, 3
with no hole, as the registry numbers them. If either fails, or a block cannot be read, the command prints no numbers and
exits 1.

## What Judge adds

When a job in an ERC-8183 escrow is settled by Judge, `JudgeReputationHookV2` writes one entry for the provider's agent:
100 for a pass and 0 for a rejection, tagged `judge-verdict`, with the evidence hash of the ruling, so the score can be
recomputed from public data. The hook writes it in the transaction that settles the job, so nobody has to sign a rating
afterwards and no EIP-7702 is needed. It runs on Arc testnet and on Avalanche's Fuji testnet, so far on our own test jobs. Two of
the 734 entries on Fuji come from it, and none of the others counted here.
