// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./ERC8183Conformance.sol";

interface IProbeHome {
    function probeLook(uint256 jobId) external view returns (bytes32);
}

/// @notice The hook these tests give to a job. It reports every call it gets, with what the job and the escrow's balance
///         looked like at that moment, and on request it refuses or calls the escrow back. It stays well under the gas
///         limits escrows give their hooks.
contract ProbeHook {
    event Called(bool before, uint256 jobId, bytes4 selector, bytes data, bytes32 look, uint256 gasAtStart);
    event CalledAnotherWay(bytes4 selector);

    IProbeHome private immutable home = IProbeHome(msg.sender);
    bool private refusesBefore;
    bool private refusesAfter;
    bool private callsBackBefore;
    address private target;
    bytes private payload;

    function refuse(bool before, bool after_) external {
        (refusesBefore, refusesAfter) = (before, after_);
    }

    function callBack(bool before, address target_, bytes calldata payload_) external {
        (callsBackBefore, target, payload) = (before, target_, payload_);
    }

    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id != 0xffffffff;
    }

    function beforeAction(uint256 jobId, bytes4 selector, bytes calldata data) external {
        _called(true, jobId, selector, data);
    }

    function afterAction(uint256 jobId, bytes4 selector, bytes calldata data) external {
        _called(false, jobId, selector, data);
    }

    function _called(bool before, uint256 jobId, bytes4 selector, bytes calldata data) private {
        uint256 gasAtStart = gasleft();
        bytes32 look; // stays zero where the escrow does not answer while it is in the middle of a call
        try home.probeLook(jobId) returns (bytes32 l) { look = l; } catch {}
        emit Called(before, jobId, selector, data, look, gasAtStart);
        require(!(before ? refusesBefore : refusesAfter), "refused by the hook of the test");
        if (target != address(0) && callsBackBefore == before) {
            (bool ok,) = target.call(payload);
            ok; // either answer is fine: the test looks at the money
        }
    }

    fallback() external {
        emit CalledAnotherWay(msg.sig);
    }
}

