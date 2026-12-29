// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./SpecEscrow.sol";

/// @notice The text of ethereum/ERCs#2439 at 9c6e8dd with a settleBy that is later than expiredAt, here by an hour: a Funded job
///         closes at expiredAt, submitted work at settleBy. This one keeps the hour and tells nobody. The contracts below add
///         the view that text asks for, settleBy(uint256), once right and in the ways it can go wrong.
contract LaterAndSilent is SpecEscrow {
    error SettlementClosed();

    uint256 internal constant HOUR = 1 hours;

    constructor(IERC20 token_) SpecEscrow(token_, address(0), 0) {}

    function _submittedRefundOpens(Job storage j) internal view override returns (uint256) {
        return j.expiredAt + HOUR;
    }

    function _checkDeadline(Job storage j) internal view override {
        if (block.timestamp >= _submittedRefundOpens(j)) revert SettlementClosed();
    }

    function _checkSubmission(Job storage j) internal view override {
        if (block.timestamp >= j.expiredAt) revert SettlementClosed();
    }

    function _checkRejectWithoutWork(Job storage j) internal view override {
        if (block.timestamp >= j.expiredAt) revert SettlementClosed();
    }
}

contract LaterAndSaysSo is LaterAndSilent {
    constructor(IERC20 token_) LaterAndSilent(token_) {}

    function settleBy(uint256 jobId) external view returns (uint256) {
        return _submittedRefundOpens(jobs[jobId]);
    }
}

/// @notice Wrong: an evaluator that believes it stops an hour early.
contract LaterAndSaysExpiredAt is LaterAndSilent {
    constructor(IERC20 token_) LaterAndSilent(token_) {}

    function settleBy(uint256 jobId) external view returns (uint256) {
        return jobs[jobId].expiredAt;
    }
}

/// @notice Wrong: the time is not fixed when the job is created. The hour appears once there is work.
contract LaterAndChangesItsMind is LaterAndSilent {
    constructor(IERC20 token_) LaterAndSilent(token_) {}

    function settleBy(uint256 jobId) external view returns (uint256) {
        Job storage j = jobs[jobId];
        return j.status == JobStatus.Submitted ? _submittedRefundOpens(j) : j.expiredAt;
    }
}

/// @notice settleBy is expiredAt, where the view is optional. It may be there, but then it has to be right.
contract AtExpiryAndSaysSo is SpecEscrowSettleBy {
    uint256 private immutable extra;

    constructor(IERC20 token_, uint256 extra_) SpecEscrowSettleBy(token_, address(0), 0) {
        extra = extra_;
    }

    function settleBy(uint256 jobId) external view returns (uint256) {
        return jobs[jobId].expiredAt + extra;
    }
}
