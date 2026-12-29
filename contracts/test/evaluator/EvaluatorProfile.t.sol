// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./ERC8183EvaluatorProfile.sol";
import "./helpers/PlantedEvaluator.sol";
import "./helpers/ProofEvaluatorFixture.sol";
import "../../src/JudgeEvaluator.sol";

/// @notice Judge Protocol's evaluator: a verdict signed by the judge, relayed by anyone.
abstract contract JudgeProfile is ERC8183EvaluatorProfile {
    JudgeEvaluator internal judge;
    uint256 internal constant SIGNER_KEY = 0xA11CE;
    bytes32 internal constant CRITERIA = keccak256("evaluator profile criteria");

    function _evaluator() internal view override returns (address) {
        return address(judge);
    }

    function _agree(uint256 jobId) internal override {
        vm.prank(vm.addr(SIGNER_KEY));
        judge.registerCriteria(jobId, CRITERIA);
    }

    function _relay(uint256 jobId, bool pass, uint256 key) private {
        // Signed a second ago: a verdict that lands at the deadline was signed in time.
        JudgeEvaluator.Verdict memory v = JudgeEvaluator.Verdict({
            jobId: jobId,
            criteriaHash: CRITERIA,
            deliverable: DELIVERABLE,
            score: pass ? 100 : 0,
            threshold: 100,
            pass: pass,
            evidenceHash: keccak256("evaluator profile evidence"),
            timestamp: uint64(block.timestamp - 1)
        });
        bytes32 structHash = keccak256(
            abi.encode(
                judge.VERDICT_TYPEHASH(),
                v.jobId,
                v.criteriaHash,
                v.deliverable,
                v.score,
                v.threshold,
                v.pass,
                v.evidenceHash,
                v.timestamp
            )
        );
        (uint8 sv, bytes32 r, bytes32 s) =
            vm.sign(key, keccak256(abi.encodePacked("\x19\x01", judge.DOMAIN_SEPARATOR(), structHash)));
        vm.prank(stranger);
        try judge.relay(v, abi.encodePacked(r, s, sv)) {} catch {}
    }

    function _yes(uint256 jobId) internal override {
        _relay(jobId, true, SIGNER_KEY);
    }

    function _no(uint256 jobId) internal override {
        _relay(jobId, false, SIGNER_KEY);
    }

    function _forgedYes(uint256 jobId) internal override {
        _relay(jobId, true, 0xBAD);
    }

    function _moveTheBar(uint256 jobId) internal override {
        vm.prank(judge.owner());
        try judge.clearCriteria(jobId) {} catch {}
        vm.prank(vm.addr(SIGNER_KEY));
        try judge.registerCriteria(jobId, keccak256("a higher bar")) {} catch {}
    }

    function _collectFee() internal override {
        uint256 fee = usdc.balanceOf(address(judge)) - heldBefore;
        vm.prank(judge.owner());
        judge.withdraw(address(usdc), makeAddr("judge-treasury"), fee);
    }
}

/// @notice The evaluator in this repository. Runs on every plain `forge test`: it must pass every check.
contract EvaluatorProfileJudge is JudgeProfile {
    function _setUpTarget() internal virtual override returns (bool) {
        _deployEscrow();
        address[] memory signers = new address[](1);
        signers[0] = vm.addr(SIGNER_KEY);
        judge = new JudgeEvaluator(address(escrow), makeAddr("guardian"), signers);
        return true;
    }
}

/// @notice The same evaluator on an escrow whose platform takes 2% as well. Pavlo Tvardovskyi (pipavlo82) found that an
///         earlier version of these checks failed six jobs there that were paid in full.
contract EvaluatorProfileJudgeWithAPlatformFee is EvaluatorProfileJudge {
    function _setUpTarget() internal override returns (bool) {
        super._setUpTarget();
        escrow.setPlatformFee(200, makeAddr("platform"));
        return true;
    }
}

