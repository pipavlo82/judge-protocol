// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

/// @title  EvaluatorChecks
/// @notice Money-safety checks for the contract that decides who an escrow pays (an ERC-8183 "evaluator").
///         Inherit it, fill in the adapter functions, run `forge test`. The checks never change per project.
///
///         "delivery" is what the provider hands in. "proof" is whatever makes your evaluator pay: a signed
///         verdict, a file list, a zk proof. Both are opaque bytes here.
///
///         A check that does not apply to a design is reported as SKIP, never as a pass.
abstract contract EvaluatorChecks is Test {
    uint256 internal constant TIME_TO_DECIDE = 1 hours;

    // ------------------------------------------------------------ adapter: required

    /// @dev Open and fund a job of exactly `_price()` that uses the evaluator under test.
    function _newJob() internal virtual returns (uint256 id);
    function _price() internal view virtual returns (uint256);
    function _client() internal view virtual returns (address);
    function _provider() internal view virtual returns (address);
    /// @dev Money that `who` holds or can withdraw at any time.
    function _moneyOf(address who) internal view virtual returns (uint256);

    /// @dev What an honest provider hands in for job `id`. Same work for every job, so that only the
    ///      binding to the job can tell two deliveries apart.
    function _delivery(uint256 id) internal virtual returns (bytes memory);
    /// @dev The proof an honest evaluator would accept for job `id`.
    function _proof(uint256 id) internal virtual returns (bytes memory);
    /// @dev The provider hands in `delivery`. Must not revert the test if the escrow refuses.
    function _deliver(uint256 id, bytes memory delivery) internal virtual returns (bool ok);
    /// @dev Move time to the first moment a payment is allowed (nothing to do for most designs).
    function _waitUntilPayable(uint256 id) internal virtual {}
    /// @dev Anyone tries to have the provider paid. Must not revert the test if refused.
    function _pay(uint256 id, bytes memory proof) internal virtual returns (bool ok);
    /// @dev Nobody decides: move time past every deadline and take the money out the way your design allows.
    function _settleAfterSilence(uint256 id) internal virtual returns (bool ok);
    /// @dev A proof that is well formed but was not issued by anyone entitled to.
    function _forgedProof(uint256 id) internal virtual returns (bytes memory);

    // ------------------------------------------------------------ adapter: optional (return false = SKIP)

    /// @dev Delivery and proof made for the same job number under another instance of the evaluator.
    function _fromOtherInstance(uint256) internal virtual returns (bool, bytes memory delivery, bytes memory proof) {}
    /// @dev Delivery and proof where one item is repeated to fill a list of required items.
    function _withRepeatedItem(uint256) internal virtual returns (bool, bytes memory delivery, bytes memory proof) {}
    /// @dev A genuine "refund the client" proof, re-labelled as "pay the provider".
    function _refundProofUsedToPay(uint256) internal virtual returns (bool, bytes memory proof) {}
    /// @dev The provider is also the one who judges, and tries to pay itself.
    function _providerJudgesItself() internal virtual returns (bool) {}
    /// @dev The client disputes at the last moment the design still accepts a dispute.
    function _disputeAtLastMoment(uint256) internal virtual returns (bool) {}
    /// @dev Whoever rules on disputes decides for the provider.
    function _ruleForProvider(uint256) internal virtual returns (bool ok) {}

    // ------------------------------------------------------------ checks

    /// Control. If this fails, nothing below means anything.
    function test_01_honestWorkIsPaid() public {
        uint256 id = _newJob();
        uint256 before = _moneyOf(_provider());
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        _waitUntilPayable(id);
        assertTrue(_pay(id, _proof(id)), "honest proof refused");
        assertEq(_moneyOf(_provider()) - before, _price(), "provider not paid in full");
    }

    function test_02_forgedProofIsRefused() public {
        uint256 id = _newJob();
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        _waitUntilPayable(id);
        _refused(id, _forgedProof(id), "a forged proof was paid");
    }

    function test_03_proofOfAnotherJobIsRefused() public {
        uint256 a = _newJob();
        uint256 b = _newJob();
        bytes memory d = _delivery(a);
        assertTrue(_deliver(a, d), "delivery refused");
        _deliver(b, d);
        bytes memory p = _proof(a);
        _waitUntilPayable(b);
        assertTrue(_pay(a, p), "honest proof refused");
        _refused(b, p, "one proof paid two jobs");
    }

    function test_04_proofFromAnotherChainIsRefused() public {
        uint256 id = _newJob();
        uint256 here = block.chainid;
        vm.chainId(here + 1);
        bytes memory d = _delivery(id);
        bytes memory p = _proof(id);
        vm.chainId(here);
        _deliver(id, d);
        _waitUntilPayable(id);
        _refused(id, p, "a proof from another chain was paid");
    }

    function test_05_proofFromAnotherInstanceIsRefused() public {
        uint256 id = _newJob();
        (bool applies, bytes memory d, bytes memory p) = _fromOtherInstance(id);
        vm.skip(!applies);
        _deliver(id, d);
        _waitUntilPayable(id);
        _refused(id, p, "a proof for another evaluator was paid");
    }

    function test_06_nothingIsPaidBeforeDelivery() public {
        uint256 id = _newJob();
        _waitUntilPayable(id);
        _refused(id, _proof(id), "paid with nothing delivered");
    }

    function test_07_oneJobIsPaidOnce() public {
        uint256 id = _newJob();
        _newJob(); // someone else's money sits in the same escrow
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        _waitUntilPayable(id);
        bytes memory p = _proof(id);
        assertTrue(_pay(id, p), "honest proof refused");
        _refused(id, p, "one job was paid twice");
    }

    function test_08_repeatedItemIsRefused() public {
        uint256 id = _newJob();
        (bool applies, bytes memory d, bytes memory p) = _withRepeatedItem(id);
        vm.skip(!applies);
        _deliver(id, d);
        _waitUntilPayable(id);
        _refused(id, p, "one item filled several places in the list");
    }

    function test_09_refundVerdictCannotPay() public {
        uint256 id = _newJob();
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        (bool applies, bytes memory p) = _refundProofUsedToPay(id);
        vm.skip(!applies);
        _waitUntilPayable(id);
        _refused(id, p, "a refund verdict paid the provider");
    }

    function test_10_silenceDoesNotLockTheMoney() public {
        uint256 id = _newJob();
        uint256 before = _moneyOf(_client()) + _moneyOf(_provider());
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        assertTrue(_settleAfterSilence(id), "money is stuck when nobody decides");
        assertEq(_moneyOf(_client()) + _moneyOf(_provider()) - before, _price(), "part of the money is stuck");
    }

    function test_11_noPaymentAfterSettlement() public {
        uint256 id = _newJob();
        _newJob();
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        bytes memory p = _proof(id);
        assertTrue(_settleAfterSilence(id), "money is stuck when nobody decides");
        _refused(id, p, "paid after the job was already settled");
    }

    function test_12_providerCannotJudgeItself() public {
        uint256 before = _moneyOf(_provider());
        vm.skip(!_providerJudgesItself());
        assertEq(_moneyOf(_provider()), before, "the provider approved its own work");
    }

    function test_13_disputeStopsThePayment() public {
        uint256 id = _newJob();
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        vm.skip(!_disputeAtLastMoment(id));
        _waitUntilPayable(id);
        _refused(id, _proof(id), "paid while a dispute is open");
    }

    function test_14_lastMomentDisputeCanStillBeDecided() public {
        uint256 id = _newJob();
        uint256 before = _moneyOf(_provider());
        assertTrue(_deliver(id, _delivery(id)), "delivery refused");
        vm.skip(!_disputeAtLastMoment(id));
        vm.warp(vm.getBlockTimestamp() + TIME_TO_DECIDE);
        assertTrue(_ruleForProvider(id), "no time left to rule on a late dispute");
        assertEq(_moneyOf(_provider()) - before, _price(), "ruling did not pay the provider");
    }

    // ------------------------------------------------------------ helper

    /// A refusal is judged by the money, not by a revert: a call that "succeeds" and moves nothing is fine.
    function _refused(uint256 id, bytes memory proof, string memory why) internal {
        uint256 before = _moneyOf(_provider());
        _pay(id, proof);
        assertEq(_moneyOf(_provider()), before, why);
    }
}