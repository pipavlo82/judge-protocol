// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/// @title HookData
/// @notice Reads the data an ERC-8183 escrow gives a hook for submit, complete and reject. Two layouts are in use, because
///         the draft's text and its reference code disagree:
///
///           FromTheText  abi.encode(bytes32 value, bytes optParams)
///                        the table in the draft; BNB Chain's escrow
///           CallerFirst  abi.encode(address caller, bytes32 value, bytes optParams)
///                        the draft's reference code; Circle, ArcBounty; the table in the ERC authors' own repository
///
///         value is the deliverable for submit, and the reason for complete and reject.
///
///         Decoding one layout as the other usually reverts, and a hook that reverts blocks the settlement. This never
///         reverts: data that fits neither layout comes back as Unknown. So does data that fits both, which takes a value
///         of exactly 64 in one reading and an address-sized one in the other. A hash is neither.
library HookData {
    enum Layout {
        Unknown,
        FromTheText,
        CallerFirst
    }

    function read(bytes calldata data) internal pure returns (Layout layout, address caller, bytes32 value) {
        bool fromTheText = _hasBytesAfter(data, 1);
        bool callerFirst = _hasBytesAfter(data, 2) && uint256(_word(data, 0)) <= type(uint160).max;
        if (fromTheText == callerFirst) return (Layout.Unknown, address(0), 0);
        if (fromTheText) return (Layout.FromTheText, address(0), _word(data, 0));
        return (Layout.CallerFirst, address(uint160(uint256(_word(data, 0)))), _word(data, 1));
    }

    /// @dev Whether data is `statics` plain words followed by one bytes value, the way abi.encode writes it.
    function _hasBytesAfter(bytes calldata data, uint256 statics) private pure returns (bool) {
        uint256 head = (statics + 1) * 32;
        if (data.length < head + 32 || uint256(_word(data, statics)) != head) return false;
        return uint256(_word(data, statics + 1)) <= data.length - head - 32;
    }

    function _word(bytes calldata data, uint256 i) private pure returns (bytes32) {
        return bytes32(data[i * 32:(i + 1) * 32]);
    }
}