/// @notice The draft's optional hooks ("Hooks (OPTIONAL)" in its Specification section, and what its Security
///         Considerations say about them) as tests. They are counted apart from the core rules: an escrow without hooks is
///         "fully compliant with this specification", so for one that refuses, or never calls, the hook of these tests
///         they do not apply. They run only when asked for:
///           ERC8183_CONFORMANCE=1 ERC8183_HOOKS=1 forge test --match-path 'test/conformance/*' -vv
///         Hooks.t.sol checks the tests: it plants single mistakes in an escrow written from the draft.
abstract contract ERC8183Hooks is ERC8183Conformance {
    using stdStorage for StdStorage;

    struct Seen {
        bool before;
        uint256 jobId;
        bytes4 selector;
        bytes data;
        bytes32 look;
        uint256 gasAtStart;
    }

    /// The hookable calls, by number: 0 setProvider, 1 setBudget, 2 fund, 3 submit, 4 complete, 5 reject.
    uint256 private constant CALLS = 6;
    bytes private constant OPT = "optParams are for the hook only, the core has to pass them on as they are";

    ProbeHook internal probe;
    bool internal surveyed;
    bool[6] private calledBefore;
    bool[6] private calledAfter;
    string private whyNot; // why these tests do not apply to this escrow; empty if they do

    function _hooksEnabled() internal view virtual returns (bool) {
        return vm.envOr("ERC8183_HOOKS", false);
    }

    modifier hooks() {
        vm.skip(!ready || !_hooksEnabled());
        if (!surveyed) _survey();
        if (bytes(whyNot).length != 0) _notApplicable(whyNot);
        _;
    }

    function _notApplicable(string memory why) internal virtual {
        vm.skip(true, why);
    }

    /// Override this for an escrow that is known to have no hooks. From the outside, one that has none and one that only takes
    /// hooks it knows look the same: both refuse the hook of these tests.
    function _hasNoHooks() internal view virtual returns (bool) {
        return false;
    }

    // ───────────── attaching the hook ─────────────

    /// "Implementations MAY maintain an allowlist or registry of audited hook contracts." Where it is the reference code's
    /// whitelistedHooks, this puts the hook of the tests on it. Override it for another kind of list.
    function _admitHook(address hook) internal virtual {
        (bool ok, bytes memory ret) = _escrow().staticcall(abi.encodeWithSignature("whitelistedHooks(address)", hook));
        if (!ok || ret.length != 32 || abi.decode(ret, (uint256)) != 0) return;
        stdstore.target(_escrow()).sig("whitelistedHooks(address)").with_key(hook).checked_write(true);
    }

    /// Gives every new job the hook of the tests, and finds out which of the six calls reach it.
    function _survey() internal {
        surveyed = true;
        delete whyNot;
        delete calledBefore;
        delete calledAfter;
        if (_hasNoHooks()) {
            whyNot = "this escrow has no hooks";
            return;
        }
        jobHook = address(0);
        bytes32 without = keccak256(_createJobData(provider, evaluator, block.timestamp + LIFETIME));
        probe = new ProbeHook();
        jobHook = address(probe);
        if (keccak256(_createJobData(provider, evaluator, block.timestamp + LIFETIME)) == without) {
            whyNot = "createJob takes no hook here";
            return;
        }
        _admitHook(address(probe));

        uint256 start = vm.snapshotState();
        (bool created,) = _call(client, _createJobData(provider, evaluator, block.timestamp + LIFETIME));
        (bool played, bytes memory ret) = address(this).call(abi.encodeCall(this.probeCalls, ()));
        vm.revertToState(start);
        if (!created) {
            whyNot = "not measured: createJob refuses the hook of the test";
        } else if (!played) {
            whyNot = "not measured: no job gets through with the hook of the test";
        } else {
            bool any;
            (any, calledBefore, calledAfter) = abi.decode(ret, (bool, bool[6], bool[6]));
            if (!any) whyNot = "the hook is stored and never called: a kernel without hooks, which the draft allows";
        }
    }

    /// Plays each hookable call once and says which ones reached the hook. Called by _survey, which undoes it.
    function probeCalls() external returns (bool any, bool[6] memory b, bool[6] memory a) {
        for (uint256 which = 0; which < CALLS; which++) {
            (bool offered, uint256 jobId) = _ready(which);
            if (!offered) continue;
            (address actor, bytes memory data) = _step(which, jobId);
            vm.recordLogs();
            _must(actor, data, _name(which));
            Vm.Log[] memory logs = vm.getRecordedLogs();
            for (uint256 i = 0; i < logs.length; i++) any = any || logs[i].emitter == address(probe);
            Seen[] memory seen = _seen(logs);
            for (uint256 i = 0; i < seen.length; i++) {
                if (seen[i].before) b[which] = true;
                else a[which] = true;
            }
        }
    }

    /// What the hook is shown: the job and the money in the escrow, in one word.
    function probeLook(uint256 jobId) external view returns (bytes32) {
        return _look(jobId);
    }

    function _look(uint256 jobId) private view returns (bytes32) {
        return keccak256(abi.encode(_job(jobId), _bal(_escrow())));
    }

    function _name(uint256 which) private pure returns (string memory) {
        return ["setProvider", "setBudget", "fund", "submit", "complete", "reject"][which];
    }

    /// A job for which the call is the next step. Not offered: a job without a provider, where createJob wants one.
    function _ready(uint256 which) private returns (bool offered, uint256 jobId) {
        if (which == 0) {
            bytes memory ret;
            (offered, ret) = _call(client, _createJobData(address(0), evaluator, block.timestamp + LIFETIME));
            return (offered, offered ? abi.decode(ret, (uint256)) : 0);
        }
        if (which == 1) return (true, _open());
        if (which == 2) {
            jobId = _budgeted();
            _giveTokens(client, BUDGET);
            return (true, jobId);
        }
        return (true, which == 3 ? _funded() : _submitted());
    }

    function _step(uint256 which, uint256 jobId) private view returns (address actor, bytes memory data) {
        if (which == 0) return (client, _setProviderData(jobId, provider));
        if (which == 1) return (provider, _setBudgetData(jobId, BUDGET));
        if (which == 2) return (client, _fundData(jobId, BUDGET));
        if (which == 3) return (provider, _submitData(jobId, DELIVERABLE));
        return (evaluator, which == 4 ? _completeData(jobId, REASON) : _rejectData(jobId, REASON));
    }

    /// What the hook reported in these logs, in order.
    function _seen(Vm.Log[] memory logs) private view returns (Seen[] memory seen) {
        uint256 n;
        for (uint256 i = 0; i < logs.length; i++) if (_isCall(logs[i])) n++;
        seen = new Seen[](n);
        n = 0;
        for (uint256 i = 0; i < logs.length; i++) {
            if (!_isCall(logs[i])) continue;
            Seen memory s;
            (s.before, s.jobId, s.selector, s.data, s.look, s.gasAtStart) =
                abi.decode(logs[i].data, (bool, uint256, bytes4, bytes, bytes32, uint256));
            seen[n++] = s;
        }
    }

    function _isCall(Vm.Log memory log_) private view returns (bool) {
        return log_.emitter == address(probe) && log_.topics[0] == ProbeHook.Called.selector;
    }

    // ───────────── "the core contract SHALL call hook.beforeAction(...) and hook.afterAction(...) around each hookable function" ─────────────

    function test_hooks_setProvider_isCalledAround() public hooks { _around(0); }
    function test_hooks_setBudget_isCalledAround() public hooks { _around(1); }
    function test_hooks_fund_isCalledAround() public hooks { _around(2); }
    function test_hooks_submit_isCalledAround() public hooks { _around(3); }
    function test_hooks_complete_isCalledAround() public hooks { _around(4); }
    function test_hooks_reject_isCalledAround() public hooks { _around(5); }

    /// "Before hooks are called before the core logic executes." "After hooks are called after the core logic completes
    /// (including state changes and token transfers)." So the first one still finds the job as it was, and the second one
    /// finds it as the call leaves it.
    function _around(uint256 which) private {
        (bool offered, uint256 jobId) = _ready(which);
        if (!offered) _notApplicable(NO_LATER_PROVIDER);
        (address actor, bytes memory data) = _step(which, jobId);
        bytes32 was = _look(jobId);
        vm.recordLogs();
        _must(actor, data, _name(which));
        Seen[] memory seen = _seen(vm.getRecordedLogs());

        uint256 before;
        for (uint256 i = 0; i < seen.length; i++) if (seen[i].before) before++;
        assertTrue(seen.length != 0, "the hook is not called");
        assertTrue(before != 0, "beforeAction is not called");
        assertTrue(before != seen.length, "afterAction is not called");
        assertTrue(seen.length == 2, "the hook is called more than once before or after");
        assertTrue(seen[0].before, "afterAction comes first");
        for (uint256 i = 0; i < 2; i++) {
            assertTrue(seen[i].jobId == jobId, "the hook gets another job id");
            assertTrue(seen[i].selector == bytes4(data), "the hook gets another function's selector");
        }
        assertTrue(seen[0].look == 0 || seen[0].look == was, "beforeAction comes after the job has changed");
        assertTrue(seen[1].look == 0 || seen[1].look == _look(jobId), "afterAction comes before the call is done");
    }

    // ───────────── "The data parameter passed to hooks contains the core function's parameters ... The encoding per selector" ─────────────

    function test_hooks_setProvider_data() public hooks { _dataIsTheListed(0); }
    function test_hooks_setBudget_data() public hooks { _dataIsTheListed(1); }
    function test_hooks_fund_data() public hooks { _dataIsTheListed(2); }
    function test_hooks_submit_data() public hooks { _dataIsTheListed(3); }
    function test_hooks_complete_data() public hooks { _dataIsTheListed(4); }
    function test_hooks_reject_data() public hooks { _dataIsTheListed(5); }

    function _listed(uint256 which, bytes memory opt) private view returns (bytes memory) {
        if (which == 0) return abi.encode(provider, opt);
        if (which == 1) return abi.encode(BUDGET, opt);
        if (which == 2) return opt;
        return abi.encode(which == 3 ? DELIVERABLE : REASON, opt);
    }

    /// A hook decodes these bytes, so one written for another encoding reverts, and the call with it.
    function _dataIsTheListed(uint256 which) private {
        if (!calledBefore[which] && !calledAfter[which]) _notApplicable("the hook is not called here");
        (, uint256 jobId) = _ready(which);
        (, bytes memory bare) = _step(which, jobId);
        optParams = OPT;
        (address actor, bytes memory data) = _step(which, jobId);
        bool takesOpt = keccak256(data) != keccak256(bare); // optParams is optional in every call
        vm.recordLogs();
        _must(actor, data, string.concat(_name(which), " with optParams"));
        Seen[] memory seen = _seen(vm.getRecordedLogs());
        for (uint256 i = 0; i < seen.length; i++) {
            if (keccak256(seen[i].data) == keccak256(_listed(which, takesOpt ? OPT : bytes("")))) continue;
            bool callerFirst = bytes32(seen[i].data) == bytes32(uint256(uint160(actor)));
            assertTrue(false, callerFirst ? "the caller comes first, the draft lists no caller" : "not the encoding the draft lists");
        }
    }

    // ───────────── refusing ─────────────

    /// "A before hook MAY revert to block the action."
    function test_hooks_aRefusalBeforeStopsTheCall() public hooks { _refusals(true); }

    /// "An after hook MAY ... revert to roll back the entire transaction."
    function test_hooks_aRefusalAfterUndoesTheCall() public hooks { _refusals(false); }

    function _refusals(bool before) private {
        bool any;
        for (uint256 which = 0; which < CALLS; which++) {
            if (!(before ? calledBefore[which] : calledAfter[which])) continue;
            any = true;
            uint256 start = vm.snapshotState();
            (, uint256 jobId) = _ready(which);
            (address actor, bytes memory data) = _step(which, jobId);
            probe.refuse(before, !before);
            assertTrue(_fails(actor, data), string.concat(_name(which), " goes through although the hook refuses it"));
            vm.revertToState(start);
        }
        if (!any) _notApplicable("the hook is not called here");
    }

    // ───────────── the way out ─────────────

    /// "If job.hook == address(0), the core contract SHALL skip hook calls and execute normally."
    function test_hooks_aJobWithoutAHookWorks() public hooks {
        jobHook = address(0);
        assertFalse(_fails(client, _createJobData(provider, evaluator, block.timestamp + LIFETIME)), "a job without a hook is refused");
        uint256 jobId = _submitted();
        _must(evaluator, _completeData(jobId, REASON), "complete by the evaluator");
        assertEq(uint8(_status(jobId)), uint8(Status.Completed), "status Completed");
    }

    /// claimRefund "SHALL NOT be hookable", "so that refunds after expiry cannot be blocked by a malicious hook".
    function test_hooks_claimRefund_isNeverHooked() public hooks {
        uint256 jobId = _funded();
        vm.warp(_job(jobId).expiredAt);
        uint256 start = vm.snapshotState();
        probe.refuse(true, true);
        assertFalse(_fails(client, _claimRefundData(jobId)), "a hook can block the refund");
        vm.revertToState(start);
        vm.recordLogs();
        _must(client, _claimRefundData(jobId), "claimRefund at expiredAt");
        assertTrue(_seen(vm.getRecordedLogs()).length == 0, "claimRefund calls the hook");
    }

    // ───────────── what a hook must not be able to do ─────────────

    /// "Functions that transfer tokens SHALL be protected (e.g. reentrancy guard)." From expiredAt on a verdict and the
    /// refund can both be open, so a hook that asks for the refund in the middle of a verdict gets a job paid twice,
    /// unless the escrow is protected. Another client's money is in the escrow to pay the second time.
    function test_hooks_reentry_aJobIsPaidOnce() public hooks {
        if (!calledBefore[4] && !calledAfter[4] && !calledBefore[5] && !calledAfter[5]) _notApplicable("the hook is not called here");
        _bystander();
        uint256 jobId = _submitted();
        vm.warp(_settleBy(jobId));
        uint256 held = _bal(_escrow());
        for (uint256 i = 0; i < 4; i++) {
            uint256 start = vm.snapshotState();
            probe.callBack(i % 2 == 0, _escrow(), _claimRefundData(jobId));
            _call(evaluator, i < 2 ? _completeData(jobId, REASON) : _rejectData(jobId, REASON));
            assertTrue(_bal(_escrow()) + BUDGET >= held, "a hook got one job paid twice");
            vm.revertToState(start);
        }
    }

    /// "implementations MUST NOT allow hooks to modify core escrow state directly."
    function test_hooks_theHookHasNoPowers() public hooks {
        (bool offered, uint256 unassigned) = _ready(0);
        if (offered) _powerless(unassigned, _setProviderData(unassigned, address(probe)), "choose the provider");
        uint256 open = _budgeted();
        _powerless(open, _setBudgetData(open, BUDGET * 2), "set the budget");
        _powerless(open, _rejectData(open, REASON), "reject an Open job");
        uint256 funded = _funded();
        _powerless(funded, _submitData(funded, DELIVERABLE), "submit");
        _powerless(funded, _rejectData(funded, REASON), "reject a Funded job");
        uint256 submitted = _submitted();
        _powerless(submitted, _completeData(submitted, REASON), "complete a job");
        _powerless(submitted, _rejectData(submitted, REASON), "reject submitted work");
    }

    function _powerless(uint256 jobId, bytes memory data, string memory what) private {
        bytes32 was = _look(jobId);
        _call(address(probe), data);
        assertTrue(_look(jobId) == was, string.concat("the hook itself can ", what));
    }

    /// "Implementations SHOULD impose a gas limit on hook calls." With one, the hook gets the same gas however much the
    /// caller sends along.
    function test_should_hooks_theirGasIsLimited() public hooks {
        uint256 which;
        while (!calledBefore[which] && !calledAfter[which]) if (++which == CALLS) _notApplicable("the hook is not called here");
        (, uint256 jobId) = _ready(which);
        uint256 start = vm.snapshotState();
        Seen[] memory little = _seenWithGas(which, jobId, 15_000_000);
        vm.revertToState(start);
        Seen[] memory much = _seenWithGas(which, jobId, 30_000_000);
        for (uint256 i = 0; i < much.length; i++) {
            assertTrue(much[i].gasAtStart < little[i].gasAtStart + 1_000_000, "the hook gets nearly all the gas the caller sends");
        }
    }

    function _seenWithGas(uint256 which, uint256 jobId, uint256 gas_) private returns (Seen[] memory) {
        (address actor, bytes memory data) = _step(which, jobId);
        vm.recordLogs();
        vm.prank(actor);
        (bool ok,) = _escrow().call{gas: gas_}(data);
        assertTrue(ok, string.concat("this call must succeed: ", _name(which)));
        return _seen(vm.getRecordedLogs());
    }
}
