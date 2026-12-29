// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "./helpers/HookedEscrow.sol";
import "./reference/AgenticCommerce.sol";
import "../../src/mocks/MockUSDC.sol";

/// @notice A small hook a client might want: it notes the reason an evaluator gives for a verdict. Its only difference between
///         the two versions below is the order it expects in `data`.
abstract contract ReasonNote is IACPHook {
    mapping(uint256 => bytes32) public reasonOf;

    function _reason(bytes calldata data) internal pure virtual returns (bytes32);

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IACPHook).interfaceId || id == type(IERC165).interfaceId;
    }

    function beforeAction(uint256, bytes4, bytes calldata) external {}

    function afterAction(uint256 jobId, bytes4 selector, bytes calldata data) external {
        if (selector == AgenticCommerce.complete.selector) reasonOf[jobId] = _reason(data);
    }
}

/// @notice Written from the table in the draft: complete is `abi.encode(bytes32 reason, bytes optParams)`.
contract NoteFromTheText is ReasonNote {
    function _reason(bytes calldata data) internal pure override returns (bytes32 reason) {
        (reason,) = abi.decode(data, (bytes32, bytes));
    }
}

/// @notice Written from the reference code in the same draft: `abi.encode(msg.sender, reason, optParams)`.
contract NoteFromTheReferenceCode is ReasonNote {
    function _reason(bytes calldata data) internal pure override returns (bytes32 reason) {
        (, reason,) = abi.decode(data, (address, bytes32, bytes));
    }
}

/// @notice Written from the table in the draft: for fund, `data` is what the client passed as optParams. Here that is a buyer
///         and an amount, as in the draft's own example of a fund transfer hook.
contract TransferNoteFromTheText is IACPHook {
    address public buyer;
    uint256 public amount;

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id == type(IACPHook).interfaceId || id == type(IERC165).interfaceId;
    }

    function beforeAction(uint256, bytes4 selector, bytes calldata data) external {
        if (selector == AgenticCommerce.fund.selector || selector == HookedEscrow.fund.selector) {
            (buyer, amount) = abi.decode(data, (address, uint256));
        }
    }

    function afterAction(uint256, bytes4, bytes calldata) external {}
}

