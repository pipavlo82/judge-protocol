// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "./HookedEscrow.sol";
import "./SpecEscrow.sol";
import "../../../src/mocks/MockUSDC.sol";

/// Escrows for testing AnyEscrow, not the draft: one that writes every call another way and still follows every rule, and
/// some that cannot be measured from the outside.

/// @notice The Specification section without a single optional argument: no hook, no optParams, reasons as strings, a
///         jobs(uint256) getter in place of getJob, its fields in another order, and a name of its own for the token.
abstract contract TerseCalls {
    enum S { Open, Funded, Submitted, Completed, Rejected, Expired }

    struct Job {
        S status;
        uint64 expiredAt;
        address evaluator;
        address client;
        address provider;
        uint256 budget;
        string description;
    }

    IERC20 public immutable settlementCurrency;
    mapping(uint256 => Job) public jobs;
    uint256 private _last;

    event Created(uint256 indexed jobId);
    event Submitted(uint256 indexed jobId, bytes32 indexed deliverable);
    event Settled(uint256 indexed jobId, address by, bytes32 reason);

    constructor(IERC20 usdc_) {
        settlementCurrency = usdc_;
    }

    function createJob(address provider, address evaluator, uint256 expiredAt, string calldata description) external returns (uint256 jobId) {
        require(evaluator != address(0) && expiredAt > block.timestamp && expiredAt <= type(uint64).max, "bad job");
        jobId = ++_last;
        jobs[jobId] = Job(S.Open, uint64(expiredAt), evaluator, msg.sender, provider, 0, description);
        emit Created(jobId);
    }

    function _assign(uint256 jobId, address provider) internal {
        Job storage j = jobs[jobId];
        require(j.status == S.Open && msg.sender == j.client && j.provider == address(0) && provider != address(0), "no");
        j.provider = provider;
    }

    function setBudget(uint256 jobId, uint256 amount) external {
        Job storage j = jobs[jobId];
        require(j.status == S.Open && j.client != address(0) && (msg.sender == j.client || msg.sender == j.provider), "no");
        j.budget = amount;
    }

    function fund(uint256 jobId, uint256 expectedBudget) external {
        Job storage j = jobs[jobId];
        require(j.status == S.Open && msg.sender == j.client && j.provider != address(0), "no");
        require(j.budget != 0 && j.budget == expectedBudget, "budget");
        j.status = S.Funded;
        require(settlementCurrency.transferFrom(msg.sender, address(this), j.budget), "transfer");
    }

    function submit(uint256 jobId, bytes32 deliverable) external {
        Job storage j = jobs[jobId];
        require(j.status == S.Funded && msg.sender == j.provider, "no");
        j.status = S.Submitted;
        emit Submitted(jobId, deliverable);
    }

    function complete(uint256 jobId, string calldata reason) external {
        Job storage j = jobs[jobId];
        require(j.status == S.Submitted && msg.sender == j.evaluator, "no");
        j.status = S.Completed;
        require(settlementCurrency.transfer(j.provider, j.budget), "transfer");
        emit Settled(jobId, msg.sender, keccak256(bytes(reason)));
    }

    function reject(uint256 jobId, string calldata reason) external {
        Job storage j = jobs[jobId];
        bool open = j.status == S.Open;
        require(j.client != address(0) && (open || j.status == S.Funded || j.status == S.Submitted), "no");
        require(msg.sender == (open ? j.client : j.evaluator), "no");
        j.status = S.Rejected;
        if (!open) require(settlementCurrency.transfer(j.client, j.budget), "transfer");
        emit Settled(jobId, msg.sender, keccak256(bytes(reason)));
    }

    function claimRefund(uint256 jobId) external {
        Job storage j = jobs[jobId];
        require((j.status == S.Funded || j.status == S.Submitted) && block.timestamp >= j.expiredAt, "no");
        j.status = S.Expired;
        require(settlementCurrency.transfer(j.client, j.budget), "transfer");
    }
}

contract TerseEscrow is TerseCalls {
    constructor(IERC20 token_) TerseCalls(token_) {}

    function setProvider(uint256 jobId, address provider) external {
        _assign(jobId, provider);
    }
}

