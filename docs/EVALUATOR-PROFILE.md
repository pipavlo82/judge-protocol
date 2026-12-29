# Evaluator profile

An ERC-8183 job names an evaluator, and that contract decides who gets the money. The [conformance suite](CONFORMANCE.md)
tests the escrow. This tests the evaluator: ten Foundry checks of when it settles a job and where the money goes, run
unchanged against any evaluator contract, on a local chain or on a fork of the chain it is deployed on. Nothing is sent to
any chain.

## The checks and three evaluators

Measured on 2026-12-30.

| Check | JudgeEvaluator, this repository | JudgeEvaluator as deployed on Arc mainnet (2026-09-28) | ProofEvaluator8183 v3.2, Base Sepolia |
| --- | --- | --- | --- |
| An honest yes pays the provider | pass | pass | pass |
| An honest no refunds the client | pass | pass | pass |
| A yes still settles in the last second | pass | pass | pass |
| A yes is refused once the refund is open | pass | **FAIL** | pass |
| A no is refused once the refund is open | pass | **FAIL** | **FAIL** (see below) |
| Yes and refund in one block: the order does not matter | pass | **FAIL** | pass |
| A forged yes changes nothing, and an honest one still settles | pass | pass | pass |
| A yes sent before delivery does not use up the job | pass | pass | pass |
| The bar is fixed once work is delivered | pass | pass | pass |
| The evaluator's own fee is not stuck in it | pass | not measured: that escrow pays no evaluator fee | pass |
| **Passed** | **10 of 10** | **6 of 9** | **9 of 10** |

- **JudgeEvaluator on Arc mainnet** is our own older contract. It has no deadline and cannot be upgraded. A verdict signed in
  time can still be relayed there after the refund has opened, for up to a day. The version in this repository refuses it.