/// @notice The JudgeEvaluator deployed on Arc mainnet on 2026-09-28, with the live escrow it serves. It cannot be upgraded
///         and is older than the deadline check, so three deadline checks fail here:
///           ERC8183_CONFORMANCE=1 ARC_MAINNET_RPC=https://rpc.mainnet.arc.io forge test --match-contract EvaluatorProfileJudgeOnArcMainnet
contract EvaluatorProfileJudgeOnArcMainnet is JudgeProfile {
    address internal constant ARC_USDC = 0x3600000000000000000000000000000000000000;

    function _setUpTarget() internal override returns (bool) {
        string memory rpc = vm.envOr("ARC_MAINNET_RPC", string(""));
        if (!_measureDeployed() || bytes(rpc).length == 0) return false;
        vm.createSelectFork(rpc);
        assertEq(block.chainid, 5042, "ARC_MAINNET_RPC serves another chain");
        judge = JudgeEvaluator(0xC9de51A6b440D834D05e22d0D500F41Df1B56321);
        escrow = AgenticCommerce(address(judge.acp()));
        // A fork cannot move Arc's native USDC, so a standard ERC-20 stands in for it, as in test/ArcMainnetFork.t.sol.
        vm.etch(ARC_USDC, address(new MockUSDC()).code);
        usdc = MockUSDC(ARC_USDC);
        vm.prank(judge.owner());
        judge.setSigner(vm.addr(SIGNER_KEY), true);
        return true;
    }
}

struct VerifierEntry {
    uint32 lanes;
    uint32 outputSize;
    uint32 minVerifyGas;
    bytes32 adapterCodeHash;
    bytes32 targetCodeHash;
    bytes32 vkHash;
    bytes32 emptyLane;
}

struct JobTerms {
    bytes32 verifierId;
    bytes32 inputCommitment;
}

interface IProofEvaluator8183 {
    function registry() external view returns (address);
    function setTerms(address acp, uint256 jobId, JobTerms calldata t) external;
    function evaluate(
        address acp,
        uint256 jobId,
        VerifierEntry calldata e,
        address adapter,
        address target,
        uint256 verifyGas,
        bytes calldata output,
        bytes calldata proof
    ) external;
    function forfeit(address acp, uint256 jobId) external;
}

interface IVerifierEntries {
    function entry(bytes32 verifierId) external view returns (VerifierEntry memory);
}

/// @notice achemperety's ProofEvaluator8183 v3.2 as deployed on Base Sepolia: it completes a job when anyone presents a
///         valid zero-knowledge proof for the circuit and input the client named, and it never judges against the
///         provider. Its only no is forfeit, which only the provider can call.
///           ERC8183_CONFORMANCE=1 BASE_SEPOLIA_RPC=https://sepolia.base.org forge test --match-contract EvaluatorProfileProofEvaluator8183
contract EvaluatorProfileProofEvaluator8183 is ERC8183EvaluatorProfile {
    IProofEvaluator8183 internal constant EVALUATOR = IProofEvaluator8183(0x846F6B4Ec5f8B0E5EaF4bb3787eB30705fb391A7);
    address internal constant ADAPTER = 0xa9C6c1B20cdB80c3f1e25f4B9C6bD8a1a4a3Ef7E;
    address internal constant VERIFIER = 0x3D3B119859265B494Bcf2E7a3Aa0cE07EBe058cc;
    bytes32 internal constant SOLO = 0x40936d83e9f1a91879f4a738b1c0aceb68560c1a530bb28c2e2e17acedc00384;
    uint256 internal constant VERIFY_GAS = 1_000_000;

    function _setUpTarget() internal override returns (bool) {
        string memory rpc = vm.envOr("BASE_SEPOLIA_RPC", string(""));
        if (!_measureDeployed() || bytes(rpc).length == 0) return false;
        vm.createSelectFork(rpc);
        assertEq(block.chainid, 84532, "BASE_SEPOLIA_RPC serves another chain");
        assertGt(address(EVALUATOR).code.length, 0, "no evaluator at this address");
        _deployEscrow();
        return true;
    }

    function _evaluator() internal pure override returns (address) {
        return address(EVALUATOR);
    }

    function _agree(uint256 jobId) internal override {
        vm.prank(client);
        EVALUATOR.setTerms(address(escrow), jobId, JobTerms(SOLO, ProofEvaluatorFixture.INPUT_COMMITMENT));
    }

    function _present(uint256 jobId, bytes memory proof) private {
        VerifierEntry memory e = IVerifierEntries(EVALUATOR.registry()).entry(SOLO);
        vm.prank(stranger);
        try EVALUATOR.evaluate(
            address(escrow), jobId, e, ADAPTER, VERIFIER, VERIFY_GAS, ProofEvaluatorFixture.OUTPUT, proof
        ) {}
            catch {}
    }

    function _yes(uint256 jobId) internal override {
        _present(jobId, ProofEvaluatorFixture.PROOF);
    }

    function _forgedYes(uint256 jobId) internal override {
        bytes memory proof = ProofEvaluatorFixture.PROOF;
        proof[proof.length - 1] ^= 0x01;
        _present(jobId, proof);
    }

    function _no(uint256 jobId) internal override {
        vm.prank(provider);
        try EVALUATOR.forfeit(address(escrow), jobId) {} catch {}
    }

    function _moveTheBar(uint256 jobId) internal override {
        vm.prank(client);
        try EVALUATOR.setTerms(address(escrow), jobId, JobTerms(SOLO, keccak256("another input"))) {} catch {}
    }
}

