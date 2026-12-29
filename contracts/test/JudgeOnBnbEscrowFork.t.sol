// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "../src/JudgeEvaluator.sol";
import "../src/JudgeReputationHookV2.sol";
import "../src/interfaces/IBnbCommerce.sol";

interface IRegisterAgent {
    function register(string calldata agentURI) external returns (uint256 agentId);
}

interface IReadReputation {
    function getSummary(uint256 agentId, address[] calldata clients, string calldata tag1, string calldata tag2)
        external
        view
        returns (uint64 count, int128 value, uint8 decimals);
}

/// @notice The evaluator and the reputation hook Judge runs on Arc, on BNB Chain's LIVE ERC-8183 escrow and the ERC-8004
///         registries of the same chain (BSC mainnet, 56), on a local fork: nothing is sent to the chain. There is no router,
///         no policy and nothing to whitelist here. A job names the evaluator and the hook when it is created, and that is
///         all. The escrow follows the draft's text about hooks, which the hook has to read (see HookData). Runs only when
///         BSC_RPC is set, and skips otherwise:
///           BSC_RPC=https://bsc-dataseed.bnbchain.org forge test --match-contract JudgeOnBnbEscrowFork -vv
contract JudgeOnBnbEscrowFork is Test {
    address constant ESCROW = 0xEa4DAa3100A767e86FDed867729ae7446476EBA6;
    address constant IDENTITY = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;
    address constant REPUTATION = 0x8004BAa17C55a88189AE136b182e5fdA19dE9b63;

    IBnbCommerce escrow = IBnbCommerce(ESCROW);
    IERC20 token;
    JudgeEvaluator judge;
    JudgeReputationHookV2 hook;
    uint256 agent;
    bool forked;

    uint256 signerKey = 0xA11CE;
    address client = makeAddr("client");
    address provider = makeAddr("provider");
    address relayer = makeAddr("relayer");

    uint256 constant BUDGET = 5e18; // the escrow's default token has 18 decimals
    bytes32 constant CRITERIA = keccak256("criteria-json-v1");
    bytes32 constant DELIVERABLE = keccak256("the work");
    bytes32 constant EVIDENCE = keccak256("verdict-core-json");

    function setUp() public {
        string memory rpc = vm.envOr("BSC_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        assertEq(block.chainid, 56, "BSC_RPC serves another chain");
        forked = true;

        (bool ok, bytes memory ret) = ESCROW.staticcall(abi.encodeWithSignature("paymentToken()"));
        require(ok, "paymentToken()");
        token = IERC20(abi.decode(ret, (address)));

        address[] memory signers = new address[](1);
        signers[0] = vm.addr(signerKey);
        judge = new JudgeEvaluator(ESCROW, makeAddr("guardian"), signers);
        hook = new JudgeReputationHookV2(ESCROW, address(judge), IDENTITY, REPUTATION);

        vm.startPrank(provider);
        agent = IRegisterAgent(IDENTITY).register("ipfs://provider-agent-card");
        hook.linkAgent(agent);
        vm.stopPrank();

        deal(address(token), client, 100e18);
        vm.prank(client);
        token.approve(ESCROW, type(uint256).max);
    }

    function _submittedJob() internal returns (uint256 jobId) {
        vm.prank(client);
        jobId = escrow.createJob(provider, address(judge), block.timestamp + 2 days, "a job", address(hook));
        vm.prank(provider);
        escrow.setBudget(jobId, BUDGET, "");
        vm.prank(client);
        escrow.fund(jobId, BUDGET, "");
        vm.prank(provider);
        escrow.submit(jobId, DELIVERABLE, "");
    }

    function _signed(uint256 jobId, bool pass) internal view returns (JudgeEvaluator.Verdict memory v, bytes memory sig) {
        v = JudgeEvaluator.Verdict({
            jobId: jobId, criteriaHash: CRITERIA, deliverable: DELIVERABLE, score: pass ? 100 : 20, threshold: 100,
            pass: pass, evidenceHash: EVIDENCE, timestamp: uint64(block.timestamp)
        });
        bytes32 body = keccak256(
            abi.encode(
                judge.VERDICT_TYPEHASH(), v.jobId, v.criteriaHash, v.deliverable, v.score, v.threshold, v.pass,
                v.evidenceHash, v.timestamp
            )
        );
        (uint8 vv, bytes32 r, bytes32 s) =
            vm.sign(signerKey, keccak256(abi.encodePacked("\x19\x01", judge.DOMAIN_SEPARATOR(), body)));
        sig = abi.encodePacked(r, s, vv);
    }

    function _relay(uint256 jobId, bool pass) internal {
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, pass);
        vm.prank(relayer);
        judge.relay(v, sig);
    }

    function _record() internal view returns (uint64 count, int128 value) {
        address[] memory clients = new address[](1);
        clients[0] = address(hook);
        (count, value,) = IReadReputation(REPUTATION).getSummary(agent, clients, "judge-verdict", "");
    }

    function _platformFee() internal view returns (uint256) {
        (bool ok, bytes memory ret) = ESCROW.staticcall(abi.encodeWithSignature("platformFeeBP()"));
        require(ok, "platformFeeBP()");
        return (BUDGET * abi.decode(ret, (uint256))) / 10_000;
    }

    function test_aPassPaysTheProviderAndGoesOnTheAgentsRecord() public {
        vm.skip(!forked);
        uint256 jobId = _submittedJob();
        (bool attributed, uint256 agentId) = hook.jobAgent(jobId);
        assertTrue(attributed && agentId == agent, "funding ties the job to the provider's agent");
        _relay(jobId, true);
        assertEq(uint8(escrow.getJob(jobId).status), uint8(IBnbCommerce.JobStatus.Completed));
        assertEq(token.balanceOf(provider), BUDGET - _platformFee(), "paid, minus the escrow's own fee");
        (uint64 count, int128 value) = _record();
        assertEq(count, 1);
        assertEq(value, 100);
    }

    function test_aRejectRefundsTheClientAndGoesOnTheAgentsRecord() public {
        vm.skip(!forked);
        uint256 jobId = _submittedJob();
        _relay(jobId, false);
        assertEq(uint8(escrow.getJob(jobId).status), uint8(IBnbCommerce.JobStatus.Rejected));
        assertEq(token.balanceOf(client), 100e18, "refunded in full");
        (uint64 count, int128 value) = _record();
        assertEq(count, 1);
        assertEq(value, 0);
    }

    /// The live escrow takes a verdict after expiredAt too, while the refund is already open. The evaluator does not.
    function test_aVerdictAfterTheDeadlineIsRefused_andTheClientIsRefunded() public {
        vm.skip(!forked);
        uint256 jobId = _submittedJob();
        vm.warp(block.timestamp + 2 days);
        (JudgeEvaluator.Verdict memory v, bytes memory sig) = _signed(jobId, true);
        vm.expectRevert(JudgeEvaluator.SettlementClosed.selector);
        judge.relay(v, sig);
        escrow.claimRefund(jobId);
        assertEq(token.balanceOf(client), 100e18, "refunded in full");
        (uint64 count,) = _record();
        assertEq(count, 0, "an expired job says nothing about the work");
    }
}
