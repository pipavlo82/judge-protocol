# Check any ERC-8183 escrow

ERC-8183 is a draft standard for escrow between agents: a client locks the money, a provider delivers, an evaluator decides
who is paid. Its Specification section has 29 rules that an escrow SHALL follow. This runs them as tests against an escrow
that is already deployed. You give its address and nothing else about it.

Every test runs on a local fork of the chain. Nothing is sent to any chain, and no key is needed.

## One command

You need [Node](https://nodejs.org) 18 or later and [Foundry](https://getfoundry.sh) 1.5 or later. CI runs it with 1.5.1,
1.7.1, 1.10.1 and the newest one.

```bash
git clone --depth 1 https://github.com/vijaygopalbalasa/judge-protocol
node judge-protocol/conformance/check.mjs \
  --escrow 0x0747EEf0706327138c69792bF28Cd525089e4583 --rpc https://rpc.testnet.arc.io
```

That address is Circle's escrow on Arc testnet. The answer comes in 10 to 20 seconds:

```text
25 of 29 SHALL rules followed, 1 of 1 recommended

  FAIL  setBudget may be called by the client
        setBudget by the client reverts
        test_setBudget_theClientMaySetIt
  FAIL  fund reverts if the budget is zero
        a zero-budget job was funded
        test_fund_revertsWhenTheBudgetIsZero
  ...
```

A rule that is not followed is a difference from the draft, not by itself a vulnerability. Some are choices, one can move
money: [what each difference means](../docs/CONFORMANCE.md#what-each-difference-means).

| Option | What it does |
| --- | --- |
| `--accept a,b` | Rules your escrow leaves out on purpose, by test name. Any other rule that is not followed still fails the run. |
| `--token 0x...` | The token it pays in. Needed only if the escrow does not say, or knows more than one. |
| `--block N` | Measure at this block instead of the newest one. |
| `--hooks` | Also run 19 tests of the draft's [optional hooks](../docs/CONFORMANCE.md#hooks-optional-in-the-draft), for an escrow that has them. They never count towards the 29. |
| `--proposed` | Also run nine tests of [a deadline for submitted work](../docs/CONFORMANCE.md#proposed-not-in-the-draft-one-deadline-for-submitted-work). The draft does not have that rule, so they never count towards the 29. |
| `--json` | Print the result as JSON. |

| Exit code | Meaning |
| --- | --- |
| 0 | Every rule is followed or accepted. |
| 1 | A rule is not followed. |
| 2 | The escrow, or one of the rules, could not be measured. |

## In GitHub Actions

```yaml
name: ERC-8183
on: [push, workflow_dispatch]
permissions:
  contents: read
jobs:
  conformance:
    runs-on: ubuntu-latest
    steps:
      - uses: vijaygopalbalasa/judge-protocol/conformance@conformance-v1.3
        with:
          escrow: "0x0747EEf0706327138c69792bF28Cd525089e4583" # in quotes, or YAML reads it as a number
          rpc-url: https://rpc.testnet.arc.io # if yours has a key in it: ${{ secrets.RPC_URL }}
          accept: >-
            test_setBudget_theClientMaySetIt
            test_fund_revertsWhenTheBudgetIsZero
            test_fund_revertsWhenTheBudgetIsNotTheExpectedOne
            test_submit_revertsUnlessFunded
          # hooks: "true" # also check the draft's optional hooks
```

The run's page shows every rule in a table. With the known differences on the accepted list, the job goes red when
something changes, for example after an upgrade. Later steps can read `measured`, `passed`, `of`, `failed` and
`unmeasured`.

To check an escrow before it is deployed, start `anvil` in the same job, deploy to it, and give
`rpc-url: http://127.0.0.1:8545`. If you deploy with `forge script`, add `--slow`: a script that sends many transactions at once
can lose one in anvil on a busy machine, and then waits for it forever. This repository does both: [conformance.yml](../.github/workflows/conformance.yml) checks
five live escrows, and the conformance job in [ci.yml](../.github/workflows/ci.yml) one on anvil.

## In your own Foundry project

Three files are enough. They need only forge-std.

```bash
mkdir -p test/erc8183
for f in ERC8183Conformance ERC8183Hooks AnyEscrow; do
  curl -fsSL -o test/erc8183/$f.sol \
    https://raw.githubusercontent.com/vijaygopalbalasa/judge-protocol/conformance-v1.3/contracts/test/conformance/$f.sol
done
```

```solidity
// test/Conformance.t.sol
import "./erc8183/AnyEscrow.sol";
import {Escrow} from "../src/Escrow.sol"; // yours

contract EscrowConformance is AnyEscrow {
    Escrow private escrow;

    function _setUpTarget() internal override returns (bool) {
        address token = address(new PlainToken()); // an ERC-20 that comes with AnyEscrow.sol
        escrow = new Escrow(token);
        _learn(token);
        return true;
    }

    function _escrow() internal view override returns (address) {
        return address(escrow);
    }
}
```

`forge test` then runs one test for each rule. If your escrow has hooks, `ERC8183_HOOKS=1 forge test` checks them too. (Foundry
1.7.0 and 1.7.1 show some tests that do not apply as failed, with `FOUNDRY::SKIP` in front of the reason. Later versions do not.) To
leave rules out on purpose, name them in `foundry.toml`, where a reviewer sees them:

```toml
no_match_test = "test_setBudget_theClientMaySetIt|test_fund_revertsWhenTheBudgetIsNotTheExpectedOne"
```

With `forge install vijaygopalbalasa/judge-protocol@conformance-v1.3` the import is
`judge-protocol/test/conformance/AnyEscrow.sol`. That brings the whole repository and its submodules, about 50 MB. You need it
for the [evaluator checks](../docs/EVALUATOR-PROFILE.md#in-your-own-project), which test the contract that a job names as its
evaluator.

## How it finds out how your escrow is called

The draft names each call and what goes into it, but fixes no ABI. So escrows differ: with or without `optParams` or
`expectedBudget`, one token for all jobs or one per job, reasons as `bytes32` or `string`, another `Job` struct.

Before the first test this plays one ordinary job. It tries the known forms of each call, keeps the first one after which the
job is in the state the draft names, and finds the fields of `getJob` by their values. Then all of that is undone.

**A wrong guess must never look like a broken rule.** If one step of that ordinary job has no form that works, the result is
"not measured", with the step and what the escrow answered. Usual reasons:

- the escrow is paused, or takes only evaluators, tokens or hooks it knows
- it is paid in the chain's native coin
- it has other names for the calls, or numbers its states another way

Such an escrow can still run the same tests, with a target written for it:
[Add an implementation](../docs/CONFORMANCE.md#add-an-implementation).

**Nor may a failing RPC.** Foundry, most of all 1.8 to 1.10, can take a read of the chain that got no answer for a call that
reverts. A test that expects a revert may then pass without having checked anything. So Foundry gets the chain through this command, which passes every request on
and ends the run as "not measured" at the first read without an answer. Foundry never sees your RPC address, or a key in it.

**And no contract can talk its way out of a rule.** A rule counts as "does not apply" only for one of the suite's own reasons. If
the escrow or its token refuses an answer that a test needs, that rule is "not measured", and the run does not pass.

## How far to trust it

- For the nine implementations in [the matrix](../docs/CONFORMANCE.md#the-matrix) that have a target written by hand, the
  address alone gives the same results on the draft's rules. Five of them are checked on every push
  ([check.test.mjs](test/check.test.mjs)), the four live ones were on 2026-12-29. The tenth, BNB Chain's, is measured from its
  address only.
- The tests are held to an escrow written from the Specification section alone, and to 34 planted mistakes, each of which has to
  make a test fail. The hook tests have an escrow and 54 mistakes of their own: [the conformance suite](../docs/CONFORMANCE.md).
- On Arc a standard ERC-20 stands in for USDC, because a local fork cannot move Arc's native USDC. The escrow is the deployed
  code on real chain state.
- It checks the state machine, the money it moves and, if you ask for it, hooks. Other fees and admin powers are outside it.
  Passing is not an audit.
