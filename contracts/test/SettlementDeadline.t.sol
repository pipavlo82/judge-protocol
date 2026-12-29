// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import "../src/JudgeEvaluator.sol";
import "../src/JudgeEvaluatorBaseLayout.sol";
import "../src/mocks/MockUSDC.sol";
import "./conformance/reference/AgenticCommerce.sol";
import "./conformance/helpers/SettleByEscrows.sol";
import "./conformance/vendor/erc8183-base-contracts/ERC8183.sol";

/// @notice One settlement deadline. Neither the draft ERC-8183 text nor its published code puts a time limit on
///         complete() or reject(), so once the client's refund opens, an escrow accepts both the refund and a late
///         verdict, and whichever transaction lands first decides who is paid. Judge closes that from the evaluator's
///         side: a verdict settles strictly before the refund opens, and never after.
///         E4 and G4 are the names the two late-verdict traces carry on Ethereum Magicians (t/27902, posts 517 and 525,
///         by ThoughtProof and babyblueviper1): a Yes, or a No, signed in time and settled at the deadline.
contract SettlementDeadlineTest is Test {
    bytes4 constant SETTLEMENT_CLOSED = bytes4(keccak256("SettlementClosed()"));
    uint256 constant BUDGET = 5_000_000;

    MockUSDC usdc;
    AgenticCommerce escrow; // the implementation the ERC publishes, unchanged
    JudgeEvaluator judge;

    uint256 signerKey = 0xA11CE;
    address signer = vm.addr(signerKey);
    address client = makeAddr("client");
    address provider = makeAddr("provider");
    address anyone = makeAddr("anyone");
    uint256 expiredAt;

    function setUp() public {
        vm.warp(1_800_000_000);
        usdc = new MockUSDC();
        AgenticCommerce impl = new AgenticCommerce();
        escrow = AgenticCommerce(address(new ERC1967Proxy(address(impl),
            abi.encodeCall(AgenticCommerce.initialize, (address(usdc), makeAddr("treasury"))))));
        address[] memory signers = new address[](1);
        signers[0] = signer;
        judge = new JudgeEvaluator(address(escrow), makeAddr("guardian"), signers);
        usdc.mint(client, 100e6);
        vm.prank(client);
        usdc.approve(address(escrow), type(uint256).max);
        expiredAt = block.timestamp + 1 days;
    }

    function _funded() internal returns (uint256 jobId) {
        vm.prank(client);
        jobId = escrow.createJob(provider, address(judge), expiredAt, "job", address(0));
        vm.prank(provider);
        escrow.setBudget(jobId, BUDGET, "");
        vm.prank(client);
        escrow.fund(jobId, "");
    }

    function _submit(uint256 jobId) internal {
        vm.prank(provider);
        escrow.submit(jobId, keccak256("deliverable"), "");
    }

    function _submitted() internal returns (uint256 jobId) {
        jobId = _funded();
        _submit(jobId);
    }

    /// A verdict signed now.
    function _signed(uint256 jobId, bool pass) internal view returns (JudgeEvaluator.Verdict memory v, bytes memory sig) {
        v = JudgeEvaluator.Verdict({jobId: jobId, criteriaHash: keccak256("criteria"), deliverable: keccak256("deliverable"),
            score: pass ? 100 : 20, threshold: 100, pass: pass, evidenceHash: keccak256("evidence"), timestamp: uint64(block.timestamp)});
        bytes32 structHash = keccak256(abi.encode(judge.VERDICT_TYPEHASH(), v.jobId, v.criteriaHash, v.deliverable, v.score,
            v.threshold, v.pass, v.evidenceHash, v.timestamp));
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(signerKey, keccak256(abi.encodePacked("\x19\x01", judge.DOMAIN_SEPARATOR(), structHash)));
        sig = abi.encodePacked(r, s, vv);
    }

    function _status(uint256 jobId) internal view returns (uint8) {
        return uint8(escrow.getJob(jobId).status);
    }

    /// Nothing about the job moved: the escrow still holds the budget and the judge recorded no verdict.
    function _assertUntouched(uint256 jobId) internal view {
        assertEq(_status(jobId), uint8(IACP.JobStatus.Submitted), "the job is still Submitted");
        assertEq(usdc.balanceOf(address(escrow)), BUDGET, "the escrow still holds the budget");
        assertEq(usdc.balanceOf(provider), 0, "the provider was not paid");
        assertEq(judge.getVerdict(jobId).timestamp, 0, "no verdict was recorded");
        assertEq(judge.verdictCount(), 0, "no verdict was counted");
    }

    function _refundTheClient(uint256 jobId) internal {
        uint256 before = usdc.balanceOf(client);
        vm.prank(client);
        escrow.claimRefund(jobId);
        assertEq(usdc.balanceOf(client) - before, BUDGET, "the client got the whole budget back");
        assertEq(_status(jobId), uint8(IACP.JobStatus.Expired), "the record says Expired");
    }

    /// E4: a Yes signed in time and settled at the deadline.
    function test_deadline_E4_aLateYesDoesNotPayTheProvider() public {
        uint256 jobId = _submitted();
        vm.warp(expiredAt - 10);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, true);
        vm.warp(expiredAt);
        vm.prank(anyone);
        vm.expectRevert(SETTLEMENT_CLOSED);
        judge.relay(v, sig);
        _assertUntouched(jobId);
        _refundTheClient(jobId);
    }

    /// G4: a No signed in time and settled at the deadline. The client gets the money either way, so only the job's
    /// final status shows the difference: Expired, not a rejection in the provider's record.
    function test_deadline_G4_aLateNoDoesNotRecordARejection() public {
        uint256 jobId = _submitted();
        vm.warp(expiredAt - 10);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, false);
        vm.warp(expiredAt);
        vm.prank(anyone);
        vm.expectRevert(SETTLEMENT_CLOSED);
        judge.relay(v, sig);
        _assertUntouched(jobId);
        _refundTheClient(jobId);
    }

    /// The signer's own entry point has the same deadline as a relay by anyone.
    function test_deadline_theSignerIsBoundByItToo() public {
        uint256 jobId = _submitted();
        vm.warp(expiredAt);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, true);
        vm.prank(signer);
        vm.expectRevert(SETTLEMENT_CLOSED);
        judge.submitVerdict(v, sig);
        _assertUntouched(jobId);
    }

    /// The control: the deadline takes nothing away from a verdict that is on time.
    function test_deadline_aVerdictSettlesInTheLastSecond() public {
        uint256 yes = _submitted();
        uint256 no = _submitted();
        vm.warp(expiredAt - 1);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(yes, true);
        judge.relay(v, sig);
        assertEq(_status(yes), uint8(IACP.JobStatus.Completed));
        assertEq(usdc.balanceOf(provider), BUDGET);
        (v, sig) = _signed(no, false);
        judge.relay(v, sig);
        assertEq(_status(no), uint8(IACP.JobStatus.Rejected));
    }

    /// Both transactions in one block at the deadline: whichever comes first, the client is refunded.
    function test_deadline_theOrderInsideTheBlockDoesNotDecideWhoIsPaid() public {
        uint256 verdictFirst = _submitted();
        uint256 refundFirst = _submitted();
        vm.warp(expiredAt);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(verdictFirst, true);
        try judge.relay(v, sig) {} catch {}
        vm.prank(client);
        try escrow.claimRefund(verdictFirst) {} catch {}
        (v, sig) = _signed(refundFirst, true);
        vm.prank(client);
        try escrow.claimRefund(refundFirst) {} catch {}
        try judge.relay(v, sig) {} catch {}
        assertEq(_status(verdictFirst), _status(refundFirst), "the order of two transactions decided the job");
        assertEq(_status(verdictFirst), uint8(IACP.JobStatus.Expired));
        assertEq(usdc.balanceOf(provider), 0);
    }

    /// The published escrow lets a provider submit after expiry. Judge does not pay for that work.
    function test_deadline_workSubmittedAfterExpiryIsNotPaid() public {
        uint256 jobId = _funded();
        vm.warp(expiredAt + 1 hours);
        _submit(jobId);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, true);
        vm.expectRevert(SETTLEMENT_CLOSED);
        judge.relay(v, sig);
        _assertUntouched(jobId);
        _refundTheClient(jobId);
    }

    /// At any second, a verdict signed that second or the client's refund can settle submitted work: one of them, never
    /// both (a race) and never neither (money nobody can move).
    function testFuzz_deadline_atAnySecondExactlyOneSideCanSettle(uint256 t, bool pass, bool byTheSigner) public {
        uint256 jobId = _submitted();
        t = bound(t, block.timestamp, expiredAt + 365 days);
        vm.warp(t);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, pass);
        uint256 snap = vm.snapshotState();
        vm.prank(byTheSigner ? signer : anyone);
        (bool verdictSettles,) = address(judge).call(byTheSigner ? abi.encodeCall(judge.submitVerdict, (v, sig)) : abi.encodeCall(judge.relay, (v, sig)));
        vm.revertToState(snap);
        vm.prank(client);
        (bool refundSettles,) = address(escrow).call(abi.encodeCall(escrow.claimRefund, (jobId)));
        assertTrue(verdictSettles || refundSettles, "nobody can settle the job");
        assertFalse(verdictSettles && refundSettles, "both sides can settle the job");
    }
}

