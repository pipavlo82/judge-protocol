// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/libraries/HookData.sol";

contract HookDataTest is Test {
    function read(bytes calldata data) external pure returns (HookData.Layout, address, bytes32) {
        return HookData.read(data);
    }

    function _expect(bytes memory data, HookData.Layout layout, address caller, bytes32 value) private view {
        (HookData.Layout l, address c, bytes32 v) = this.read(data);
        assertEq(uint8(l), uint8(layout), "layout");
        assertEq(c, caller, "caller");
        assertEq(v, value, "value");
    }

    /// Everything but the values that make the two layouts look alike (see the ambiguous test below).
    function testFuzz_theDraftsTable(bytes32 value, bytes calldata optParams) public view {
        vm.assume(uint256(value) > type(uint160).max);
        _expect(abi.encode(value, optParams), HookData.Layout.FromTheText, address(0), value);
    }

    function testFuzz_callerFirst(address caller, bytes32 value, bytes calldata optParams) public view {
        vm.assume(value != bytes32(uint256(0x40)));
        _expect(abi.encode(caller, value, optParams), HookData.Layout.CallerFirst, caller, value);
    }

    /// A small value is still read right, as long as optParams does not complete the picture of the other layout.
    function test_aSmallValueInTheDraftsTable() public view {
        bytes32 small = bytes32(uint256(7));
        _expect(abi.encode(small, bytes("")), HookData.Layout.FromTheText, address(0), small);
        _expect(abi.encode(small, abi.encode("x", "y")), HookData.Layout.FromTheText, address(0), small);
    }

    /// The same bytes, both ways: value 7 with 96 bytes of optParams, or caller 0x7 with the value 64.
    function test_bytesThatFitBothLayouts_areNotGuessed() public view {
        bytes memory text = abi.encode(bytes32(uint256(7)), abi.encode(uint256(33), uint256(1), uint256(2)));
        bytes memory callerFirst = abi.encodePacked(
            abi.encode(address(7), bytes32(uint256(0x40)), uint256(0x60)), abi.encode(uint256(33), uint256(1), uint256(2))
        );
        assertEq(text, callerFirst, "they are the same bytes");
        _expect(text, HookData.Layout.Unknown, address(0), 0);
    }

    function testFuzz_neverReverts(bytes32 a, bytes32 b, bytes32 c, bytes32 d, bytes calldata tail, uint8 shape, uint8 cut)
        public
        view
    {
        if (shape % 2 == 1) b = bytes32(uint256(0x40));
        if (shape % 4 >= 2) c = bytes32(uint256(0x60));
        bytes memory data = abi.encodePacked(a, b, c, d, tail);
        uint256 length = data.length - (uint256(cut) % (data.length + 1));
        assembly ("memory-safe") {
            mstore(data, length)
        }
        this.read(data);
    }

    function test_tooShort() public view {
        _expect("", HookData.Layout.Unknown, address(0), 0);
        _expect(abi.encode(uint256(1), uint256(0x40)), HookData.Layout.Unknown, address(0), 0);
        bytes memory data = abi.encode(keccak256("value"), bytes(""));
        assembly ("memory-safe") {
            mstore(data, 95)
        }
        _expect(data, HookData.Layout.Unknown, address(0), 0);
    }

    /// Taking only the last 20 bytes would let any word pass for some address.
    function test_aCallerIsAnAddress() public view {
        uint256 dirty = uint256(uint160(address(7))) | (1 << 160);
        _expect(abi.encode(dirty, keccak256("value"), uint256(0x60), uint256(0)), HookData.Layout.Unknown, address(0), 0);
        address last = address(type(uint160).max);
        _expect(abi.encode(last, keccak256("value"), bytes("")), HookData.Layout.CallerFirst, last, keccak256("value"));
    }

    function test_optParamsMustBeThere() public view {
        _expect(abi.encode(keccak256("value"), uint256(0x40), uint256(1)), HookData.Layout.Unknown, address(0), 0);
        _expect(abi.encode(keccak256("value"), uint256(0x40), type(uint256).max), HookData.Layout.Unknown, address(0), 0);
        _expect(abi.encode(address(7), keccak256("value"), uint256(0x60), uint256(1)), HookData.Layout.Unknown, address(0), 0);
        _expect(abi.encode(address(7), keccak256("value"), uint256(0x60), type(uint256).max), HookData.Layout.Unknown, address(0), 0);
    }
}