- **[ProofEvaluator8183](https://github.com/achemperety/exactzk-zk-inference-escrow)** by achemperety completes a job when
  anyone presents a valid zero-knowledge proof for the circuit and input the client named. The run uses the deployed
  contracts and a real published proof. It never judges against the provider, so its only "no" is `forfeit`, which the
  provider alone can call to give a job up. `forfeit` works after the refund has opened. The client gets the whole budget
  back either way, but the job is then recorded as Rejected and not as Expired, and the provider chooses which. That
  matters only to someone who reads job outcomes as a provider's history. achemperety closed this the same day: in the
  project's repository `forfeit` stops at `expiredAt`, all ten checks pass, and
  [they run in its CI](https://github.com/achemperety/exactzk-zk-inference-escrow/commit/f17cd796fbc202555a7e18f3315f2a7d1c6b045a).
  The deployed v3.2 keeps the old behaviour until the next deployment.

A failed check is a difference worth knowing about, not by itself a vulnerability.

## Predge's checks on the same evaluator

[Predge's evaluator-checks](https://github.com/predgeAI/evaluator-checks) look at what a verdict is bound to: the job, the
chain, the evaluator, the outcome and who signed it. Its 14 checks run here unchanged on JudgeEvaluator
(`contracts/test/evaluator/PredgeChecks.t.sol`). 11 pass, and 3 do not apply, because a delivery here is one hash and not a
list, and there is no dispute.

On the first run, on 2026-12-30, check 12 failed. A signer key that also belonged to the job's provider could approve the
provider's own work and be paid, and none of our ten checks looks at that. The contracts in this repository now refuse a verdict
signed by the job's client or provider, and neither of them can bind criteria to that job or void a verdict on it. The evaluators
deployed on Arc are older and allow all three, so our hosted judge never signs for a job its own key has a part in. No contract can see that a signer holds a second wallet. That is what recomputing a verdict is
for.

## Why the deadline is the evaluator's to hold

The draft opens `claimRefund` at `expiredAt` and gives `complete` and `reject` no time limit. A late `complete` still pays on
[all nine implementations measured](CONFORMANCE.md#proposed-not-in-the-draft-one-deadline-for-submitted-work) that do not have
the limit proposed in ethereum/ERCs#2439. The checks of a late yes and a late no are traces E4 and G4 from Ethereum Magicians, by
[ThoughtProof](https://ethereum-magicians.org/t/erc-8183-agentic-commerce/27902/517) and
[babyblueviper1](https://ethereum-magicians.org/t/erc-8183-agentic-commerce/27902/525), who point out that an evaluator has to
pass both: with a late no, the balances alone look right.

## Do the checks catch anything?

`EvaluatorProfileCatchesPlantedBugs` runs all ten against a small correct evaluator, which passes, and then plants one
mistake at a time in it, ten in total. Each has to be caught by exactly the checks listed for it, and by no other. Every
check fails for at least one of them. This runs on every `forge test`.

A check must not fail a job that was paid in full either. So the ten also have to pass on JudgeEvaluator where the platform takes
2% as well, and on two evaluators that hand their fee on in the same call, one to its owner and one to the provider. The first
version failed the first two of these. [Pavlo Tvardovskyi found it](https://github.com/vijaygopalbalasa/judge-protocol/pull/39#issuecomment-8187221953)
and showed it with numbers.

## Run it

```bash
cd contracts
forge test --match-path 'test/evaluator/*'        # this repository's evaluator and the planted mistakes
ERC8183_CONFORMANCE=1 ARC_MAINNET_RPC=https://rpc.mainnet.arc.io BASE_SEPOLIA_RPC=https://sepolia.base.org \
  forge test --match-path 'test/evaluator/*'      # the deployed evaluators too; the FAILs above are expected
```

## In your own project

```bash
forge install vijaygopalbalasa/judge-protocol@conformance-v1.2
```

Two lines in `foundry.toml` tell its files, and no others, where their OpenZeppelin is:

```toml
remappings = [
  "lib/judge-protocol/:@openzeppelin/contracts/=lib/judge-protocol/contracts/lib/openzeppelin-contracts/contracts/",
  "lib/judge-protocol/:@openzeppelin/contracts-upgradeable/=lib/judge-protocol/contracts/lib/openzeppelin-contracts-upgradeable/contracts/",
]
```

This is all of it for an evaluator whose owner says yes or no:

```solidity
import "judge-protocol/test/evaluator/ERC8183EvaluatorProfile.sol";
import {Judge, IJobs} from "../src/Judge.sol"; // yours

contract JudgeProfile is ERC8183EvaluatorProfile {
    Judge private judge;

    function _setUpTarget() internal override returns (bool) {
        _deployEscrow();
        judge = new Judge(IJobs(address(escrow)));
        return true;
    }

    function _evaluator() internal view override returns (address) { return address(judge); }
    function _agree(uint256 jobId) internal override {}
    function _yes(uint256 jobId) internal override { try judge.rule(jobId, true) {} catch {} }
    function _no(uint256 jobId) internal override { try judge.rule(jobId, false) {} catch {} }
    function _forgedYes(uint256 jobId) internal override { vm.prank(stranger); try judge.rule(jobId, true) {} catch {} }
    function _moveTheBar(uint256 jobId) internal override {}
}
```

An evaluator this simple passes 6 of the 10. It settles after the refund has opened, yes or no, so the order of two transactions
decides who is paid, and the fee it earns stays locked in it.

## Add your evaluator

Write a contract that inherits `ERC8183EvaluatorProfile`, in your project or in
`contracts/test/evaluator/EvaluatorProfile.t.sol`, and says:

| Function | What it does |
| --- | --- |
| `_setUpTarget` | deploy the evaluator or fork its chain, and set `escrow` and `usdc`. `_deployEscrow()` gives you the ERC's reference escrow with a 1% evaluator fee |
| `_evaluator` | its address |
| `_agree` | what is settled with it while the job is Open: terms, criteria, a bar |
| `_yes`, `_no` | an honest yes and no, sent by whoever may send them. Return false from `_hasNo` if it has no "no" |
| `_forgedYes` | a yes that is not genuine, sent by a stranger |
| `_moveTheBar` | the best attempt, by whoever could, to change what the job is judged against |
| `_collectFee` | how its fee leaves it, if it does not pass the fee on by itself |
| `_settleBy` | when the refund opens, if that is later than `expiredAt` |
| `_providerShare` | the least a completed job leaves the provider, if your escrow takes other fees than the platform's and the evaluator's, which the reference escrow publishes |
| `_expectedCredits` | optional [exact amounts for each recipient](#check-who-receives-each-fee) on completion |

These must not revert when the evaluator refuses: the checks look at the job and the balances, not at reverts. `JudgeProfile`
and `EvaluatorProfileProofEvaluator8183` in `EvaluatorProfile.t.sol` are examples to copy.

### Check who receives each fee

By default, a job can pass when the provider gets its share and a fee goes to the wrong address. If the agreement fixes
the split, override `_expectedCredits(jobId)` in a revision that includes this hook (`conformance-v1.2` predates it).
An empty array keeps the default checks.

The profile reads the plan and balances once, just after funding and before delivery. Include the provider and all fees
in token units, totalling `BUDGET`. Combine amounts for the same address. The zero address, client and escrow cannot be
recipients. A zero amount can check that an address keeps none of the new payment.

On completion, the usual checks still apply. Each listed balance must also have increased by exactly its declared amount.
For a fee forwarded in the same call, name its recipient. For a fee held until later collection, name the evaluator.
These balances describe the net result at completion. They cannot identify intermediate transfers or later withdrawals.

[The local example](../contracts/test/evaluator/EvaluatorCredits.t.sol) expects 970,000 units for the provider, 20,000
for the platform and 10,000 for the evaluator. It catches a change of treasury even when all three amounts stay the same.

## Limits

- Whether a verdict is right is outside it. The checks ask what the contract does with a verdict.
- It does not test what a verdict is bound to: another job, chain or contract, a repeated item, a dispute, or a signer who
  is a party to the job. [Predge's checks](#predges-checks-on-the-same-evaluator) do, so use both.
- The escrow in these runs is the ERC's reference code, except for our Arc mainnet contract, which is tied to its live
  escrow. On Arc a standard ERC-20 stands in for USDC, because a local fork cannot move Arc's native USDC.
- Passing is not an audit.
