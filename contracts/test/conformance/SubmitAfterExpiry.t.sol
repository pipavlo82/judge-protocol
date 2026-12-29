// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../../src/mocks/MockUSDC.sol";
import "./helpers/SpecEscrow.sol";

/// @notice Why submit needs a time limit once verdicts have one. The first version of ethereum/ERCs#2439 (01307a18) ended the
///         verdict on submitted work at settleBy, which is expiredAt or a later time, and gave submit no limit; it has one
///         since d8bbfe7. A Funded job can be refunded from expiredAt on. So with a later settleBy both submit and claimRefund work at expiredAt, and the one
///         that lands first decides who gets the money. The escrow under test follows that text, settleBy one hour later.
contract SubmitAfterExpiryTest is Test {
    uint256 internal constant BUDGET = 5e6;

    MockUSDC internal usdc = new MockUSDC();
    address internal client = makeAddr("submit-after-expiry-client");
    address internal provider = makeAddr("submit-after-expiry-provider");
    address internal evaluator = makeAddr("submit-after-expiry-evaluator");

    SpecEscrowLaterSettleBy internal escrow;
    uint256 internal jobId;
    uint256 internal expiredAt;

    function _fundedJob(bool limitSubmit) internal {
        escrow = new SpecEscrowLaterSettleBy(IERC20(address(usdc)), limitSubmit);
        expiredAt = block.timestamp + 1 days;
        usdc.mint(client, BUDGET);
        vm.startPrank(client);
        usdc.approve(address(escrow), BUDGET);
        jobId = escrow.createJob(provider, evaluator, expiredAt, "submit after expiry", address(0));
        escrow.setBudget(jobId, BUDGET, "");
        escrow.fund(jobId, BUDGET, "");
        vm.stopPrank();
    }

    function _submit() internal returns (bool ok) {
        vm.prank(provider);
        try escrow.submit(jobId, keccak256("work"), "") { ok = true; } catch {}
    }

    function _complete() internal returns (bool ok) {
        vm.prank(evaluator);
        try escrow.complete(jobId, keccak256("good"), "") { ok = true; } catch {}
    }

    function _reject() internal returns (bool ok) {
        vm.prank(evaluator);
        try escrow.reject(jobId, keccak256("bad"), "") { ok = true; } catch {}
    }

    function _claimRefund() internal returns (bool ok) {
        vm.prank(client);
        try escrow.claimRefund(jobId) { ok = true; } catch {}
    }

    /// submit and claimRefund in one block at expiredAt, in the given order, from the same state; the evaluator then
    /// accepts the work if it still can.
    function _atExpiredAt(bool submitFirst) internal returns (uint256 toProvider, uint256 toClient) {
        uint256 start = vm.snapshotState();
        vm.warp(expiredAt);
        if (submitFirst) {
            _submit();
            _claimRefund();
        } else {
            _claimRefund();
            _submit();
        }
        _complete();
        (toProvider, toClient) = (usdc.balanceOf(provider), usdc.balanceOf(client));
        vm.revertToState(start);
    }

    /// The escrow does follow the text: one party can settle submitted work at any moment, never two.
    function test_submittedWork_belongsToTheEvaluatorUntilSettleBy_andToTheRefundFromThen() public {
        _fundedJob(false);
        assertTrue(_submit(), "submit in time");
        uint256 settleBy = escrow.settleBy(jobId);
        assertEq(settleBy, expiredAt + 1 hours);
        uint256 start = vm.snapshotState();

        vm.warp(settleBy - 1);
        assertFalse(_claimRefund(), "refunded while the evaluator could still decide");
        assertTrue(_complete(), "complete one second before settleBy");

        vm.revertToState(start);
        vm.warp(settleBy);
        assertFalse(_complete(), "completed at settleBy");
        assertFalse(_reject(), "rejected at settleBy");
        assertTrue(_claimRefund(), "claimRefund at settleBy");
    }

    function test_withNoLimitOnSubmit_theOrderAtExpiredAtDecidesWhoIsPaid() public {
        _fundedJob(false);
        (uint256 provider1, uint256 client1) = _atExpiredAt(true);
        (uint256 provider2, uint256 client2) = _atExpiredAt(false);
        assertEq(provider1, BUDGET, "submit first: the provider is paid");
        assertEq(client1, 0);
        assertEq(provider2, 0);
        assertEq(client2, BUDGET, "claimRefund first: the client has the money back");
    }

    function test_withSubmitClosedFromExpiredAt_theClientIsRefundedInEitherOrder() public {
        _fundedJob(true);
        (uint256 provider1, uint256 client1) = _atExpiredAt(true);
        (uint256 provider2, uint256 client2) = _atExpiredAt(false);
        assertEq(provider1, 0, "submit first: work was accepted although the refund was open");
        assertEq(client1, BUDGET);
        assertEq(provider2, 0);
        assertEq(client2, BUDGET);
    }
}