/// @notice The checks checked. A small correct evaluator passes all ten, and each of ten planted mistakes is caught by
///         exactly the checks that should catch it.
contract EvaluatorProfileCatchesPlantedBugs is ERC8183EvaluatorProfile {
    PlantedEvaluator internal planted;
    uint256 internal constant SIGNER_KEY = 0xB0B;
    bytes32 internal constant BAR = keccak256("the agreed bar");

    function _setUpTarget() internal override returns (bool) {
        _deployEscrow();
        _plant(PlantedEvaluator.Bug.None);
        return true;
    }

    function _plant(PlantedEvaluator.Bug bug) private {
        planted = new PlantedEvaluator(escrow, vm.addr(SIGNER_KEY), bug);
    }

    function _evaluator() internal view override returns (address) {
        return address(planted);
    }

    function _agree(uint256 jobId) internal override {
        vm.prank(client);
        planted.setBar(jobId, BAR);
    }

    function _settle(uint256 jobId, bool yes, uint256 key) private {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, planted.digest(jobId, BAR, yes));
        vm.prank(stranger);
        try planted.settle(jobId, BAR, yes, abi.encodePacked(r, s, v)) {} catch {}
    }

    function _yes(uint256 jobId) internal override {
        _settle(jobId, true, SIGNER_KEY);
    }

    function _no(uint256 jobId) internal override {
        _settle(jobId, false, SIGNER_KEY);
    }

    function _forgedYes(uint256 jobId) internal override {
        _settle(jobId, true, 0xBAD);
    }

    function _moveTheBar(uint256 jobId) internal override {
        vm.prank(client);
        try planted.setBar(jobId, keccak256("a higher bar")) {} catch {}
    }

    function _collectFee() internal override {
        try planted.passOn(usdc, makeAddr("planted-treasury")) {} catch {}
    }

    /// The checks that fail when `bug` is planted, by name.
    function _caught(PlantedEvaluator.Bug bug) private returns (string memory names) {
        _plant(bug);
        bytes4[10] memory checks = [
            this.test_control_aYesPaysTheProvider.selector,
            this.test_control_aNoRefundsTheClient.selector,
            this.test_deadline_aYesSettlesInTheLastSecond.selector,
            this.test_deadline_aLateYesIsRefused.selector,
            this.test_deadline_aLateNoIsRefused.selector,
            this.test_deadline_theOrderInsideABlockDoesNotMatter.selector,
            this.test_aForgedYesChangesNothing.selector,
            this.test_aYesSentTooEarlyDoesNotUseUpTheJob.selector,
            this.test_theBarIsFixedOnceWorkIsDelivered.selector,
            this.test_theEvaluatorsFeeIsNotStuck.selector
        ];
        string[10] memory name =
            ["yes", "no", "last second", "late yes", "late no", "one block", "forged", "early", "bar", "fee"];
        for (uint256 i; i < checks.length; i++) {
            uint256 start = vm.snapshotState();
            (bool ok,) = address(this).call(abi.encodeWithSelector(checks[i]));
            vm.revertToState(start);
            if (!ok) names = bytes(names).length == 0 ? name[i] : string.concat(names, ", ", name[i]);
        }
    }

    function test_planted_aYesRefunds() public {
        assertEq(_caught(PlantedEvaluator.Bug.AYesRefunds), "yes, last second, forged, early, bar, fee");
    }

    function test_planted_aNoIsIgnored() public {
        assertEq(_caught(PlantedEvaluator.Bug.ANoIsIgnored), "no");
    }

    function test_planted_closesASecondEarly() public {
        assertEq(_caught(PlantedEvaluator.Bug.ClosesASecondEarly), "last second");
    }

    function test_planted_noDeadlineForAYes() public {
        assertEq(_caught(PlantedEvaluator.Bug.NoDeadlineForAYes), "late yes, one block");
    }

    function test_planted_noDeadlineForANo() public {
        assertEq(_caught(PlantedEvaluator.Bug.NoDeadlineForANo), "late no");
    }

    function test_planted_acceptsAnySigner() public {
        assertEq(_caught(PlantedEvaluator.Bug.AcceptsAnySigner), "forged");
    }

    function test_planted_aForgeryRejectsTheJob() public {
        assertEq(_caught(PlantedEvaluator.Bug.AForgeryRejectsTheJob), "forged");
    }

    function test_planted_anEarlyYesCounts() public {
        assertEq(_caught(PlantedEvaluator.Bug.AnEarlyYesCounts), "early");
    }

    function test_planted_theBarCanMove() public {
        assertEq(_caught(PlantedEvaluator.Bug.TheBarCanMove), "bar");
    }

    function test_planted_theFeeStays() public {
        assertEq(_caught(PlantedEvaluator.Bug.TheFeeStays), "fee");
    }

    function test_planted_nothingIsCaughtInACorrectEvaluator() public {
        assertEq(_caught(PlantedEvaluator.Bug.None), "");
    }

    /// Also found by Pavlo Tvardovskyi: where the fee ends up is the evaluator's business, as long as it does not stay stuck.
    function test_planted_nothingIsCaughtWhenTheFeeGoesOnAtOnce() public {
        assertEq(_caught(PlantedEvaluator.Bug.NoneAndTheFeeGoesOnAtOnce), "");
    }

    /// ProofEvaluator8183 hands its fee to the provider, who then has more than the escrow paid it.
    function test_planted_nothingIsCaughtWhenTheProviderGetsTheFee() public {
        assertEq(_caught(PlantedEvaluator.Bug.NoneAndTheProviderGetsTheFee), "");
    }

    /// A provider paid one unit short, or one unit left in the escrow, is not a paid job.
    function test_planted_aMissingUnitIsCaught() public {
        uint256 jobId = _delivered();
        _yes(jobId);
        this.assertPaid(jobId);
        uint256 paid = vm.snapshotState();
        vm.prank(provider);
        usdc.transfer(stranger, 1);
        vm.expectRevert();
        this.assertPaid(jobId);
        vm.revertToState(paid);
        usdc.mint(address(escrow), 1);
        vm.expectRevert();
        this.assertPaid(jobId);
    }

    function assertPaid(uint256 jobId) external view {
        _assertPaid(jobId, "not paid");
    }
}
