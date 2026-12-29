// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./EvaluatorProfile.t.sol";

/// The same budget and provider share can hide a payment to a different treasury.
contract EvaluatorProfileExpectedCredits is EvaluatorProfileJudge {
    Credit[] private plan;

    function _setUpTarget() internal override returns (bool) {
        super._setUpTarget();
        escrow.setPlatformFee(200, makeAddr("platform"));
        plan.push(Credit(provider, 970_000));
        plan.push(Credit(escrow.platformTreasury(), 20_000));
        plan.push(Credit(_evaluator(), 10_000));
        return true;
    }

    function _expectedCredits(uint256) internal view override returns (Credit[] memory) {
        return plan;
    }

    function assertPaid(uint256 jobId) external view {
        _assertPaid(jobId, "not paid");
    }

    function test_credits_wrongTreasurySameTotal() public {
        address treasury = escrow.platformTreasury();
        uint256 jobId = _funded();
        escrow.setPlatformFee(200, stranger);
        plan[1].recipient = stranger; // Reading the policy again at completion would miss the change.
        _deliver(jobId);
        _yes(jobId);
        assertEq(usdc.balanceOf(provider), 970_000);
        assertEq(usdc.balanceOf(stranger), 20_000);
        vm.expectRevert(abi.encodeWithSelector(WrongRecipientBalance.selector, treasury, 20_000, 0));
        this.assertPaid(jobId);
    }

    function test_credits_oneUnitBetweenFees() public {
        uint256 jobId = _delivered();
        _yes(jobId);
        this.assertPaid(jobId);
        address treasury = escrow.platformTreasury();
        vm.prank(treasury);
        assertTrue(usdc.transfer(_evaluator(), 1));
        vm.expectRevert(abi.encodeWithSelector(WrongRecipientBalance.selector, treasury, 20_000, 19_999));
        this.assertPaid(jobId);
    }

    function test_credits_keepTheEscrowCheck() public {
        uint256 jobId = _delivered();
        _yes(jobId);
        this.assertPaid(jobId);
        usdc.mint(address(escrow), 1); // All declared recipients still have exactly the expected balances.
        vm.expectRevert();
        this.assertPaid(jobId);
    }

    function test_credits_onlyCountTheIncrease() public {
        usdc.mint(provider, 121);
        usdc.mint(escrow.platformTreasury(), 232);
        usdc.mint(_evaluator(), 343);
        test_control_aYesPaysTheProvider();
    }

    function test_credits_providerAlsoReceivesThePlatformFee() public {
        escrow.setPlatformFee(200, provider);
        plan[0].amount += plan[1].amount;
        plan[1] = plan[2];
        plan.pop();
        test_control_aYesPaysTheProvider();
    }

    function test_credits_duplicateRecipient() public {
        plan[1].recipient = provider;
        vm.expectRevert("combine credits to the same recipient");
        this.test_control_aYesPaysTheProvider();
    }

    function test_credits_missingProvider() public {
        plan[0].recipient = stranger;
        vm.expectRevert("incomplete credit plan");
        this.test_control_aYesPaysTheProvider();
    }

    function test_credits_oneUnitShort() public {
        plan[0].amount -= 1;
        vm.expectRevert("incomplete credit plan");
        this.test_control_aYesPaysTheProvider();
    }

    function test_credits_invalidRecipient() public {
        address[3] memory invalid = [address(0), client, address(escrow)];
        for (uint256 i; i < invalid.length; ++i) {
            plan[1].recipient = invalid[i];
            vm.expectRevert("invalid recipient");
            this.test_control_aYesPaysTheProvider();
        }
    }
}
