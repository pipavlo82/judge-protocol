// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../script/DeployKit.s.sol";

interface IErc8004Agents {
    function register(string calldata agentURI) external returns (uint256 agentId);
}

interface IErc8004Feedback {
    function readFeedback(uint256 agentId, address clientAddress, uint64 feedbackIndex)
        external
        view
        returns (int128 value, uint8 valueDecimals, string memory tag1, string memory tag2, bool isRevoked);
}

/// @notice Judge on Avalanche, on a fork of the chain: script/DeployKit.s.sol as it would run for real, with Circle's
///         native USDC as the escrow token and the ERC-8004 registries already deployed there. Nothing is mocked: the
///         paid jobs move the chain's own USDC, and the verdicts land in the chain's own ReputationRegistry.
///         Runs only when AVALANCHE_RPC is set, and skips otherwise. Either network works:
///           AVALANCHE_RPC=https://api.avax.network/ext/bc/C/rpc forge test --match-contract AvalancheFork -vv
///           AVALANCHE_RPC=https://api.avax-test.network/ext/bc/C/rpc forge test --match-contract AvalancheFork -vv
contract AvalancheForkTest is Test {
    uint256 constant C_CHAIN = 43114;
    uint256 constant FUJI = 43113;
    address constant USDC_C_CHAIN = 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E;
    address constant USDC_FUJI = 0x5425890298aed601595a70AB815c96711a31Bc65;
    address constant IDENTITY_C_CHAIN = 0x8004A169FB4a3325136EB29fA0ceB6D2e539a432;
    address constant IDENTITY_FUJI = 0x8004A818BFB912233c491871b3d84c89A494BD9e;

    uint256 constant BUDGET = 5e6; // 5 USDC
    bytes32 constant CRITERIA = keccak256("criteria");
    bytes32 constant DELIVERABLE = keccak256("deliverable");
    bytes32 constant EVIDENCE = keccak256("evidence");

    IERC20 usdc;
    AgenticCommerce escrow;
    JudgeEvaluator judge;
    JudgeReputationHookV2 hook;
    uint256 agentId;

    uint256 signerKey = 0xA11CE;
    address guardian = makeAddr("guardian");
    address client = makeAddr("client");
    address provider = makeAddr("provider");

    function setUp() public {
        string memory rpc = vm.envOr("AVALANCHE_RPC", string(""));
        if (bytes(rpc).length == 0) return;
        vm.createSelectFork(rpc);
        assertTrue(block.chainid == C_CHAIN || block.chainid == FUJI, "AVALANCHE_RPC must serve the C-Chain or Fuji");
        usdc = IERC20(block.chainid == C_CHAIN ? USDC_C_CHAIN : USDC_FUJI);

        vm.setEnv("KIT_CHAIN_ID", vm.toString(block.chainid));
        vm.setEnv("KIT_OWNER", vm.toString(DEFAULT_SENDER)); // the wallet a test broadcasts from
        vm.setEnv("KIT_GUARDIAN", vm.toString(guardian));
        vm.setEnv("KIT_SIGNER", vm.toString(vm.addr(signerKey)));
        vm.setEnv("KIT_TOKEN", vm.toString(address(usdc)));
        DeployKit.Deployed memory d = new DeployKit().run();
        escrow = AgenticCommerce(d.escrow);
        judge = JudgeEvaluator(d.judge);
        hook = JudgeReputationHookV2(d.hook);

        deal(address(usdc), client, 10 * BUDGET);
        vm.prank(client);
        usdc.approve(address(escrow), type(uint256).max);
        vm.startPrank(provider);
        agentId = IErc8004Agents(address(hook.identity())).register("ipfs://provider-agent-card");
        hook.linkAgent(agentId);
        vm.stopPrank();
    }

    modifier onFork() {
        vm.skip(address(judge) == address(0)); // reported as skipped, never as a pass, without AVALANCHE_RPC
        _;
    }

    function _submittedJob() internal returns (uint256 jobId) {
        vm.prank(client);
        jobId = escrow.createJob(provider, address(judge), block.timestamp + 1 days, "fork test job", address(hook));
        vm.prank(provider);
        escrow.setBudget(jobId, BUDGET, "");
        vm.prank(client);
        escrow.fund(jobId, "");
        assertEq(usdc.balanceOf(address(escrow)), BUDGET, "the escrow holds the budget");
        vm.prank(provider);
        escrow.submit(jobId, DELIVERABLE, "");
    }

    function _verdict(uint256 jobId, bool pass) internal view returns (JudgeEvaluator.Verdict memory) {
        return JudgeEvaluator.Verdict({
            jobId: jobId,
            criteriaHash: CRITERIA,
            deliverable: DELIVERABLE,
            score: pass ? 100 : 40,
            threshold: 100,
            pass: pass,
            evidenceHash: EVIDENCE,
            timestamp: uint64(block.timestamp)
        });
    }

    function _sign(JudgeEvaluator.Verdict memory v, bytes32 domainSeparator) internal view returns (bytes memory) {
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
        (uint8 vv, bytes32 r, bytes32 s) =
            vm.sign(signerKey, keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash)));
        return abi.encodePacked(r, s, vv);
    }

    function _rule(uint256 jobId, bool pass) internal {
        JudgeEvaluator.Verdict memory v = _verdict(jobId, pass);
        judge.relay(v, _sign(v, judge.DOMAIN_SEPARATOR()));
    }

    function _assertFeedback(int128 expectedValue, string memory expectedTag) internal view {
        (int128 value,, string memory tag1, string memory tag2,) =
            IErc8004Feedback(address(hook.reputation())).readFeedback(agentId, address(hook), 1);
        assertEq(value, expectedValue);
        assertEq(tag1, "judge-verdict");
        assertEq(tag2, expectedTag);
    }

    function testFork_theKitFindsTheChainsUsdcAndErc8004Registries() public onFork {
        assertEq(address(escrow.paymentToken()), address(usdc));
        assertEq(address(hook.identity()), block.chainid == C_CHAIN ? IDENTITY_C_CHAIN : IDENTITY_FUJI);
        assertTrue(escrow.whitelistedHooks(address(hook)));
    }

    function testFork_aPassPaysTheProviderAndIsWrittenToItsReputation() public onFork {
        _rule(_submittedJob(), true);
        assertEq(usdc.balanceOf(provider), BUDGET, "no fees, so the provider gets the whole budget");
        _assertFeedback(100, "pass");
    }

    function testFork_aRejectRefundsTheClientAndIsWrittenToTheProvidersReputation() public onFork {
        _rule(_submittedJob(), false);
        assertEq(usdc.balanceOf(client), 10 * BUDGET, "the whole budget comes back");
        assertEq(usdc.balanceOf(provider), 0);
        _assertFeedback(0, "reject");
    }

    function testFork_atTheDeadlineTheVerdictIsRefusedAndTheClientIsRefunded() public onFork {
        uint256 jobId = _submittedJob();
        vm.warp(escrow.getJob(jobId).expiredAt);
        JudgeEvaluator.Verdict memory v = _verdict(jobId, true);
        bytes memory sig = _sign(v, judge.DOMAIN_SEPARATOR());
        vm.expectRevert(JudgeEvaluator.SettlementClosed.selector);
        judge.relay(v, sig);
        escrow.claimRefund(jobId);
        assertEq(usdc.balanceOf(client), 10 * BUDGET);
    }

    // The same key signs for Judge on Arc, so a verdict signed there must be worth nothing here, even for a contract at
    // the same address.
    function testFork_aVerdictSignedForAnotherChainIsRefused() public onFork {
        uint256 jobId = _submittedJob();
        JudgeEvaluator.Verdict memory v = _verdict(jobId, true);
        uint256 here = block.chainid;
        vm.chainId(5042);
        bytes32 arcDomain = judge.DOMAIN_SEPARATOR();
        vm.chainId(here);
        bytes memory sig = _sign(v, arcDomain);
        vm.expectRevert(JudgeEvaluator.BadSignature.selector);
        judge.relay(v, sig);
        assertEq(usdc.balanceOf(address(escrow)), BUDGET, "the budget has not moved");
    }
}