/// @notice The same deadline on the ERC-8183 authors' own implementation (erc-8183/base-contracts at 142e669, vendored
///         unchanged). That escrow opens the refund of submitted work one hour after expiredAt and keeps the hour for the
///         evaluator (EVALUATION_GRACE_PERIOD), so there a verdict settles until that hour ends.
contract SettlementDeadlineBaseLayoutTest is Test {
    bytes4 constant SETTLEMENT_CLOSED = bytes4(keccak256("SettlementClosed()"));
    uint256 constant BUDGET = 5_000_000;

    MockUSDC usdc;
    ERC8183 escrow;
    JudgeEvaluatorBaseLayout judge;

    uint256 signerKey = 0xA11CE;
    address client = makeAddr("client");
    address provider = makeAddr("provider");
    uint256 expiredAt;
    uint256 refundOpens;

    function setUp() public {
        vm.warp(1_800_000_000);
        usdc = new MockUSDC();
        address admin = makeAddr("admin");
        ERC8183 impl = new ERC8183();
        escrow = ERC8183(address(new ERC1967Proxy(address(impl), abi.encodeCall(ERC8183.initialize, (makeAddr("treasury"), admin)))));
        vm.prank(admin);
        escrow.setPaymentTokenAllowed(address(usdc), true);
        address[] memory signers = new address[](1);
        signers[0] = vm.addr(signerKey);
        judge = new JudgeEvaluatorBaseLayout(address(escrow), makeAddr("guardian"), signers);
        usdc.mint(client, 100e6);
        vm.prank(client);
        usdc.approve(address(escrow), type(uint256).max);
        expiredAt = block.timestamp + 1 days;
        refundOpens = expiredAt + escrow.EVALUATION_GRACE_PERIOD();
    }

    function _submitted() internal returns (uint256 jobId) {
        vm.prank(client);
        jobId = escrow.createJob(provider, address(judge), uint48(expiredAt), "job", address(0), 0);
        vm.prank(provider);
        escrow.setBudget(jobId, address(usdc), BUDGET, "");
        vm.prank(client);
        escrow.fund(jobId, address(usdc), BUDGET, "");
        vm.prank(provider);
        escrow.submit(jobId, keccak256("deliverable"), "");
    }

    function _signed(uint256 jobId, bool pass) internal view returns (JudgeEvaluatorBaseLayout.Verdict memory v, bytes memory sig) {
        v = JudgeEvaluatorBaseLayout.Verdict({jobId: jobId, criteriaHash: keccak256("criteria"), deliverable: keccak256("deliverable"),
            score: pass ? 100 : 20, threshold: 100, pass: pass, evidenceHash: keccak256("evidence"), timestamp: uint64(block.timestamp)});
        bytes32 structHash = keccak256(abi.encode(judge.VERDICT_TYPEHASH(), v.jobId, v.criteriaHash, v.deliverable, v.score,
            v.threshold, v.pass, v.evidenceHash, v.timestamp));
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(signerKey, keccak256(abi.encodePacked("\x19\x01", judge.DOMAIN_SEPARATOR(), structHash)));
        sig = abi.encodePacked(r, s, vv);
    }

    function _status(uint256 jobId) internal view returns (uint8) {
        return uint8(escrow.getJob(jobId).status);
    }

    /// The control: the hour the authors keep for the evaluator stays usable to its last second.
    function test_deadline_aVerdictSettlesDuringTheAuthorsGracePeriod() public {
        uint256 atExpiry = _submitted();
        uint256 lastSecond = _submitted();
        vm.warp(expiredAt);
        (JudgeEvaluatorBaseLayout.Verdict memory v, bytes memory sig) = _signed(atExpiry, true);
        judge.relay(v, sig);
        assertEq(_status(atExpiry), uint8(ERC8183.JobStatus.Completed));
        vm.warp(refundOpens - 1);
        (v, sig) = _signed(lastSecond, false);
        judge.relay(v, sig);
        assertEq(_status(lastSecond), uint8(ERC8183.JobStatus.Rejected));
    }

    function test_deadline_E4andG4_aLateVerdictIsRefusedOnceTheRefundOpens() public {
        for (uint256 i = 0; i < 2; i++) {
            vm.warp(1_800_000_000);
            uint256 jobId = _submitted();
            vm.warp(refundOpens - 10);
            (JudgeEvaluatorBaseLayout.Verdict memory v, bytes memory sig) = _signed(jobId, i == 0);
            vm.warp(refundOpens);
            vm.expectRevert(SETTLEMENT_CLOSED);
            judge.relay(v, sig);
            assertEq(_status(jobId), uint8(ERC8183.JobStatus.Submitted));
            vm.prank(client);
            escrow.claimRefund(jobId);
            assertEq(_status(jobId), uint8(ERC8183.JobStatus.Expired));
            assertEq(usdc.balanceOf(provider), 0);
        }
    }

    /// An escrow with this Job layout that offers no grace period opens its refund at expiredAt, so that is the deadline.
    function test_deadline_isExpiredAtWhereTheEscrowHasNoGracePeriod() public {
        uint256 jobId = _submitted();
        vm.mockCallRevert(address(escrow), abi.encodeWithSignature("EVALUATION_GRACE_PERIOD()"), "");
        vm.warp(expiredAt - 1);
        uint256 snap = vm.snapshotState();
        (JudgeEvaluatorBaseLayout.Verdict memory v, bytes memory sig) = _signed(jobId, true);
        judge.relay(v, sig);
        assertEq(_status(jobId), uint8(ERC8183.JobStatus.Completed));
        vm.revertToState(snap);
        vm.warp(expiredAt);
        (v, sig) = _signed(jobId, true);
        vm.expectRevert(SETTLEMENT_CLOSED);
        judge.relay(v, sig);
    }

    /// ethereum/ERCs#2439 would have this escrow name that time as settleBy(jobId). Where it does, the answer is used, whatever
    /// the period is called.
    function test_deadline_isTheTimeTheEscrowNames() public {
        uint256 jobId = _submitted();
        vm.mockCallRevert(address(escrow), abi.encodeWithSignature("EVALUATION_GRACE_PERIOD()"), "");
        vm.mockCall(address(escrow), abi.encodeWithSignature("settleBy(uint256)", jobId), abi.encode(refundOpens));
        uint256 start = vm.snapshotState();
        vm.warp(refundOpens - 1);
        (JudgeEvaluatorBaseLayout.Verdict memory v, bytes memory sig) = _signed(jobId, true);
        judge.relay(v, sig);
        assertEq(_status(jobId), uint8(ERC8183.JobStatus.Completed));
        vm.revertToState(start);
        vm.warp(refundOpens);
        (v, sig) = _signed(jobId, true);
        vm.expectRevert(SETTLEMENT_CLOSED);
        judge.relay(v, sig);
    }

    function testFuzz_deadline_atAnySecondExactlyOneSideCanSettle(uint256 t, bool pass) public {
        uint256 jobId = _submitted();
        t = bound(t, expiredAt - 2 hours, refundOpens + 2 hours);
        vm.warp(t);
        (JudgeEvaluatorBaseLayout.Verdict memory v, bytes memory sig) = _signed(jobId, pass);
        uint256 snap = vm.snapshotState();
        (bool verdictSettles,) = address(judge).call(abi.encodeCall(judge.relay, (v, sig)));
        vm.revertToState(snap);
        vm.prank(client);
        (bool refundSettles,) = address(escrow).call(abi.encodeCall(escrow.claimRefund, (jobId)));
        assertTrue(verdictSettles || refundSettles, "nobody can settle the job");
        assertFalse(verdictSettles && refundSettles, "both sides can settle the job");
    }
}

