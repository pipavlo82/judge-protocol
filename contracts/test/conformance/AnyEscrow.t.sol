// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "./AnyEscrow.sol";
import "./reference/AgenticCommercePR2144.sol";
import "./helpers/OddEscrows.sol";
import "./helpers/HookedEscrow.sol";
import "../../src/mocks/MockUSDC.sol";

/// @notice AnyEscrow starts from an address and works out the rest. These run on every `forge test`, on escrows whose
///         results are known from the hand-written targets: an escrow that follows every rule has to pass every test
///         here too, however its calls look.
abstract contract AnyEscrowOnALocalOne is AnyEscrow {
    address internal deployed;

    function _deploy(address usdc) internal virtual returns (address);

    function _setUpTarget() internal override returns (bool) {
        deployed = _deploy(address(new MockUSDC()));
        _learn(address(0));
        return true;
    }

    function _escrow() internal view override returns (address) {
        return deployed;
    }
}

/// @notice Written from the Specification section: fund with expectedBudget.
contract AnyEscrowSpec is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal virtual override returns (address) {
        return address(new SpecEscrow(IERC20(usdc), makeAddr("treasury"), 0));
    }

    function test_learned_theFormsAndTheFields() public view {
        assertEq(shape.createJob.sig, "createJob(address,address,uint256,string,address)");
        assertEq(shape.setProvider.sig, "setProvider(uint256,address)");
        assertEq(shape.setBudget.sig, "setBudget(uint256,uint256,bytes)");
        assertEq(shape.fund.sig, "fund(uint256,uint256,bytes)");
        assertEq(shape.submit.sig, "submit(uint256,bytes32,bytes)");
        assertEq(shape.complete.sig, "complete(uint256,bytes32,bytes)");
        assertEq(shape.reject.sig, "reject(uint256,bytes32,bytes)");
        assertTrue(shape.refundsSubmitted);
        assertEq(shape.refundDelay, 0);
        assertEq(jobHook, address(0), "a hook, although this escrow takes jobs without one");
    }

    /// Learning plays whole jobs. None of them may be left behind for the tests.
    function test_learned_leavesNothingBehind() public view {
        assertEq(_bal(deployed), 0, "money from the trial jobs is still in the escrow");
        assertEq(block.timestamp, 1, "the clock was moved");
    }
}

/// @notice The same with a 2.5% platform fee.
contract AnyEscrowSpecWithFee is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new SpecEscrow(IERC20(usdc), makeAddr("treasury"), 250));
    }
}

/// @notice The same with the proposed deadline, which it passes as well.
contract AnyEscrowSpecSettleBy is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new SpecEscrowSettleBy(IERC20(usdc), makeAddr("treasury"), 0));
    }

    function _proposedEnabled() internal pure override returns (bool) {
        return true;
    }
}

/// @notice Every call written another way, and another Job struct: it follows the draft, so it has to pass as well.
contract AnyEscrowTerse is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new TerseEscrow(IERC20(usdc)));
    }

    function test_learned_theFormsAndTheFields() public view {
        assertEq(shape.createJob.sig, "createJob(address,address,uint256,string)");
        assertEq(shape.read.sig, "jobs(uint256)");
        assertEq(shape.setBudget.sig, "setBudget(uint256,uint256)");
        assertEq(shape.fund.sig, "fund(uint256,uint256)");
        assertEq(shape.submit.sig, "submit(uint256,bytes32)");
        assertEq(shape.complete.sig, "complete(uint256,string)");
        assertEq(shape.reject.sig, "reject(uint256,string)");
        assertEq(shape.atStatus, 0);
        assertEq(shape.atClient, 3);
    }
}

/// @notice The reference code as proposed in ethereum/ERCs#2144, behind its proxy.
contract AnyEscrowPR2144 is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new ERC1967Proxy(address(new AgenticCommercePR2144()),
            abi.encodeCall(AgenticCommercePR2144.initialize, (usdc, makeAddr("treasury")))));
    }
}

/// @notice An escrow with the draft's optional hooks: it has to pass the hook tests as well, from its address alone.
contract AnyEscrowHooked is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new HookedEscrow(IERC20(usdc), HookedEscrow.Mistake.None, 0));
    }

    function _hooksEnabled() internal pure override returns (bool) {
        return true;
    }

    /// Every hook test applies to this escrow, so none may be skipped.
    function _notApplicable(string memory why) internal pure override {
        revert(why);
    }
}

/// @notice An escrow that takes no job without a hook, like BNB Chain's. The jobs of the suite then get one that does nothing,
///         and the draft's own rules can still be measured.
contract AnyEscrowNeedsAHook is AnyEscrowOnALocalOne {
    function _deploy(address usdc) internal override returns (address) {
        return address(new HookedEscrow(IERC20(usdc), HookedEscrow.Mistake.NeedsAHook, 0));
    }

    function test_learned_itNeedsAHook() public view {
        assertGt(jobHook.code.length, 0, "no hook was given to the jobs");
        assertEq(shape.createJob.sig, "createJob(address,address,uint256,string,address)");
    }
}
