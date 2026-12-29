// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./AnyEscrow.t.sol";
import "./helpers/SettleByEscrows.sol";

/// @notice AnyEscrow on an escrow with the proposed deadline: it passes the draft's tests and the proposed ones. The ninth of
///         those is checked here too, from the address alone. An escrow where the refund of submitted work opens at expiredAt
///         needs no settleBy(uint256), one where it opens later does, and an answer that is there has to be right.
contract AnyEscrowSpecSettleBy is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new SpecEscrowSettleBy(IERC20(usdc), makeAddr("treasury"), 0));
    }

    function _proposedEnabled() internal pure override returns (bool) {
        return true;
    }

    /// What the test says about this escrow. Nothing, if it passes.
    function _saysAbout(address escrow) private returns (string memory) {
        deployed = escrow;
        _learn(address(0));
        (bool ok, bytes memory ret) = address(this).call(abi.encodeCall(this.test_proposed_settleBy_saysWhenTheRefundOpensIfLater, ()));
        if (ok) return "";
        bytes memory message = new bytes(ret.length - 4); // behind the selector of the error a failed assertion reverts with
        for (uint256 i = 0; i < message.length; i++) message[i] = ret[i + 4];
        return abi.decode(message, (string));
    }

    function _usdc() private returns (IERC20) {
        return IERC20(address(new MockUSDC()));
    }

    function test_view_isOptionalWhereTheRefundOpensAtExpiredAt() public {
        assertEq(_saysAbout(address(new SpecEscrowSettleBy(_usdc(), address(0), 0))), "");
        assertEq(_saysAbout(address(new AtExpiryAndSaysSo(_usdc(), 0))), "");
    }

    function test_view_mayNotNameAnotherTimeThere() public {
        assertEq(_saysAbout(address(new AtExpiryAndSaysSo(_usdc(), 1))), "settleBy(jobId) is not when the refund opens");
    }

    function test_view_isEnoughWhereTheRefundOpensLater() public {
        assertEq(_saysAbout(address(new LaterAndSaysSo(_usdc()))), "");
    }

    function test_view_isMissedWhereTheRefundOpensLater() public {
        assertEq(_saysAbout(address(new LaterAndSilent(_usdc()))), "the refund opens later than expiredAt, and no settleBy(jobId) says when");
    }

    function test_view_mayNotSayExpiredAtWhereTheRefundOpensLater() public {
        assertEq(_saysAbout(address(new LaterAndSaysExpiredAt(_usdc()))), "settleBy(jobId) is not when the refund opens");
    }

    function test_view_mayNotChangeAfterTheJobIsCreated() public {
        assertEq(_saysAbout(address(new LaterAndChangesItsMind(_usdc()))), "settleBy(jobId) changed after the job was created");
    }
}
