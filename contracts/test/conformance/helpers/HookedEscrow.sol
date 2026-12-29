// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "../reference/IACPHook.sol";

/// @notice Test code, never to be deployed: the draft's core with its optional hooks, written from the text alone, with one
///         mistake at a time planted in it. With Mistake.None it follows every rule. Where every hookable call can have the
///         mistake, `where` says which one has it: 0 setProvider, 1 setBudget, 2 fund, 3 submit, 4 complete, 5 reject.
contract HookedEscrow {
    using SafeERC20 for IERC20;

    enum Mistake {
        None,
        // in one hookable call
        NoBeforeCall,
        NoAfterCall,
        BeforeComesLate,
        AfterComesEarly,
        CallerFirst,
        DropsOptParams,
        IgnoresARefusalBefore,
        IgnoresARefusalAfter,
        // elsewhere
        NeedsAHook,
        RefundIsHooked,
        RefundTellsTheHook,
        NoGuard,
        TheHookMayDecide,
        NoGasLimit
    }

    enum Status { Open, Funded, Submitted, Completed, Rejected, Expired }

    struct Job {
        uint256 id;
        address client;
        address provider;
        address evaluator;
        string description;
        uint256 budget;
        uint256 expiredAt;
        Status status;
        address hook;
    }

    uint256 private constant HOOK_GAS_LIMIT = 1_000_000;
    uint256 private constant CLAIM_REFUND = 6;

    IERC20 public immutable paymentToken;
    Mistake public immutable mistake;
    uint256 public immutable where;

    mapping(uint256 => Job) private _jobs;
    uint256 private _last;
    bool private _entered;

    event JobSubmitted(uint256 indexed jobId, address indexed provider, bytes32 deliverable);

    constructor(IERC20 token_, Mistake mistake_, uint256 where_) {
        (paymentToken, mistake, where) = (token_, mistake_, where_);
    }

    modifier guarded() {
        bool open = mistake == Mistake.NoGuard || (mistake == Mistake.TheHookMayDecide && msg.sig == this.complete.selector);
        require(!_entered || open, "reentered");
        bool was = _entered;
        _entered = true;
        _;
        _entered = was;
    }

    function createJob(address provider, address evaluator, uint256 expiredAt, string calldata description, address hook)
        external guarded returns (uint256 jobId)
    {
        require(evaluator != address(0) && expiredAt > block.timestamp, "bad job");
        require(hook != address(0) || mistake != Mistake.NeedsAHook, "needs a hook");
        jobId = ++_last;
        _jobs[jobId] = Job(jobId, msg.sender, provider, evaluator, description, 0, expiredAt, Status.Open, hook);
    }

    function setProvider(uint256 jobId, address provider, bytes calldata optParams) external guarded {
        Job storage j = _jobs[jobId];
        require(j.status == Status.Open && msg.sender == j.client && j.provider == address(0) && provider != address(0), "no");
        bytes memory data = _has(Mistake.CallerFirst, 0) ? abi.encode(msg.sender, provider, optParams) : abi.encode(provider, _opt(0, optParams));
        _start(0, jobId, data);
        j.provider = provider;
        _end(0, jobId, data);
    }

    function setBudget(uint256 jobId, uint256 amount, bytes calldata optParams) external guarded {
        Job storage j = _jobs[jobId];
        require(j.status == Status.Open && j.client != address(0) && (msg.sender == j.client || msg.sender == j.provider), "no");
        bytes memory data = _has(Mistake.CallerFirst, 1) ? abi.encode(msg.sender, amount, optParams) : abi.encode(amount, _opt(1, optParams));
        _start(1, jobId, data);
        j.budget = amount;
        _end(1, jobId, data);
    }

    function fund(uint256 jobId, uint256 expectedBudget, bytes calldata optParams) external guarded {
        Job storage j = _jobs[jobId];
        require(j.status == Status.Open && msg.sender == j.client && j.provider != address(0), "no");
        require(j.budget != 0 && j.budget == expectedBudget, "budget");
        bytes memory data = _has(Mistake.CallerFirst, 2) ? abi.encode(msg.sender, optParams) : _opt(2, optParams);
        _start(2, jobId, data);
        j.status = Status.Funded;
        paymentToken.safeTransferFrom(msg.sender, address(this), j.budget);
        _end(2, jobId, data);
    }

    function submit(uint256 jobId, bytes32 deliverable, bytes calldata optParams) external guarded {
        Job storage j = _jobs[jobId];
        require(j.status == Status.Funded && msg.sender == j.provider, "no");
        bytes memory data = _has(Mistake.CallerFirst, 3) ? abi.encode(msg.sender, deliverable, optParams) : abi.encode(deliverable, _opt(3, optParams));
        _start(3, jobId, data);
        j.status = Status.Submitted;
        emit JobSubmitted(jobId, msg.sender, deliverable);
        _end(3, jobId, data);
    }

    function complete(uint256 jobId, bytes32 reason, bytes calldata optParams) external guarded {
        Job storage j = _jobs[jobId];
        bool hookDecides = mistake == Mistake.TheHookMayDecide && msg.sender == j.hook;
        require(j.status == Status.Submitted && (msg.sender == j.evaluator || hookDecides), "no");
        bytes memory data = _has(Mistake.CallerFirst, 4) ? abi.encode(msg.sender, reason, optParams) : abi.encode(reason, _opt(4, optParams));
        _start(4, jobId, data);
        j.status = Status.Completed;
        paymentToken.safeTransfer(j.provider, j.budget);
        _end(4, jobId, data);
    }

    function reject(uint256 jobId, bytes32 reason, bytes calldata optParams) external guarded {
        Job storage j = _jobs[jobId];
        bool open = j.status == Status.Open;
        require(j.client != address(0) && (open || j.status == Status.Funded || j.status == Status.Submitted), "no");
        require(msg.sender == (open ? j.client : j.evaluator), "no");
        bytes memory data = _has(Mistake.CallerFirst, 5) ? abi.encode(msg.sender, reason, optParams) : abi.encode(reason, _opt(5, optParams));
        _start(5, jobId, data);
        j.status = Status.Rejected;
        if (!open) paymentToken.safeTransfer(j.client, j.budget);
        _end(5, jobId, data);
    }

    function claimRefund(uint256 jobId) external guarded {
        Job storage j = _jobs[jobId];
        require((j.status == Status.Funded || j.status == Status.Submitted) && block.timestamp >= j.expiredAt, "no");
        if (mistake == Mistake.RefundIsHooked || mistake == Mistake.RefundTellsTheHook) _tell(true, CLAIM_REFUND, jobId, "");
        j.status = Status.Expired;
        paymentToken.safeTransfer(j.client, j.budget);
    }

    function getJob(uint256 jobId) external view returns (Job memory) {
        return _jobs[jobId];
    }

    // ───────────── hooks ─────────────

    function _has(Mistake m, uint256 call_) private view returns (bool) {
        return mistake == m && where == call_;
    }

    function _opt(uint256 call_, bytes calldata optParams) private view returns (bytes memory) {
        return _has(Mistake.DropsOptParams, call_) ? bytes("") : optParams;
    }

    function _start(uint256 call_, uint256 jobId, bytes memory data) private {
        if (!_has(Mistake.NoBeforeCall, call_) && !_has(Mistake.BeforeComesLate, call_)) _tell(true, call_, jobId, data);
        if (_has(Mistake.AfterComesEarly, call_)) _tell(false, call_, jobId, data);
    }

    function _end(uint256 call_, uint256 jobId, bytes memory data) private {
        if (_has(Mistake.BeforeComesLate, call_)) _tell(true, call_, jobId, data);
        if (!_has(Mistake.NoAfterCall, call_) && !_has(Mistake.AfterComesEarly, call_)) _tell(false, call_, jobId, data);
    }

    function _tell(bool before, uint256 call_, uint256 jobId, bytes memory data) internal virtual {
        address hook = _jobs[jobId].hook;
        if (hook == address(0)) return;
        uint256 limit = mistake == Mistake.NoGasLimit ? gasleft() : HOOK_GAS_LIMIT;
        (bool ok,) = hook.call{gas: limit}(
            before ? abi.encodeCall(IACPHook.beforeAction, (jobId, msg.sig, data)) : abi.encodeCall(IACPHook.afterAction, (jobId, msg.sig, data))
        );
        bool ignored = _has(before ? Mistake.IgnoresARefusalBefore : Mistake.IgnoresARefusalAfter, call_)
            || (mistake == Mistake.RefundTellsTheHook && call_ == CLAIM_REFUND);
        require(ok || ignored, "refused by the hook");
    }
}
