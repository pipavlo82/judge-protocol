// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./Targets.t.sol";
import "./helpers/HookedEscrow.sol";

/// @notice The hook tests checked, on every plain `forge test`. An escrow written from the draft with its hooks passes all of
///         them and the draft's 30, and each mistake planted in it is caught by exactly the tests that should catch it.
contract ConformanceHooksSelfCheck is ReferenceShapes {
    MockUSDC internal usdc;
    HookedEscrow internal hooked;

    function _setUpTarget() internal override returns (bool) {
        usdc = new MockUSDC();
        _plant(HookedEscrow.Mistake.None, 0);
        return true;
    }

    function _plant(HookedEscrow.Mistake mistake, uint256 where) private {
        hooked = new HookedEscrow(IERC20(address(usdc)), mistake, where);
        surveyed = false;
    }

    error DoesNotApply(string why);

    /// vm.skip works only in a test itself, and _caught calls the tests as functions.
    function _notApplicable(string memory why) internal pure override {
        revert DoesNotApply(why);
    }

    function _enabled() internal pure override returns (bool) {
        return true;
    }

    function _hooksEnabled() internal pure override returns (bool) {
        return true;
    }

    function _escrow() internal view override returns (address) {
        return address(hooked);
    }

    function _token() internal view override returns (address) {
        return address(usdc);
    }

    function _giveTokens(address who, uint256 amount) internal override {
        usdc.mint(who, amount);
        vm.prank(who);
        usdc.approve(address(hooked), type(uint256).max);
    }

    function _setProviderData(uint256 jobId, address provider_) internal view override returns (bytes memory) {
        return abi.encodeWithSignature("setProvider(uint256,address,bytes)", jobId, provider_, optParams);
    }

    function _fundData(uint256 jobId, uint256 expected) internal view override returns (bytes memory) {
        return abi.encodeWithSignature("fund(uint256,uint256,bytes)", jobId, expected, optParams);
    }

    // ───────────── planted mistakes ─────────────

    /// The hook tests that fail with this mistake, by a short name. A test that does not apply is not a failure.
    function _caught(HookedEscrow.Mistake mistake, uint256 where) private returns (string memory names) {
        _plant(mistake, where);
        _survey();
        bytes4[19] memory tests = [
            this.test_hooks_setProvider_isCalledAround.selector,
            this.test_hooks_setBudget_isCalledAround.selector,
            this.test_hooks_fund_isCalledAround.selector,
            this.test_hooks_submit_isCalledAround.selector,
            this.test_hooks_complete_isCalledAround.selector,
            this.test_hooks_reject_isCalledAround.selector,
            this.test_hooks_setProvider_data.selector,
            this.test_hooks_setBudget_data.selector,
            this.test_hooks_fund_data.selector,
            this.test_hooks_submit_data.selector,
            this.test_hooks_complete_data.selector,
            this.test_hooks_reject_data.selector,
            this.test_hooks_aRefusalBeforeStopsTheCall.selector,
            this.test_hooks_aRefusalAfterUndoesTheCall.selector,
            this.test_hooks_aJobWithoutAHookWorks.selector,
            this.test_hooks_claimRefund_isNeverHooked.selector,
            this.test_hooks_reentry_aJobIsPaidOnce.selector,
            this.test_hooks_theHookHasNoPowers.selector,
            this.test_should_hooks_theirGasIsLimited.selector
        ];
        string[19] memory name = [
            "around 0", "around 1", "around 2", "around 3", "around 4", "around 5", "data 0", "data 1", "data 2", "data 3",
            "data 4", "data 5", "refusal before", "refusal after", "no hook", "claimRefund", "paid once", "powers", "gas"
        ];
        for (uint256 i = 0; i < tests.length; i++) {
            uint256 start = vm.snapshotState();
            (bool ok, bytes memory ret) = address(this).call(abi.encodeWithSelector(tests[i]));
            vm.revertToState(start);
            if (ok || bytes4(ret) == DoesNotApply.selector) continue;
            names = bytes(names).length == 0 ? name[i] : string.concat(names, ", ", name[i]);
        }
    }

    /// The same mistake in each of the six hookable calls. `test` is the test for that call, or with a full stop, one for all.
    function _caughtInEveryCall(HookedEscrow.Mistake mistake, string memory test, bool onePerCall) private {
        for (uint256 i = 0; i < 6; i++) {
            assertEq(_caught(mistake, i), onePerCall ? string.concat(test, " ", vm.toString(i)) : test);
        }
    }

    function test_planted_nothingIsCaughtInACorrectEscrow() public {
        assertEq(_caught(HookedEscrow.Mistake.None, 0), "");
    }

    function test_planted_noBeforeCall() public {
        _caughtInEveryCall(HookedEscrow.Mistake.NoBeforeCall, "around", true);
    }

    function test_planted_noAfterCall() public {
        _caughtInEveryCall(HookedEscrow.Mistake.NoAfterCall, "around", true);
    }

    function test_planted_beforeComesLate() public {
        _caughtInEveryCall(HookedEscrow.Mistake.BeforeComesLate, "around", true);
    }

    function test_planted_afterComesEarly() public {
        _caughtInEveryCall(HookedEscrow.Mistake.AfterComesEarly, "around", true);
    }

    function test_planted_callerFirst() public {
        _caughtInEveryCall(HookedEscrow.Mistake.CallerFirst, "data", true);
    }

    function test_planted_dropsOptParams() public {
        _caughtInEveryCall(HookedEscrow.Mistake.DropsOptParams, "data", true);
    }

    function test_planted_ignoresARefusalBefore() public {
        _caughtInEveryCall(HookedEscrow.Mistake.IgnoresARefusalBefore, "refusal before", false);
    }

    function test_planted_ignoresARefusalAfter() public {
        _caughtInEveryCall(HookedEscrow.Mistake.IgnoresARefusalAfter, "refusal after", false);
    }

    function test_planted_needsAHook() public {
        assertEq(_caught(HookedEscrow.Mistake.NeedsAHook, 0), "no hook");
    }

    function test_planted_refundIsHooked() public {
        assertEq(_caught(HookedEscrow.Mistake.RefundIsHooked, 0), "claimRefund");
    }

    function test_planted_refundTellsTheHook() public {
        assertEq(_caught(HookedEscrow.Mistake.RefundTellsTheHook, 0), "claimRefund");
    }

    function test_planted_noGuard() public {
        assertEq(_caught(HookedEscrow.Mistake.NoGuard, 0), "paid once");
    }

    function test_planted_theHookMayDecide() public {
        assertEq(_caught(HookedEscrow.Mistake.TheHookMayDecide, 0), "powers");
    }

    function test_planted_noGasLimit() public {
        assertEq(_caught(HookedEscrow.Mistake.NoGasLimit, 0), "gas");
    }
}
