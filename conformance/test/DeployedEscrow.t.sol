// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "erc8183-conformance/AnyEscrow.sol";

/// @notice The ERC-8183 suite against one deployed escrow, given by address. check.mjs sets the variables, runs this and
///         reads the results:
///           node conformance/check.mjs --escrow 0x... --rpc https://...
contract DeployedEscrow is AnyEscrow {
    address internal escrow;

    function _enabled() internal view override returns (bool) {
        return vm.envOr("ERC8183_ESCROW", address(0)) != address(0);
    }

    function _setUpTarget() internal override returns (bool) {
        vm.createSelectFork(vm.envString("ERC8183_RPC"), vm.envUint("ERC8183_BLOCK"));
        escrow = vm.envAddress("ERC8183_ESCROW");
        _learn(vm.envOr("ERC8183_TOKEN", address(0)));
        return true;
    }

    function _escrow() internal view override returns (address) {
        return escrow;
    }

    /// Not a rule: what was learned about how this escrow is called, for the report.
    function test_forms() public conformance {
        emit log_named_string("createJob", shape.createJob.sig);
        emit log_named_string("setProvider", shape.setProvider.sig);
        emit log_named_string("setBudget", shape.setBudget.sig);
        emit log_named_string("fund", shape.fund.sig);
        emit log_named_string("submit", shape.submit.sig);
        emit log_named_string("complete", shape.complete.sig);
        emit log_named_string("reject", shape.reject.sig);
        emit log_named_string("claimRefund", shape.claimRefund.sig);
        emit log_named_string("read", shape.read.sig);
        emit log_named_string("token", vm.toString(shape.token));
        emit log_named_string("hook", jobHook == address(0) ? "none" : "needed");
        emit log_named_string("refundDelay", shape.refundsSubmitted ? vm.toString(shape.refundDelay) : "never");
    }
}