/// @notice The draft describes a hook's `data` one way and its reference code sends it another way. This is what that does to a
///         job: a hook written for one of them cannot read the other, so it reverts, the evaluator's yes reverts with it,
///         and once the job expires the client takes the money back for work that was delivered and approved. In a few cases
///         nothing reverts, and the hook reads other values instead.
contract HookDialectsTest is Test {
    MockUSDC internal usdc = new MockUSDC();
    address internal client = makeAddr("client");
    address internal provider = makeAddr("provider");
    address internal evaluator = makeAddr("evaluator");
    address internal admin = makeAddr("admin");
    uint256 internal constant PRICE = 5_000_000;
    bytes32 internal constant REASON = keccak256("the tests pass");

    function _referenceCode(address hook) private returns (address escrow) {
        address code = address(new AgenticCommerce());
        vm.startPrank(admin);
        escrow = address(new ERC1967Proxy(code, abi.encodeCall(AgenticCommerce.initialize, (address(usdc), admin))));
        AgenticCommerce(escrow).setHookWhitelist(hook, true);
        vm.stopPrank();
    }

    function _fromTheText() private returns (address) {
        return address(new HookedEscrow(IERC20(address(usdc)), HookedEscrow.Mistake.None, 0));
    }

    /// A job with this hook, up to delivered work.
    function _delivered(address escrow, address hook, bool expectedBudget) private returns (uint256 jobId) {
        usdc.mint(client, PRICE);
        vm.startPrank(client);
        usdc.approve(escrow, PRICE);
        jobId = AgenticCommerce(escrow).createJob(provider, evaluator, block.timestamp + 1 days, "job", hook);
        vm.stopPrank();
        vm.prank(provider);
        AgenticCommerce(escrow).setBudget(jobId, PRICE, "");
        vm.prank(client);
        if (expectedBudget) HookedEscrow(escrow).fund(jobId, PRICE, "");
        else AgenticCommerce(escrow).fund(jobId, "");
        vm.prank(provider);
        AgenticCommerce(escrow).submit(jobId, keccak256("the work"), "");
    }

    function _worksTogether(address escrow, ReasonNote hook, bool expectedBudget) private {
        uint256 jobId = _delivered(escrow, address(hook), expectedBudget);
        vm.prank(evaluator);
        AgenticCommerce(escrow).complete(jobId, REASON, "");
        assertEq(usdc.balanceOf(provider), PRICE, "the provider is paid");
        assertEq(hook.reasonOf(jobId), REASON, "the hook read the reason");
    }

    function _approvedWorkIsRefunded(address escrow, ReasonNote hook, bool expectedBudget) private {
        uint256 jobId = _delivered(escrow, address(hook), expectedBudget);
        vm.prank(evaluator);
        (bool ok,) = escrow.call(abi.encodeCall(AgenticCommerce.complete, (jobId, REASON, "")));
        assertFalse(ok, "the evaluator's yes went through");
        vm.warp(block.timestamp + 1 days);
        AgenticCommerce(escrow).claimRefund(jobId);
        assertEq(usdc.balanceOf(provider), 0, "the provider is paid");
        assertEq(usdc.balanceOf(client), PRICE, "the client has the money back");
    }

    /// Reading fund does not even revert: the hook takes the client for the buyer, and the place of the bytes for the amount.
    function test_fund_theHookReadsOtherValuesOnTheReferenceCode_andNothingReverts() public {
        address buyer = makeAddr("buyer");
        TransferNoteFromTheText hook = new TransferNoteFromTheText();
        _fundWith(_fromTheText(), address(hook), true, abi.encode(buyer, 700));
        assertEq(hook.buyer(), buyer);
        assertEq(hook.amount(), 700);
        _fundWith(_referenceCode(address(hook)), address(hook), false, abi.encode(buyer, 700));
        assertEq(hook.buyer(), client, "the client instead of the buyer");
        assertEq(hook.amount(), 64, "an offset instead of the amount");
    }

    /// The other way round it goes through as well when the evaluator gives no reason: the hook notes an offset as the reason.
    function test_complete_withoutAReason_theHookReadsAnotherValueOnTheText_andNothingReverts() public {
        ReasonNote hook = new NoteFromTheReferenceCode();
        address escrow = _fromTheText();
        uint256 jobId = _delivered(escrow, address(hook), true);
        vm.prank(evaluator);
        AgenticCommerce(escrow).complete(jobId, bytes32(0), "");
        assertEq(usdc.balanceOf(provider), PRICE, "the provider is paid");
        assertEq(hook.reasonOf(jobId), bytes32(uint256(64)), "an offset instead of the reason");
    }

    function _fundWith(address escrow, address hook, bool expectedBudget, bytes memory optParams) private {
        usdc.mint(client, PRICE);
        vm.startPrank(client);
        usdc.approve(escrow, PRICE);
        uint256 jobId = AgenticCommerce(escrow).createJob(provider, evaluator, block.timestamp + 1 days, "job", hook);
        vm.stopPrank();
        vm.prank(provider);
        AgenticCommerce(escrow).setBudget(jobId, PRICE, "");
        vm.prank(client);
        if (expectedBudget) HookedEscrow(escrow).fund(jobId, PRICE, optParams);
        else AgenticCommerce(escrow).fund(jobId, optParams);
    }

    function test_hookFromTheText_onAnEscrowFromTheText() public {
        _worksTogether(_fromTheText(), new NoteFromTheText(), true);
    }

    function test_hookFromTheReferenceCode_onTheReferenceCode() public {
        ReasonNote hook = new NoteFromTheReferenceCode();
        _worksTogether(_referenceCode(address(hook)), hook, false);
    }

    function test_hookFromTheText_onTheReferenceCode_approvedWorkIsRefunded() public {
        ReasonNote hook = new NoteFromTheText();
        _approvedWorkIsRefunded(_referenceCode(address(hook)), hook, false);
    }

    function test_hookFromTheReferenceCode_onAnEscrowFromTheText_approvedWorkIsRefunded() public {
        _approvedWorkIsRefunded(_fromTheText(), new NoteFromTheReferenceCode(), true);
    }
}
