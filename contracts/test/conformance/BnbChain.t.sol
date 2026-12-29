// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./AnyEscrow.sol";

/// @notice BNB Chain's ERC-8183 escrow on BSC mainnet (Sourcify exact, AgenticCommerceUpgradeable behind a proxy). Nothing
///         about it is written by hand here: AnyEscrow works its calls out. It takes no job without a hook, so the draft's
///         core rules are measured with a hook that does nothing.
///           ERC8183_CONFORMANCE=1 BSC_RPC=https://bsc-dataseed.bnbchain.org forge test --match-contract ConformanceBnbChain
contract ConformanceBnbChain is AnyEscrow {
    function _enabled() internal view override returns (bool) {
        return vm.envOr("ERC8183_CONFORMANCE", false);
    }

    function _setUpTarget() internal override returns (bool) {
        string memory rpc = vm.envOr("BSC_RPC", string(""));
        if (bytes(rpc).length == 0) return false;
        vm.createSelectFork(rpc);
        assertEq(block.chainid, 56, "BSC_RPC serves another chain");
        _learn(address(0));
        return true;
    }

    function _escrow() internal pure override returns (address) {
        return 0xEa4DAa3100A767e86FDed867729ae7446476EBA6;
    }
}
