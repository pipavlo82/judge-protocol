// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./AnyEscrow.sol";
import "./PinnedFork.sol";

/// @notice ARL Protocol's ERC-8183 escrow on Base that pays in USDC (ARLJobs, armanalabsai/arlcoin.io, deployed
///         2026-12-19). AnyEscrow works its calls out. It takes no hooks, which the draft allows, and it closes a job at
///         expiredAt for the evaluator too, as ethereum/ERCs#2439 proposes.
///           ERC8183_CONFORMANCE=1 BASE_RPC=https://mainnet.base.org forge test --match-contract ConformanceArlBase
contract ConformanceArlBase is AnyEscrow {
    function _enabled() internal view override returns (bool) {
        return vm.envOr("ERC8183_CONFORMANCE", false);
    }

    function _setUpTarget() internal override returns (bool) {
        if (!PinnedFork.select("BASE_RPC")) return false;
        assertEq(block.chainid, 8453, "BASE_RPC serves another chain");
        _learn(address(0));
        return true;
    }

    function _escrow() internal pure override returns (address) {
        return 0x5c1F7cD72B9Bd215D2b10f1517a41af5C816B39f;
    }

    /// createJob refuses any hook ("a non-hooked kernel is compliant", says its source, as the draft does).
    function _hasNoHooks() internal pure override returns (bool) {
        return true;
    }
}
