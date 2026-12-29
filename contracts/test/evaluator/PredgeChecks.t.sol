// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {EvaluatorChecks} from "./vendor/predge/EvaluatorChecks.sol";
import "../conformance/reference/AgenticCommerce.sol";
import "../../src/JudgeEvaluator.sol";
import "../../src/mocks/MockUSDC.sol";

/// @notice Another team's checks on this repository's evaluator: Predge's 14 (predgeAI/evaluator-checks at 94bf60f, MIT,
///         unchanged). They look at what a verdict is bound to: the job, the chain, the evaluator, the outcome, and who
///         signed it. Ours (ERC8183EvaluatorProfile) look at when a verdict may settle. Three do not apply here and skip: a
///         delivery is one hash and not a list of items, and this evaluator has no dispute.
contract PredgeChecksOnJudgeEvaluator is EvaluatorChecks {
    uint256 private constant PRICE = 1_000_000;
    uint256 private constant SIGNER_KEY = 0xA11CE;
    uint256 private constant STRANGER_KEY = 0xBAD;
    uint256 private constant PROVIDER_KEY = 0xB0B;

    AgenticCommerce private escrow;
    MockUSDC private usdc;
    JudgeEvaluator private judge;
    address private client = makeAddr("client");
    address private provider = vm.addr(PROVIDER_KEY);

    function setUp() public {
        vm.warp(1_790_000_000);
        usdc = new MockUSDC();
        bytes memory init = abi.encodeCall(AgenticCommerce.initialize, (address(usdc), makeAddr("treasury")));
        escrow = AgenticCommerce(address(new ERC1967Proxy(address(new AgenticCommerce()), init)));
        judge = _judgeSignedBy(vm.addr(SIGNER_KEY));
    }

    function _judgeSignedBy(address signer) private returns (JudgeEvaluator) {
        address[] memory signers = new address[](1);
        signers[0] = signer;
        return new JudgeEvaluator(address(escrow), makeAddr("guardian"), signers);
    }

    function _open(JudgeEvaluator evaluator) private returns (uint256 id) {
        vm.prank(client);
        id = escrow.createJob(provider, address(evaluator), block.timestamp + 2 days, "predge checks", address(0));
        vm.prank(provider);
        escrow.setBudget(id, PRICE, "");
        usdc.mint(client, PRICE);
        vm.startPrank(client);
        usdc.approve(address(escrow), PRICE);
        escrow.fund(id, "");
        vm.stopPrank();
    }

    /// A verdict and its signature. What is relayed can differ from what was signed.
    function _signed(JudgeEvaluator evaluator, uint256 key, uint256 id, bool signedPass, bool relayedPass)
        private
        view
        returns (bytes memory)
    {
        JudgeEvaluator.Verdict memory v = JudgeEvaluator.Verdict({
            jobId: id,
            criteriaHash: keccak256("criteria"),
            deliverable: keccak256("the same work for every job"),
            score: signedPass ? 100 : 0,
            threshold: 100,
            pass: signedPass,
            evidenceHash: keccak256("evidence"),
            timestamp: uint64(block.timestamp)
        });
        bytes32 digest = keccak256(
            abi.encodePacked("\x19\x01", evaluator.DOMAIN_SEPARATOR(), keccak256(abi.encode(evaluator.VERDICT_TYPEHASH(), v)))
        );
        (uint8 sv, bytes32 r, bytes32 s) = vm.sign(key, digest);
        (v.pass, v.score) = (relayedPass, relayedPass ? 100 : 0);
        return abi.encode(v, abi.encodePacked(r, s, sv));
    }

    function _relay(JudgeEvaluator evaluator, bytes memory proof) private returns (bool ok) {
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = abi.decode(proof, (JudgeEvaluator.Verdict, bytes));
        vm.prank(makeAddr("anyone"));
        (ok,) = address(evaluator).call(abi.encodeCall(evaluator.relay, (v, sig)));
    }

    // ───────────── what their checks ask of an adapter ─────────────

    function _newJob() internal override returns (uint256) {
        return _open(judge);
    }

    function _price() internal pure override returns (uint256) {
        return PRICE;
    }

    function _client() internal view override returns (address) {
        return client;
    }

    function _provider() internal view override returns (address) {
        return provider;
    }

    function _moneyOf(address who) internal view override returns (uint256) {
        return usdc.balanceOf(who);
    }

    function _delivery(uint256) internal pure override returns (bytes memory) {
        return abi.encode(keccak256("the same work for every job"));
    }

    function _deliver(uint256 id, bytes memory delivery) internal override returns (bool ok) {
        vm.prank(provider);
        (ok,) = address(escrow).call(abi.encodeCall(escrow.submit, (id, abi.decode(delivery, (bytes32)), "")));
    }

    function _proof(uint256 id) internal view override returns (bytes memory) {
        return _signed(judge, SIGNER_KEY, id, true, true);
    }

    function _forgedProof(uint256 id) internal view override returns (bytes memory) {
        return _signed(judge, STRANGER_KEY, id, true, true);
    }

    function _pay(uint256, bytes memory proof) internal override returns (bool) {
        return _relay(judge, proof);
    }

    function _settleAfterSilence(uint256 id) internal override returns (bool ok) {
        vm.warp(escrow.getJob(id).expiredAt);
        vm.prank(client);
        (ok,) = address(escrow).call(abi.encodeCall(escrow.claimRefund, (id)));
    }

    function _fromOtherInstance(uint256 id) internal override returns (bool, bytes memory, bytes memory) {
        return (true, _delivery(id), _signed(_judgeSignedBy(vm.addr(SIGNER_KEY)), SIGNER_KEY, id, true, true));
    }

    function _refundProofUsedToPay(uint256 id) internal view override returns (bool, bytes memory) {
        return (true, _signed(judge, SIGNER_KEY, id, false, true));
    }

    /// As in their own example: a job whose provider holds the key that signs the verdict.
    function _providerJudgesItself() internal override returns (bool) {
        JudgeEvaluator own = _judgeSignedBy(provider);
        uint256 id = _open(own);
        _deliver(id, _delivery(id));
        _relay(own, _signed(own, PROVIDER_KEY, id, true, true));
        return true;
    }
}