/// @notice The same deadline on an escrow that gives its evaluator longer than expiredAt and says until when:
///         settleBy(jobId), the view ethereum/ERCs#2439 asks for since 9c6e8dd. JudgeEvaluator asks for it, so one evaluator
///         serves both kinds of escrow, and it stops at expiredAt where there is no answer.
contract SettlementDeadlineSettleByTest is Test {
    bytes4 constant SETTLEMENT_CLOSED = bytes4(keccak256("SettlementClosed()"));
    uint256 constant BUDGET = 5_000_000;

    MockUSDC usdc;
    SpecEscrow escrow;
    JudgeEvaluator judge;

    uint256 signerKey = 0xA11CE;
    address client = makeAddr("client");
    address provider = makeAddr("provider");
    uint256 expiredAt;
    uint256 refundOpens;

    function setUp() public {
        vm.warp(1_800_000_000);
        usdc = new MockUSDC();
        expiredAt = block.timestamp + 1 days;
        refundOpens = expiredAt + 1 hours;
        _on(new LaterAndSaysSo(IERC20(address(usdc))));
    }

    function _on(SpecEscrow escrow_) internal {
        escrow = escrow_;
        address[] memory signers = new address[](1);
        signers[0] = vm.addr(signerKey);
        judge = new JudgeEvaluator(address(escrow), makeAddr("guardian"), signers);
        usdc.mint(client, 100e6);
        vm.prank(client);
        usdc.approve(address(escrow), type(uint256).max);
    }

    function _submitted() internal returns (uint256 jobId) {
        vm.startPrank(client);
        jobId = escrow.createJob(provider, address(judge), expiredAt, "job", address(0));
        escrow.setBudget(jobId, BUDGET, "");
        escrow.fund(jobId, BUDGET, "");
        vm.stopPrank();
        vm.prank(provider);
        escrow.submit(jobId, keccak256("deliverable"), "");
    }

    /// Relays a verdict signed now. True if it settled the job.
    function _rule(uint256 jobId, bool pass) internal returns (bool settled, bytes4 why) {
        JudgeEvaluator.Verdict memory v = JudgeEvaluator.Verdict({jobId: jobId, criteriaHash: keccak256("criteria"),
            deliverable: keccak256("deliverable"), score: pass ? 100 : 20, threshold: 100, pass: pass,
            evidenceHash: keccak256("evidence"), timestamp: uint64(block.timestamp)});
        bytes32 structHash = keccak256(abi.encode(judge.VERDICT_TYPEHASH(), v.jobId, v.criteriaHash, v.deliverable, v.score,
            v.threshold, v.pass, v.evidenceHash, v.timestamp));
        (uint8 vv, bytes32 r, bytes32 s) = vm.sign(signerKey, keccak256(abi.encodePacked("\x19\x01", judge.DOMAIN_SEPARATOR(), structHash)));
        bytes memory ret;
        (settled, ret) = address(judge).call(abi.encodeCall(judge.relay, (v, abi.encodePacked(r, s, vv))));
        if (!settled) why = bytes4(ret);
    }

    function _status(uint256 jobId) internal view returns (uint8) {
        return uint8(escrow.getJob(jobId).status);
    }

    /// A verdict settles at `last`, and one second later it is refused.
    function _assertTheLastSecondIs(uint256 last) internal {
        uint256 jobId = _submitted();
        uint256 start = vm.snapshotState();
        vm.warp(last);
        (bool settled,) = _rule(jobId, true);
        assertTrue(settled, "a verdict was refused in time");
        assertEq(usdc.balanceOf(provider), BUDGET);
        vm.revertToState(start);
        vm.warp(last + 1);
        bytes4 why;
        (settled, why) = _rule(jobId, true);
        assertFalse(settled, "a verdict settled too late");
        assertEq(why, SETTLEMENT_CLOSED);
        vm.revertToState(start);
    }

    function test_deadline_aVerdictSettlesUntilTheTimeTheEscrowNames() public {
        _assertTheLastSecondIs(refundOpens - 1);
    }

    function test_deadline_aNoSettlesInThatHourToo() public {
        uint256 jobId = _submitted();
        vm.warp(expiredAt);
        (bool settled,) = _rule(jobId, false);
        assertTrue(settled, "a no was refused in time");
        assertEq(_status(jobId), uint8(IACP.JobStatus.Rejected));
        assertEq(usdc.balanceOf(client), 100e6, "the client got the budget back");
    }

    function testFuzz_deadline_atAnySecondExactlyOneSideCanSettle(uint256 t, bool pass) public {
        uint256 jobId = _submitted();
        // Two hours around the hour in question. Over a whole year 256 tries would hardly ever land in it.
        vm.warp(bound(t, expiredAt - 2 hours, refundOpens + 2 hours));
        uint256 start = vm.snapshotState();
        (bool verdictSettles,) = _rule(jobId, pass);
        vm.revertToState(start);
        vm.prank(client);
        (bool refundSettles,) = address(escrow).call(abi.encodeCall(escrow.claimRefund, (jobId)));
        assertTrue(verdictSettles || refundSettles, "nobody can settle the job");
        assertFalse(verdictSettles && refundSettles, "both sides can settle the job");
    }

    /// It cannot know about an hour nobody told it of. Stopping early costs the provider that hour, never the client's refund.
    function test_deadline_isExpiredAtWhereTheEscrowDoesNotSay() public {
        _on(new LaterAndSilent(IERC20(address(usdc))));
        _assertTheLastSecondIs(expiredAt - 1);
    }

    /// settleBy is expiredAt or later. An earlier answer, or one that is not a single number, does not count.
    function test_deadline_isExpiredAtWhereTheAnswerMakesNoSense() public {
        bytes[4] memory answers = [abi.encode(uint256(0)), abi.encode(expiredAt - 1), bytes(""), abi.encode(refundOpens, refundOpens)];
        for (uint256 i = 0; i < answers.length; i++) {
            vm.mockCall(address(escrow), abi.encodeWithSignature("settleBy(uint256)"), answers[i]);
            _assertTheLastSecondIs(expiredAt - 1);
        }
    }
}
