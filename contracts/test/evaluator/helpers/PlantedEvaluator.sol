// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "../../conformance/reference/AgenticCommerce.sol";

/// @notice Test code, never to be deployed: a small evaluator that settles on a signed yes or no, with one mistake at a
///         time planted in it. With Bug.None it passes every check of ERC8183EvaluatorProfile, and so it does when it passes
///         its fee on at once, to its owner or to the provider. Neither is a mistake.
contract PlantedEvaluator {
    enum Bug {
        None,
        AYesRefunds,
        ANoIsIgnored,
        ClosesASecondEarly,
        NoDeadlineForAYes,
        NoDeadlineForANo,
        AcceptsAnySigner,
        AForgeryRejectsTheJob,
        AnEarlyYesCounts,
        TheBarCanMove,
        TheFeeStays,
        NoneAndTheFeeGoesOnAtOnce,
        NoneAndTheProviderGetsTheFee
    }

    AgenticCommerce public immutable escrow;
    address public immutable signer;
    Bug public immutable bug;
    mapping(uint256 => bytes32) public bar;
    mapping(uint256 => bool) public decided;

    constructor(AgenticCommerce escrow_, address signer_, Bug bug_) {
        (escrow, signer, bug) = (escrow_, signer_, bug_);
    }

    function setBar(uint256 jobId, bytes32 bar_) external {
        AgenticCommerce.Job memory job = escrow.getJob(jobId);
        require(msg.sender == job.client, "client only");
        bool open = job.status == AgenticCommerce.JobStatus.Open && bar[jobId] == bytes32(0);
        require(open || bug == Bug.TheBarCanMove, "the bar is fixed");
        bar[jobId] = bar_;
    }

    function digest(uint256 jobId, bytes32 bar_, bool yes) public view returns (bytes32) {
        return keccak256(abi.encode(block.chainid, address(this), jobId, bar_, yes));
    }

    function settle(uint256 jobId, bytes32 bar_, bool yes, bytes calldata sig) external {
        AgenticCommerce.Job memory job = escrow.getJob(jobId);
        if (bug == Bug.AnEarlyYesCounts) {
            require(!decided[jobId], "already decided");
            decided[jobId] = true;
            if (job.status != AgenticCommerce.JobStatus.Submitted) return;
        }
        require(job.status == AgenticCommerce.JobStatus.Submitted, "nothing delivered");
        uint256 closes = bug == Bug.ClosesASecondEarly ? job.expiredAt - 1 : job.expiredAt;
        bool unguarded = bug == (yes ? Bug.NoDeadlineForAYes : Bug.NoDeadlineForANo);
        require(block.timestamp < closes || unguarded, "too late");
        require(bar_ == bar[jobId], "another bar");

        bool genuine = ECDSA.recover(digest(jobId, bar_, yes), sig) == signer;
        if (!genuine && bug == Bug.AForgeryRejectsTheJob) return escrow.reject(jobId, bytes32(0), "");
        require(genuine || bug == Bug.AcceptsAnySigner, "not genuine");

        if (bug == Bug.ANoIsIgnored && !yes) return;
        if (yes && bug != Bug.AYesRefunds) escrow.complete(jobId, bytes32(0), "");
        else escrow.reject(jobId, bytes32(0), "");
        if (bug == Bug.NoneAndTheFeeGoesOnAtOnce) passOn(escrow.paymentToken(), signer);
        if (bug == Bug.NoneAndTheProviderGetsTheFee) passOn(escrow.paymentToken(), job.provider);
    }

    function passOn(IERC20 token, address to) public {
        require(bug != Bug.TheFeeStays, "no way out");
        token.transfer(to, token.balanceOf(address(this)));
    }
}
