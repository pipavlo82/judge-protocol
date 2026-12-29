// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./ERC8183Hooks.sol";

/// @notice One way to write a call: its signature, and what goes in each place.
///           j job id     p provider   e evaluator   t expiredAt         d description   h the job's hook, or none
///           k token      a amount     w a bytes32   s it as a string   x optParams     n zero
struct Form {
    string sig;
    string args;
}

interface IPaymentToken {
    function paymentToken() external view returns (address);
}

/// @notice A hook that does nothing, for an escrow that takes no job without one.
contract QuietHook {
    function supportsInterface(bytes4 id) external pure returns (bool) {
        return id != 0xffffffff;
    }

    function beforeAction(uint256, bytes4, bytes calldata) external {}
    function afterAction(uint256, bytes4, bytes calldata) external {}
}

/// @notice A plain ERC-20, put in place of Arc's USDC on a fork (see AnyEscrow._learn).
contract PlainToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint8 public constant decimals = 6;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function approve(address spender, uint256 value) external returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transfer(address to, uint256 value) external returns (bool) {
        return _move(msg.sender, to, value);
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) allowance[from][msg.sender] -= value;
        return _move(from, to, value);
    }

    function _move(address from, address to, uint256 value) private returns (bool) {
        balanceOf[from] -= value;
        balanceOf[to] += value;
        emit Transfer(from, to, value);
        return true;
    }
}

