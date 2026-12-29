# Running Judge on another EVM chain

Judge runs on Arc. On a chain with no ERC-8183 escrow, `contracts/script/DeployKit.s.sol` puts up the whole
stack in one script:

1. a payment token: an existing one (`KIT_TOKEN`), or `TestDollar`, a no-value test token named
   "Judge Test Dollar (no value)" that anyone can mint;
2. the ERC-8183 escrow Judge serves on Arc (`contracts/vendor/erc8183-escrow`, ArcBounty's MIT copy of the code
   Circle runs on Arc testnet), behind an ERC1967 proxy, fees 0;
3. `JudgeEvaluator`, the same source for every chain;
4. `JudgeReputationHookV2`, if the chain has the ERC-8004 registries, whitelisted on the escrow. It records each
   verdict as ERC-8004 feedback for the provider's agent.

The wallet that broadcasts becomes the escrow's admin (upgrades, fees, hook whitelist). That is fine for a demo;
hand it to a multisig for anything more.

## Escrows built from the ERC-8183 authors' repository

The ERC-8183 authors keep their working code in [erc-8183/base-contracts](https://github.com/erc-8183/base-contracts).
At commit `142e669` its `getJob` returns a 13-field Job (per-job token, ERC-8004 agent id, claim settlement, payout
receiver) instead of the 9-field one on eips.ethereum.org, so `JudgeEvaluator` cannot read its jobs.
`contracts/src/JudgeEvaluatorBaseLayout.sol` is the same contract with the job read changed. That layout also says when
the work was submitted, so it refuses a verdict signed before that, and its escrow opens the refund of submitted work
an hour after `expiredAt` (`EVALUATION_GRACE_PERIOD`), so its settlement deadline is that later time. Any other escrow that
gives its evaluator longer than `expiredAt` can say so in `settleBy(jobId)`, the view proposed in ethereum/ERCs#2439: both
contracts ask for it.
`judge-service/test/evaluator-layouts.test.js` checks that the two files differ nowhere else, and
`contracts/test/JudgeEvaluatorBaseLayout.t.sol` runs Judge end to end on that code (pass pays the provider, fail
refunds the client, wrong evaluator and late criteria are refused). It is not deployed anywhere yet, and the judge
service still reads the published layout: deploy this contract and teach the service the new `getJob` when an escrow on
that code goes live.

Both files are newer than the contracts on Arc, which were built from earlier commits (`f6148e2` on mainnet) and cannot
be upgraded. Their exact sources are on Sourcify.

## Deploy

```bash
cd contracts
export KIT_CHAIN_ID=<chain id> KIT_OWNER=<broadcasting wallet> KIT_GUARDIAN=<pause key> KIT_SIGNER=<verdict key>
forge script script/DeployKit.s.sol --rpc-url $RPC                                       # simulate
forge script script/DeployKit.s.sol --rpc-url $RPC --broadcast --private-key $DEPLOYER_KEY
```

Optional: `KIT_TOKEN` (use this token instead of TestDollar), `KIT_ESCROW` (use an existing escrow with Circle's
Job layout; the script checks it), `KIT_IDENTITY` and `KIT_REPUTATION` (ERC-8004 registries; by default the
canonical addresses are used when they have code on the chain). The script refuses the wrong chain, a guardian
equal to the signer, and addresses without code, and it reads every role back after deploying.

## Run the judge against it

The judge service is configured by environment (the RPC variable keeps its old name):

```bash
cd judge-service
export ARC_RPC_URL=$RPC CHAIN_ID=<chain id> ACP_ADDRESS=<escrow> JUDGE_ADDRESS=<JudgeEvaluator>
export JUDGE_SIGNER_KEY=<verdict key> JUDGE_RELAYER_KEY=<a funded key>
npm start
```

One judged job end to end, with the hook attached (`CLIENT_KEY` holds the token, both keys hold gas):

```bash
E2E_TOKEN=<token> E2E_HOOK=<JudgeReputationHookV2> CLIENT_KEY=... PROVIDER_KEY=... node src/e2e.js --judge-now
```

That runs a small text job. `E2E_JOB=<file>` runs one of your own: a title, the criteria, a delivery that passes and one
that fails (`--reject` hands in the failing one). It is checked with the judge's own checks before anything is sent.
[The job we ran on Avalanche](../judge-service/evidence/avalanche-fuji/job.json) is an example.

## Reputation

A provider links its wallet to its ERC-8004 agent once; it must own or operate the agent, or be its verified
wallet:

```bash
cast send <JudgeReputationHookV2> "linkAgent(uint256)" <agentId> --private-key $PROVIDER_KEY
```

A job counts for the agent if it is funded while the wallet is linked, names the JudgeEvaluator as evaluator, has
a budget and the hook attached, and its client is not the provider. Its verdict is then counted whatever happens to the link
later, and written to the ReputationRegistry: value 100 for PASS and 0 for REJECT, tag1 `judge-verdict`, tag2 `pass`
or `reject`, and the verdict's evidence hash as the feedback hash. A job with no budget never
counts, even when funded. The average over this hook's feedback is the agent's pass rate:

```bash
cast call <ReputationRegistry> "getSummary(uint256,address[],string,string)(uint64,int128,uint8)" \
  <agentId> "[<JudgeReputationHookV2>]" judge-verdict ""
```

The hook also keeps its own count, `tally(agentId)` (passes, rejects, and how many the registry did not take). The
registry refuses feedback from an operator of the agent, so an owner who approves the hook can keep a verdict out of
the registry, but not out of the tally. Only the judge's own verdicts are counted: a client cancelling an open job,
or grading its own job, writes nothing. A registry failure never blocks a payout. A verdict shows the delivery met
the client's criteria, not that the criteria were demanding, so weigh this feedback by who the clients were.

## Avalanche

Live on Fuji, Avalanche's testnet, since 2026-12-29, built from commit `64d53a1`. Not on the C-Chain yet.

| On Fuji (43113) | Address |
|---|---|
| ERC-8183 escrow (proxy, pays in Circle's test USDC) | [`0xD4621F85f22D4Bc9e5bb675fE654a244097eC41D`](https://testnet.snowtrace.io/address/0xD4621F85f22D4Bc9e5bb675fE654a244097eC41D) |
| JudgeEvaluator | [`0xE1898129e732fB50Fb33EA9fB0eCe479538D4138`](https://testnet.snowtrace.io/address/0xE1898129e732fB50Fb33EA9fB0eCe479538D4138) |
| JudgeReputationHookV2 | [`0x48c3a1812F2dFc762a80dbD5c65e9C7B0BB25ae4`](https://testnet.snowtrace.io/address/0x48c3a1812F2dFc762a80dbD5c65e9C7B0BB25ae4) |

Their source is verified on Sourcify ([exact match](https://repo.sourcify.dev/43113/0xE1898129e732fB50Fb33EA9fB0eCe479538D4138)), and the receipts of the
deployment are in `contracts/broadcast/DeployKit.s.sol/43113`. The [conformance command](../conformance/README.md) gives
the escrow 25 of 29, with the same four differences as the draft's reference code.

Two jobs have run on it, both our own, for 5 test USDC each. The work was to count who writes ERC-8004 reputation on the
C-Chain and to deliver the count as JSON in a fixed shape:

- Job 1 met every rule, and the [ruling paid the provider](https://testnet.snowtrace.io/tx/0x80cbb732ed8be14d1ca573dda34145eb34fd6ac84c270e87ef20750f4df4d879).
- Job 2 named the same address twice, left out one number and wrote another as text. The
  [ruling refunded the client](https://testnet.snowtrace.io/tx/0xdbf6f0f6f3d295edeb3288a68ad0700f4e2d9be9a09790dcfd631f93a5324755).

The hook wrote both to the provider agent's ERC-8004 record (agent 378: two entries, average 50). Recompute either ruling
from public data, in your browser at https://judge-protocol-verifier.vercel.app/?network=avalanche-fuji or here:

```bash
node judge-service/src/verify.js 1 --network avalanche-fuji
```

No hosted judge watches Avalanche yet, so nobody can ask for a ruling there from outside, and nobody but us has used it.

`contracts/test/AvalancheFork.t.sol` runs the same script on a fork of the C-Chain or Fuji, with Circle's native USDC and
the ERC-8004 registries both networks already have. A pass pays the provider, a reject refunds the client, and both are
written to the provider agent's ERC-8004 reputation. A verdict that arrives at the job's deadline is refused, and so is one
signed for another chain.

```bash
cd contracts
AVALANCHE_RPC=https://api.avax.network/ext/bc/C/rpc forge test --match-contract AvalancheFork         # C-Chain
AVALANCHE_RPC=https://api.avax-test.network/ext/bc/C/rpc forge test --match-contract AvalancheFork    # Fuji
```

| | C-Chain (43114) | Fuji (43113) |
|---|---|---|
| USDC (`KIT_TOKEN`) | `0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E` | `0x5425890298aed601595a70AB815c96711a31Bc65` |
| RPC for the judge and `verify.js` | `https://avalanche-c-chain-rpc.publicnode.com` | `https://avalanche-fuji-c-chain-rpc.publicnode.com` |

Use an RPC that allows log searches of 5,000 blocks, like the two above. Avalanche's own public endpoints stop at 100
(checked 2026-12-29), so `verify.js` cannot read the provider's submission there and ends INCOMPLETE.

Deploying the escrow, the evaluator and the hook on Fuji used 6.3 million gas.

## Rehearse first

Rehearse on a local fork before spending real gas: `anvil --fork-url $RPC`, then the same commands against
`http://127.0.0.1:8545` with fresh keys funded through `anvil_setBalance`. Do not use anvil's default accounts on
a fork of a public testnet: their keys are public, and those addresses carry EIP-7702 delegations on Monad
testnet, Arbitrum Sepolia, Base Sepolia and Celo Sepolia (checked 2026-09-30); on Monad testnet that code forwards
whatever it receives, so an agent NFT minted to one of them fails. Delete the run files a rehearsal leaves in
`contracts/broadcast/DeployKit.s.sol` so fork receipts are never committed.
