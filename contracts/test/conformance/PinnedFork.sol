// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Vm} from "forge-std/Vm.sol";

/// @notice Forks the network an environment variable names (say BASE_RPC), at the block BASE_RPC_BLOCK gives, or at the
///         newest one when it gives none. script/conformance-matrix.mjs sets the block, so its page names what it measured.
library PinnedFork {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    /// @return whether there was a network to fork
    function select(string memory rpcVar) internal returns (bool) {
        string memory rpc = vm.envOr(rpcVar, string(""));
        if (bytes(rpc).length == 0) return false;
        uint256 height = vm.envOr(string.concat(rpcVar, "_BLOCK"), uint256(0));
        if (height == 0) vm.createSelectFork(rpc);
        else vm.createSelectFork(rpc, height);
        require(height == 0 || block.number == height, string.concat(rpcVar, " is not at the block asked for"));
        return true;
    }
}