/// @notice The suite for an escrow of which only the address is known. The draft names each call and its arguments but
///         fixes no ABI, so implementations differ: with or without optParams, with or without expectedBudget, one token
///         or one per job, another Job struct. _learn plays the ordinary life of a job, tries the known forms of each
///         call, keeps the first one after which the job is in the state the draft names, and finds the fields of
///         getJob by their values. All of it is undone before the first test.
///
///         A wrong guess must never look like a broken rule. So if any step of an ordinary job has no form that works,
///         setUp reverts and says which one: the escrow is then not measured, and needs a target of its own
///         (docs/CONFORMANCE.md, "Add an implementation").
abstract contract AnyEscrow is ERC8183Hooks {
    address internal constant ARC_USDC = 0x3600000000000000000000000000000000000000;

    struct Values {
        uint256 jobId;
        address provider;
        address evaluator;
        uint256 time;
        address token;
        uint256 amount;
        bytes32 word;
    }

    struct Shape {
        Form createJob;
        Form setProvider;
        Form setBudget;
        Form fund;
        Form submit;
        Form complete;
        Form reject;
        Form claimRefund;
        Form read;
        address token;
        address hook; // what every job gets: none, unless createJob insists on one
        // where getJob keeps each field, as a word of what it returns
        uint256 atClient;
        uint256 atProvider;
        uint256 atEvaluator;
        uint256 atBudget;
        uint256 atExpiredAt;
        uint256 atStatus;
        // submitted work: is it ever refunded, and how long after expiredAt
        bool refundsSubmitted;
        uint256 refundDelay;
    }

    /// In memory while learning, because every trial is undone and that takes this contract's storage with it.
    struct Trial {
        Shape s;
        Values v;
        uint256 mayBeStatus; // one bit per word of getJob
    }

    Shape internal shape;

    /// Whoever writes a target of this kind wants it measured: no variable to set, and no silent skip.
    function _enabled() internal view virtual override returns (bool) {
        return true;
    }

    // ───────────── the forms, the draft's own first ─────────────

    function _createForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](6);
        f[0] = Form("createJob(address,address,uint256,string,address)", "petdh");
        f[1] = Form("createJob(address,address,uint256,string)", "petd");
        f[2] = Form("createJob(address,address,uint48,string,address,uint256)", "petdhn");
        f[3] = Form("createJob(address,address,uint48,string,address)", "petdh");
        f[4] = Form("createJob(address,address,uint64,string,address)", "petdh");
        f[5] = Form("createJob(address,address,uint256,string,address,bytes)", "petdhx");
    }

    function _readForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](2);
        f[0] = Form("getJob(uint256)", "j");
        f[1] = Form("jobs(uint256)", "j");
    }

    function _setProviderForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](3);
        f[0] = Form("setProvider(uint256,address)", "jp");
        f[1] = Form("setProvider(uint256,address,bytes)", "jpx");
        f[2] = Form("setProvider(uint256,address,uint256)", "jpn");
    }

    function _setBudgetForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](4);
        f[0] = Form("setBudget(uint256,uint256,bytes)", "jax");
        f[1] = Form("setBudget(uint256,uint256)", "ja");
        f[2] = Form("setBudget(uint256,address,uint256,bytes)", "jkax");
        f[3] = Form("setBudget(uint256,address,uint256)", "jka");
    }

    /// The forms with expectedBudget come first: where both exist, that is the one the draft describes.
    function _fundForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](6);
        f[0] = Form("fund(uint256,uint256,bytes)", "jax");
        f[1] = Form("fund(uint256,uint256)", "ja");
        f[2] = Form("fund(uint256,address,uint256,bytes)", "jkax");
        f[3] = Form("fund(uint256,address,uint256)", "jka");
        f[4] = Form("fund(uint256,bytes)", "jx");
        f[5] = Form("fund(uint256)", "j");
    }

    function _submitForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](2);
        f[0] = Form("submit(uint256,bytes32,bytes)", "jwx");
        f[1] = Form("submit(uint256,bytes32)", "jw");
    }

    /// complete and reject: "Implementations MAY use string and hash it internally".
    function _verdictForms(string memory name) internal pure virtual returns (Form[] memory f) {
        f = new Form[](5);
        f[0] = Form(string.concat(name, "(uint256,bytes32,bytes)"), "jwx");
        f[1] = Form(string.concat(name, "(uint256,bytes32)"), "jw");
        f[2] = Form(string.concat(name, "(uint256,string,bytes)"), "jsx");
        f[3] = Form(string.concat(name, "(uint256,string)"), "js");
        f[4] = Form(string.concat(name, "(uint256)"), "j");
    }

    function _claimRefundForms() internal pure virtual returns (Form[] memory f) {
        f = new Form[](1);
        f[0] = Form("claimRefund(uint256)", "j");
    }

    // ───────────── learning ─────────────

    /// Work out how the escrow is called. Give the payment token, or zero to ask the escrow for it.
    function _learn(address token) internal {
        require(_escrow().code.length > 0, "there is no contract at this address on this chain");
        if (token == address(0)) token = _findToken();
        require(token.code.length > 0, "there is no contract at the payment token's address on this chain");
        // A local fork cannot move Arc's native USDC, so a plain ERC-20 stands in for it. The escrow is still the
        // deployed code on real chain state.
        if (token == ARC_USDC && (block.chainid == 5042 || block.chainid == 5042002)) {
            vm.etch(ARC_USDC, type(PlainToken).runtimeCode);
        }

        address quiet = address(new QuietHook());
        uint256 clean = vm.snapshotState();
        Trial memory t;
        t.s.token = token;
        t.v = Values(0, provider, evaluator, block.timestamp + LIFETIME, token, BUDGET, DELIVERABLE);
        _learnCreate(t, quiet);
        _learnBudget(t);
        _learnFund(t);
        _learnStep(t, provider, _submitForms(), t.s.submit, Status.Submitted, "submit by the provider");
        _learnStep(t, evaluator, _verdictForms("complete"), t.s.complete, Status.Completed, "complete by the evaluator");
        t.s.atStatus = _lowest(t.mayBeStatus);
        _learnReject(t);
        _learnRefund(t);
        _learnSetProvider(t);
        vm.revertToState(clean);
        shape = t.s;
        jobHook = t.s.hook;
    }

    /// The token the escrow pays in: what paymentToken() says, as in the reference code; else the one token that any of its
    /// getters returns, whatever that getter is called.
    function _findToken() internal view returns (address found) {
        found = _tokenFrom(IPaymentToken.paymentToken.selector);
        if (found != address(0)) return found;
        bytes memory code = _logic().code;
        for (uint256 i = 0; i + 5 <= code.length; i++) {
            if (code[i] != 0x63) continue; // PUSH4, how a contract compares the function asked for with its own
            bytes4 selector;
            assembly { selector := mload(add(add(code, 33), i)) }
            address other = _tokenFrom(selector);
            if (other == address(0) || other == found) continue;
            require(found == address(0), string.concat("the escrow knows more than one token, ", vm.toString(found), " and ",
                vm.toString(other), ": say which it pays in, by its address"));
            found = other;
        }
        require(found != address(0), "the escrow does not say which token it pays in: give the token's address");
    }

    /// What this getter returns, if that is the address of an ERC-20.
    function _tokenFrom(bytes4 getter) private view returns (address) {
        (bool ok, uint256 w) = _ask(_escrow(), abi.encodePacked(getter));
        if (!ok || w == 0 || w > type(uint160).max) return address(0);
        address a = address(uint160(w));
        if (a.code.length == 0 || a == _escrow()) return address(0);
        (ok, w) = _ask(a, abi.encodeWithSignature("decimals()"));
        if (!ok || w > 77) return address(0);
        (ok,) = _ask(a, abi.encodeWithSignature("balanceOf(address)", client));
        if (!ok) return address(0);
        (ok,) = _ask(a, abi.encodeWithSignature("allowance(address,address)", client, provider));
        return ok ? a : address(0);
    }

    /// One word from a view, with a gas limit so that nothing else in the contract can use up the run.
    function _ask(address who, bytes memory data) private view returns (bool, uint256) {
        (bool ok, bytes memory ret) = who.staticcall{gas: 500_000}(data);
        return (ok && ret.length == 32, _wordAt(ret, 0));
    }

    /// The code that runs: behind an ERC-1967 proxy it is the implementation's.
    function _logic() private view returns (address) {
        address implementation = address(uint160(uint256(vm.load(_escrow(), 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc))));
        return implementation.code.length > 0 ? implementation : _escrow();
    }

    /// Without a hook first. "MAY be address(0)" does not stop an escrow from insisting on one, and the draft's other rules
    /// can still be measured then: every job gets a hook that does nothing.
    function _learnCreate(Trial memory t, address quiet) private {
        (bool found, string memory why) = _tryCreate(t);
        if (found) return;
        jobHook = t.s.hook = quiet;
        (found,) = _tryCreate(t);
        if (!found) _notMeasured("createJob by the client", why);
    }

    function _tryCreate(Trial memory t) private returns (bool found, string memory why) {
        Form[] memory forms = _createForms();
        for (uint256 i = 0; i < forms.length; i++) {
            uint256 before = vm.snapshotState();
            (bool ok, bytes memory ret) = _call(client, _encode(forms[i], t.v));
            if (ok && ret.length >= 32) {
                t.v.jobId = _wordAt(ret, 0);
                if (_findFields(t)) {
                    t.s.createJob = forms[i];
                    return (true, why);
                }
                why = "it returned, but getJob does not show the client, provider, evaluator and expiredAt it was given";
            } else if (!ok && bytes(why).length == 0) {
                why = _reason(ret);
            }
            vm.revertToState(before);
        }
    }

    /// Which call reads a job, and where in what it returns the four values just given are.
    function _findFields(Trial memory t) private view returns (bool) {
        Form[] memory forms = _readForms();
        for (uint256 i = 0; i < forms.length; i++) {
            (bool ok, bytes memory ret) = _escrow().staticcall(_encode(forms[i], t.v));
            if (!ok) continue;
            uint256 none = type(uint256).max;
            t.s.atClient = _find(ret, uint256(uint160(client)));
            t.s.atProvider = _find(ret, uint256(uint160(provider)));
            t.s.atEvaluator = _find(ret, uint256(uint160(evaluator)));
            t.s.atExpiredAt = _find(ret, t.v.time);
            if (t.s.atClient == none || t.s.atProvider == none || t.s.atEvaluator == none || t.s.atExpiredAt == none) continue;
            t.s.read = forms[i];
            t.mayBeStatus = type(uint256).max;
            _keepStatus(t, Status.Open);
            return true;
        }
        return false;
    }

    function _learnBudget(Trial memory t) private {
        Form[] memory forms = _setBudgetForms();
        bytes memory was = _read(t);
        string memory why;
        for (uint256 i = 0; i < forms.length; i++) {
            uint256 before = vm.snapshotState();
            (bool ok, bytes memory ret) = _call(provider, _encode(forms[i], t.v));
            if (ok) {
                bytes memory is_ = _read(t);
                for (uint256 w = 0; w < is_.length / 32; w++) {
                    if (_wordAt(is_, w) == BUDGET && _wordAt(was, w) != BUDGET) {
                        t.s.atBudget = w;
                        t.s.setBudget = forms[i];
                        _keepStatus(t, Status.Open);
                        return;
                    }
                }
                why = "it returned, but getJob does not show the new budget";
            } else if (bytes(why).length == 0) {
                why = _reason(ret);
            }
            vm.revertToState(before);
        }
        _notMeasured("setBudget by the provider", why);
    }

    function _learnFund(Trial memory t) private {
        _give(t.s.token, client, BUDGET);
        _learnStep(t, client, _fundForms(), t.s.fund, Status.Funded, "fund by the client");
    }

    /// Try each form of a call that has to move the job to `next`, and keep the first that does.
    function _learnStep(Trial memory t, address actor, Form[] memory forms, Form memory into, Status next, string memory what)
        private
    {
        string memory why;
        uint256 mayBe = t.mayBeStatus;
        for (uint256 i = 0; i < forms.length; i++) {
            uint256 before = vm.snapshotState();
            (bool ok, bytes memory ret) = _call(actor, _encode(forms[i], t.v));
            if (ok) {
                _keepStatus(t, next);
                if (t.mayBeStatus != 0) {
                    into.sig = forms[i].sig;
                    into.args = forms[i].args;
                    return;
                }
                t.mayBeStatus = mayBe;
                why = "it returned, but no field of getJob counts Open, Funded, Submitted, Completed as 0, 1, 2, 3";
            } else if (bytes(why).length == 0) {
                why = _reason(ret);
            }
            vm.revertToState(before);
        }
        _notMeasured(what, why);
    }

    function _learnReject(Trial memory t) private {
        _play(t, Status.Funded);
        t.mayBeStatus = 1 << t.s.atStatus;
        _learnStep(t, evaluator, _verdictForms("reject"), t.s.reject, Status.Rejected, "reject of a Funded job by the evaluator");
    }

    /// The refund of a Funded job tells whether claimRefund works at all, so it is asked for long after expiry; whether it
    /// opens on time is for the tests. Then: when does submitted work become refundable, if ever?
    function _learnRefund(Trial memory t) private {
        uint256 before = vm.snapshotState();
        _play(t, Status.Funded);
        vm.warp(t.v.time + 30 days);
        t.mayBeStatus = 1 << t.s.atStatus;
        _learnStep(t, client, _claimRefundForms(), t.s.claimRefund, Status.Expired, "claimRefund by the client, 30 days after a Funded job expired");
        vm.revertToState(before);

        _play(t, Status.Submitted);
        if (_refundableAt(t, t.v.time)) {
            t.s.refundsSubmitted = true;
        } else if (_refundableAt(t, t.v.time + 365 days)) {
            uint256 closed = 0;
            uint256 open = 365 days;
            while (open - closed > 1) {
                uint256 mid = (open + closed) / 2;
                if (_refundableAt(t, t.v.time + mid)) open = mid;
                else closed = mid;
            }
            t.s.refundsSubmitted = true;
            t.s.refundDelay = open;
        }
        vm.revertToState(before);
    }

    function _refundableAt(Trial memory t, uint256 time) private returns (bool ok) {
        uint256 before = vm.snapshotState();
        vm.warp(time);
        (ok,) = _call(client, _encode(t.s.claimRefund, t.v));
        vm.revertToState(before);
    }

    /// Only where a job may start without a provider. If it may and no form works, the signature stays empty.
    function _learnSetProvider(Trial memory t) private {
        Form[] memory forms = _setProviderForms();
        t.s.setProvider = forms[0];
        t.v.provider = address(0);
        (bool ok, bytes memory ret) = _call(client, _encode(t.s.createJob, t.v));
        t.v.provider = provider;
        if (!ok) return;
        t.v.jobId = _wordAt(ret, 0);
        for (uint256 i = 0; i < forms.length; i++) {
            (ok,) = _call(client, _encode(forms[i], t.v));
            if (ok && _wordAt(_read(t), t.s.atProvider) == uint256(uint160(provider))) {
                t.s.setProvider = forms[i];
                return;
            }
        }
        t.s.setProvider = Form("", "");
    }

    /// Another job, brought to `until` with what is known so far. Leaves its id in t.v.jobId.
    function _play(Trial memory t, Status until) private {
        t.v.jobId = _wordAt(_must(client, _encode(t.s.createJob, t.v), "createJob, a second time"), 0);
        _must(provider, _encode(t.s.setBudget, t.v), "setBudget, a second time");
        _give(t.s.token, client, BUDGET);
        _must(client, _encode(t.s.fund, t.v), "fund, a second time");
        if (until == Status.Submitted) _must(provider, _encode(t.s.submit, t.v), "submit, a second time");
    }

    /// Of the words that may be the status, keep those that say `now_`.
    function _keepStatus(Trial memory t, Status now_) private view {
        bytes memory ret = _read(t);
        uint256 kept = 0;
        for (uint256 w = 0; w < ret.length / 32 && w < 256; w++) {
            if (t.mayBeStatus & (1 << w) != 0 && _wordAt(ret, w) == uint256(now_)) kept |= 1 << w;
        }
        t.mayBeStatus = kept;
    }

    function _read(Trial memory t) private view returns (bytes memory ret) {
        bool ok;
        (ok, ret) = _escrow().staticcall(_encode(t.s.read, t.v));
        require(ok, "not measured: the call that reads a job stopped working");
    }

    function _notMeasured(string memory what, string memory why) private pure {
        revert(string.concat("not measured: no known form of this call works here: ", what, bytes(why).length == 0 ? "" : string.concat(" (", why, ")")));
    }

    /// What a refused call said, if anything: a call that does not exist usually says nothing.
    function _reason(bytes memory ret) private pure returns (string memory) {
        if (ret.length < 4) return "";
        bytes4 selector = bytes4(ret);
        if (selector == 0x08c379a0 && ret.length >= 68) {
            bytes memory rest = new bytes(ret.length - 4);
            for (uint256 i = 0; i < rest.length; i++) rest[i] = ret[i + 4];
            return string.concat("it says: ", abi.decode(rest, (string)));
        }
        return string.concat("it reverts with the custom error ", vm.toString(abi.encodePacked(selector)));
    }

    // ───────────── small things ─────────────

    function _wordAt(bytes memory data, uint256 i) internal pure returns (uint256 w) {
        if (data.length < (i + 1) * 32) return 0;
        assembly { w := mload(add(add(data, 32), mul(i, 32))) }
    }

    function _find(bytes memory data, uint256 value) private pure returns (uint256) {
        for (uint256 i = 0; i < data.length / 32; i++) if (_wordAt(data, i) == value) return i;
        return type(uint256).max;
    }

    function _lowest(uint256 bits) private pure returns (uint256 i) {
        while (bits & (1 << i) == 0) i++;
    }

    function _encode(Form memory f, Values memory v) internal view returns (bytes memory) {
        bytes memory args = bytes(f.args);
        bytes memory head;
        bytes memory tail;
        for (uint256 i = 0; i < args.length; i++) {
            bytes1 c = args[i];
            if (c == "d" || c == "s" || c == "x") {
                bytes memory content = c == "d" ? bytes("erc8183 conformance") : bytes(vm.toString(v.word));
                if (c == "x") content = optParams;
                head = bytes.concat(head, bytes32(args.length * 32 + tail.length));
                tail = bytes.concat(tail, bytes32(content.length), content, new bytes((32 - content.length % 32) % 32));
            } else {
                head = bytes.concat(head, _value(c, v));
            }
        }
        return bytes.concat(bytes4(keccak256(bytes(f.sig))), head, tail);
    }

    function _value(bytes1 c, Values memory v) private view returns (bytes32) {
        if (c == "j") return bytes32(v.jobId);
        if (c == "p") return bytes32(uint256(uint160(v.provider)));
        if (c == "e") return bytes32(uint256(uint160(v.evaluator)));
        if (c == "t") return bytes32(v.time);
        if (c == "k") return bytes32(uint256(uint160(v.token)));
        if (c == "a") return bytes32(v.amount);
        if (c == "w") return v.word;
        if (c == "h") return bytes32(uint256(uint160(jobHook)));
        return bytes32(0); // n
    }

    /// Approve through zero, which is what tokens like USDT ask for.
    function _give(address token, address who, uint256 amount) private {
        deal(token, who, IERC20Balance(token).balanceOf(who) + amount);
        vm.startPrank(who);
        (bool ok,) = token.call(abi.encodeWithSignature("approve(address,uint256)", _escrow(), 0));
        (ok,) = token.call(abi.encodeWithSignature("approve(address,uint256)", _escrow(), type(uint256).max));
        vm.stopPrank();
        require(ok, "not measured: the payment token refuses an approval");
    }

    // ───────────── what the suite asks of a target ─────────────

    function _token() internal view override returns (address) {
        return shape.token;
    }

    function _giveTokens(address who, uint256 amount) internal override {
        _give(shape.token, who, amount);
    }

    function _createJobData(address provider_, address evaluator_, uint256 expiredAt) internal view override returns (bytes memory) {
        return _encode(shape.createJob, Values(0, provider_, evaluator_, expiredAt, shape.token, 0, 0));
    }

    function _setProviderData(uint256 jobId, address provider_) internal view override returns (bytes memory) {
        return _encode(shape.setProvider, Values(jobId, provider_, address(0), 0, shape.token, 0, 0));
    }

    function _setBudgetData(uint256 jobId, uint256 amount) internal view override returns (bytes memory) {
        return _encode(shape.setBudget, Values(jobId, address(0), address(0), 0, shape.token, amount, 0));
    }

    function _fundData(uint256 jobId, uint256 expected) internal view override returns (bytes memory) {
        return _encode(shape.fund, Values(jobId, address(0), address(0), 0, shape.token, expected, 0));
    }

    function _submitData(uint256 jobId, bytes32 deliverable) internal view override returns (bytes memory) {
        return _encode(shape.submit, Values(jobId, address(0), address(0), 0, shape.token, 0, deliverable));
    }

    function _completeData(uint256 jobId, bytes32 reason) internal view override returns (bytes memory) {
        return _encode(shape.complete, Values(jobId, address(0), address(0), 0, shape.token, 0, reason));
    }

    function _rejectData(uint256 jobId, bytes32 reason) internal view override returns (bytes memory) {
        return _encode(shape.reject, Values(jobId, address(0), address(0), 0, shape.token, 0, reason));
    }

    function _claimRefundData(uint256 jobId) internal view override returns (bytes memory) {
        return _encode(shape.claimRefund, Values(jobId, address(0), address(0), 0, shape.token, 0, 0));
    }

    function _job(uint256 jobId) internal view override returns (JobView memory v) {
        (bool ok, bytes memory ret) = _escrow().staticcall(_encode(shape.read, Values(jobId, address(0), address(0), 0, address(0), 0, 0)));
        require(ok, "getJob reverted");
        v = JobView(
            address(uint160(_wordAt(ret, shape.atClient))),
            address(uint160(_wordAt(ret, shape.atProvider))),
            address(uint160(_wordAt(ret, shape.atEvaluator))),
            _wordAt(ret, shape.atBudget),
            _wordAt(ret, shape.atExpiredAt),
            Status(_wordAt(ret, shape.atStatus))
        );
    }

    /// The proposed rule, for an escrow that opens the refund of submitted work later than expiredAt: that later time.
    function _settleBy(uint256 jobId) internal view override returns (uint256) {
        return _job(jobId).expiredAt + shape.refundDelay;
    }

    /// The proposed rule is about when submitted work is refunded instead of judged. It says nothing about an escrow that
    /// never refunds submitted work.
    function _proposedEnabled() internal view virtual override returns (bool) {
        return super._proposedEnabled() && shape.refundsSubmitted;
    }
}
