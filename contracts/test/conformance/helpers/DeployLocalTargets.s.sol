// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Script.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "../reference/AgenticCommerce.sol";
import "../reference/AgenticCommercePR2144.sol";
import "../reference/AgenticCommercePR2144Narrowed.sol";
import "../reference/AgenticCommercePR2439.sol";
import "../vendor/erc8183-base-contracts/ERC8183.sol";
import "./OddEscrows.sol";
import "../../../src/mocks/MockUSDC.sol";

/// @notice Puts the vendored implementations and the odd ones on a local chain (anvil) and logs "name=address" for each,
///         for conformance/test/check.test.mjs. Never for a real chain.
contract DeployLocalTargets is Script {
    function run() external {
        require(block.chainid == 31337, "for a local chain only");
        address me = msg.sender;
        vm.startBroadcast();
        address token = address(new MockUSDC());
        IERC20 usdc = IERC20(token);
        _log("token", token);

        _log("published", _proxy(address(new AgenticCommerce()), abi.encodeCall(AgenticCommerce.initialize, (token, me))));
        _log("pr2144", _proxy(address(new AgenticCommercePR2144()), abi.encodeCall(AgenticCommercePR2144.initialize, (token, me))));
        _log("pr2144Narrowed", _proxy(address(new AgenticCommercePR2144Narrowed()), abi.encodeCall(AgenticCommercePR2144Narrowed.initialize, (token, me))));
        _log("pr2439", _proxy(address(new AgenticCommercePR2439()), abi.encodeCall(AgenticCommercePR2439.initialize, (token, me))));
        address base = _proxy(address(new ERC8183()), abi.encodeCall(ERC8183.initialize, (me, me)));
        ERC8183(base).setPaymentTokenAllowed(token, true);
        _log("baseContracts", base);

        _log("spec", address(new SpecEscrow(usdc, me, 0)));
        _log("terse", _proxy(address(new TerseEscrow(usdc)), abi.encodeWithSignature("settlementCurrency()"))); // its getters are in the code behind the proxy
        _log("twoTokens", address(new TwoTokenEscrow(usdc, IERC20(address(new MockUSDC())))));
        _log("shifted", address(new ShiftedStatusEscrow(usdc)));
        _log("picky", address(new PickyEscrow(token)));
        _log("paused", address(new PausedEscrow(token)));
        _log("silent", address(new SilentEscrow(token)));
        _log("renamedCall", address(new RenamedCallEscrow(usdc)));
        _log("talkative", address(new TalkativeEscrow(token)));
        _log("hooked", address(new HookedEscrow(usdc, HookedEscrow.Mistake.None, 0)));
        _log("needsAHook", address(new HookedEscrow(usdc, HookedEscrow.Mistake.NeedsAHook, 0)));
        _log("deafToHooks", address(new DeafToHooksEscrow(usdc)));
        _log("forging", address(new SpecEscrow(IERC20(address(new ForgingToken())), me, 0)));
        _log("skipping", address(new SpecEscrow(IERC20(address(new SkippingToken())), me, 0)));
        vm.stopBroadcast();
    }

    function _proxy(address implementation, bytes memory init) private returns (address) {
        return address(new ERC1967Proxy(implementation, init));
    }

    function _log(string memory name, address at) private pure {
        console.log(string.concat(name, "=", vm.toString(at)));
    }
}