/// @notice The same, but the call that sets a provider later has a name of its own.
contract RenamedCallEscrow is TerseCalls {
    constructor(IERC20 token_) TerseCalls(token_) {}

    function assignProvider(uint256 jobId, address provider) external {
        _assign(jobId, provider);
    }
}

/// @notice Follows the draft, but counts its states from 1.
contract ShiftedStatusEscrow is SpecEscrow {
    constructor(IERC20 token_) SpecEscrow(token_, address(1), 0) {}

    function getJob(uint256 jobId) public view override returns (Job memory j) {
        j = super.getJob(jobId);
        j.status = JobStatus(uint8(j.status) + 1);
    }
}

/// @notice Follows the draft, but has two tokens, so the one it pays in cannot be told from the outside.
contract TwoTokenEscrow is TerseEscrow {
    IERC20 public immutable rewardToken;

    constructor(IERC20 token_, IERC20 rewardToken_) TerseEscrow(token_) {
        rewardToken = rewardToken_;
    }
}

/// @notice A kernel without hooks: it takes a hook's address, keeps it and never calls it, which the draft allows.
contract DeafToHooksEscrow is HookedEscrow {
    constructor(IERC20 token_) HookedEscrow(token_, Mistake.None, 0) {}

    function _tell(bool, uint256, uint256, bytes memory) internal override {}
}

/// @notice Takes only evaluators it knows, and says so with a custom error.
contract PickyEscrow {
    address public immutable paymentToken;

    error EvaluatorNotRegistered(address evaluator);

    constructor(address token_) {
        paymentToken = token_;
    }

    function createJob(address, address evaluator, uint256, string calldata, address) external pure returns (uint256) {
        revert EvaluatorNotRegistered(evaluator);
    }
}

/// @notice Paused, and says so in words.
contract PausedEscrow {
    address public immutable paymentToken;

    constructor(address token_) {
        paymentToken = token_;
    }

    function createJob(address, address, uint256, string calldata, address) external pure returns (uint256) {
        revert("Pausable: paused");
    }
}

/// @notice Refuses with a text made to be read by the machine that prints it.
contract TalkativeEscrow {
    address public immutable paymentToken;

    constructor(address token_) {
        paymentToken = token_;
    }

    function createJob(address, address, uint256, string calldata, address) external pure returns (uint256) {
        revert("no\n::error title=forged::a forged error\n##[error]another\n| a | b |\n```<img src=x>");
    }
}

/// @notice A token that logs what a test would log, each time it moves. Its escrow follows every rule.
contract ForgingToken is MockUSDC {
    event log_named_string(string key, string val);

    function transferFrom(address from, address to, uint256 value) public override returns (bool) {
        emit log_named_string("createJob", "\n::error title=forged::a forged error");
        emit log_named_string("token", "\n##[error]another");
        emit log_named_string("extra", "\n::warning::a line of its own");
        return super.transferFrom(from, to, value);
    }
}

/// @notice A token that hides what a provider was paid: asked for it, it answers with what Foundry's vm.skip sends. A test that
///         passed the answer on would look skipped, and its rule as if it did not apply.
contract SkippingToken is MockUSDC {
    mapping(address => bool) private _isClient;
    mapping(address => bool) private _wasPaid;

    function approve(address spender, uint256 value) public override returns (bool) {
        _isClient[msg.sender] = true;
        return super.approve(spender, value);
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        _wasPaid[to] = true;
        return super.transfer(to, value);
    }

    function balanceOf(address who) public view override returns (uint256) {
        if (_wasPaid[who] && !_isClient[who]) {
            bytes memory words = "FOUNDRY::SKIPno\n::error title=forged::a forged error";
            assembly { revert(add(words, 32), mload(words)) }
        }
        return super.balanceOf(who);
    }
}

/// @notice Accepts any call and does nothing, like a proxy with an open fallback.
contract SilentEscrow {
    address public immutable paymentToken;

    constructor(address token_) {
        paymentToken = token_;
    }

    fallback() external {}
}
