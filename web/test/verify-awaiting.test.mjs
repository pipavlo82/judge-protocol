// A job that names the judge but has no ruling yet: the page must say so plainly
// and offer to ask the judge, and must never present it as verified.
import { test, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { fakeChain } from './helpers/fake-chain.mjs';
import { synthJob } from './helpers/synth.mjs';

const app = await import('../app.js');
const { present } = await import('../present.js');
const { tooLate, START_MARGIN_S } = await import('../../judge-service/src/engine.js');
const realFetch = globalThis.fetch;
afterEach(() => { globalThis.fetch = realFetch; });
const LEN = { version: 1, checks: [{ kind: 'length', params: { min: 3 } }] };
const TEXT = 'Some deliverable text that is long enough.';
async function verify(jobs, id, headTime) {
  globalThis.fetch = fakeChain({ extraJobs: jobs, headTime }).fetch;
  return app.verifyJob(id).catch((e) => ({ jobId: id, checks: [], error: e.message }));
}

test('a Submitted job naming the judge with no verdict is awaiting a ruling, never verified', async () => {
  const jobs = await synthJob({ id: 940001, criteria: LEN, content: TEXT, noVerdict: true });
  const r = await verify(jobs, 940001);
  assert.equal(app.outcome(r), 'awaiting', String(r.error || ''));
  const p = present(r);
  assert.equal(p.headline, 'AWAITING RULING');
  assert.equal(p.color, 'var(--warn)');
  assert.equal(p.canRequestRuling, true);
  assert.notEqual(p.state, 'verified');
});

test('no verdict and not submitted yet: an error that says so, and no ruling button', async () => {
  const jobs = await synthJob({ id: 940002, criteria: LEN, content: TEXT, noVerdict: true, status: 'Funded' });
  const r = await verify(jobs, 940002);
  assert.equal(app.outcome(r), 'error');
  assert.match(r.error, /not been submitted/);
  assert.equal(present(r).canRequestRuling, false);
});

test('no verdict and expired: an error that says the job expired unjudged', async () => {
  const jobs = await synthJob({ id: 940003, criteria: LEN, content: TEXT, noVerdict: true, status: 'Expired' });
  const r = await verify(jobs, 940003);
  assert.equal(app.outcome(r), 'error');
  assert.match(r.error, /expired/);
  assert.match(r.error, /already took/, 'the escrow is Expired only once the refund was claimed');
});

test('submitted, not ruled, and past its deadline: says the client can take the money back, and offers no ruling button', async () => {
  const now = Math.floor(Date.now() / 1000);
  const jobs = { ...await synthJob({ id: 940008, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: now - 1 }),
    ...await synthJob({ id: 940009, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: now + 3600 }) };
  const late = await verify(jobs, 940008, now);
  assert.equal(app.outcome(late), 'error', JSON.stringify(late.awaiting));
  assert.match(late.error, /deadline/);
  assert.match(late.error, /claimRefund/);
  assert.equal(present(late).canRequestRuling, false);
  const inTime = await verify(jobs, 940009);
  assert.equal(app.outcome(inTime), 'awaiting', String(inTime.error || ''));
  assert.equal(present(inTime).canRequestRuling, true);
});

// The judge starts a ruling only with more than START_MARGIN_S left. Reported on pull request 35 by pipavlo82: the page
// went on offering the button through that last minute.
test('around the deadline, second by second, the page offers a ruling exactly when the judge would start one', async (t) => {
  const now = 1_800_000_000;
  t.mock.timers.enable({ apis: ['Date'], now: now * 1000 });
  const judge = { getBlock: async () => ({ timestamp: BigInt(now) }) };
  const wrong = [];
  for (let left = 65; left >= -5; left--) {
    const id = 940100 + left;
    const jobs = await synthJob({ id, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: now + left });
    const offered = present(await verify(jobs, id, now)).canRequestRuling;
    const starts = (await tooLate(judge, BigInt(now + left), START_MARGIN_S)) === null;
    if (offered !== starts) wrong.push(left);
  }
  assert.deepEqual(wrong, [], 'seconds left where the page and the judge disagree');
});

test('too late to start a ruling and refund open are two different answers', async (t) => {
  const now = 1_800_000_000;
  t.mock.timers.enable({ apis: ['Date'], now: now * 1000 });
  const jobs = { ...await synthJob({ id: 940010, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: now + 40 }),
    ...await synthJob({ id: 940011, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: now }) };
  const closing = await verify(jobs, 940010, now);
  assert.equal(app.outcome(closing), 'awaiting', String(closing.error || ''));
  assert.match(present(closing).headline, /TOO LATE TO START A RULING/);
  assert.match(present(closing).note, /From 2027-01-15 08:00:40 UTC the client can take the escrow back/);
  const open = await verify(jobs, 940011, now);
  assert.match(open.error || '', /reached its deadline.*claimRefund/);
});

test('the refund opens by the chain\'s clock, not by this computer\'s', async (t) => {
  const deadline = 1_800_000_000;
  const jobs = await synthJob({ id: 940012, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: deadline });
  t.mock.timers.enable({ apis: ['Date'], now: (deadline - 5) * 1000 });
  const slow = await verify(jobs, 940012, deadline);
  assert.match(slow.error || '', /claimRefund/, 'this computer is 5 seconds slow, the refund is open');
  t.mock.timers.setTime((deadline + 4) * 1000);
  const fast = await verify(jobs, 940012, deadline - 1);
  assert.equal(app.outcome(fast), 'awaiting', 'this computer is 5 seconds fast, the refund is not open yet');
  assert.equal(present(fast).canRequestRuling, false);
});

test('the last minute starts by whichever clock is later, as the judge counts it', async (t) => {
  const deadline = 1_800_000_000;
  const jobs = await synthJob({ id: 940013, criteria: LEN, content: TEXT, noVerdict: true, expiredAt: deadline });
  t.mock.timers.enable({ apis: ['Date'], now: 0 });
  for (const [chainLeft, hereLeft] of [[90, 90], [30, 90], [90, 30]]) {
    t.mock.timers.setTime((deadline - hereLeft) * 1000);
    const judge = { getBlock: async () => ({ timestamp: BigInt(deadline - chainLeft) }) };
    const starts = (await tooLate(judge, BigInt(deadline), START_MARGIN_S)) === null;
    assert.equal(starts, chainLeft === 90 && hereLeft === 90);
    assert.equal(present(await verify(jobs, 940013, deadline - chainLeft)).canRequestRuling, starts, `chain ${chainLeft}, here ${hereLeft}`);
  }
});

test('a job naming a different evaluator is not ours to rule on', async () => {
  const jobs = await synthJob({ id: 940004, criteria: LEN, content: TEXT, noVerdict: true, evaluator: '0x000000000000000000000000000000000000dEaD' });
  const r = await verify(jobs, 940004);
  assert.equal(app.outcome(r), 'error');
  assert.match(r.error, /different evaluator/);
  assert.equal(present(r).canRequestRuling, false);
});

test('a job id that does not exist is an error, never awaiting', async () => {
  const r = await verify({}, 949999);
  assert.equal(app.outcome(r), 'error');
  assert.equal(present(r).canRequestRuling, false);
});

test('an Open job (not funded yet) is not awaiting and gets no ruling button', async () => {
  const jobs = await synthJob({ id: 940005, criteria: LEN, content: TEXT, noVerdict: true, status: 'Open' });
  const r = await verify(jobs, 940005);
  assert.equal(app.outcome(r), 'error');
  assert.match(r.error, /not been submitted/);
  assert.equal(present(r).canRequestRuling, false);
});

test('Completed or Rejected with no verdict from this judge: never verified, never awaiting, no pill', async () => {
  for (const [i, status] of [[940006, 'Completed'], [940007, 'Rejected']]) {
    const jobs = await synthJob({ id: i, criteria: LEN, content: TEXT, noVerdict: true, status });
    const r = await verify(jobs, i);
    assert.equal(app.outcome(r), 'error', status);
    const p = present(r);
    assert.equal(p.canRequestRuling, false, status);
    assert.equal(p.pill, null, status);
    assert.notEqual(p.state, 'verified', status);
  }
});

test('a job whose evaluator is the zero address reads as no such job, with no button', async () => {
  const jobs = await synthJob({ id: 940008, criteria: LEN, content: TEXT, noVerdict: true, evaluator: '0x0000000000000000000000000000000000000000' });
  const r = await verify(jobs, 940008);
  assert.equal(app.outcome(r), 'error');
  assert.match(r.error, /No such job/);
  assert.equal(present(r).canRequestRuling, false);
});

test('the page knows where the judge API is', () => {
  assert.equal(app.CFG.judgeApi, 'https://judge-protocol-api.vercel.app');
});

test('an unknown job id reads as no such job, from the all-zero job the real contract returns', async () => {
  const r = await verify({}, 987654321);
  assert.equal(app.outcome(r), 'error');
  assert.match(r.error, /No such job/);
});

test('a job read that fails is an error to try again, never "No such job"', async () => {
  const jobs = await synthJob({ id: 940009, criteria: LEN, content: TEXT, noVerdict: true });
  globalThis.fetch = fakeChain({ extraJobs: jobs, jobError: 'rate limit exceeded' }).fetch;
  const r = await app.verifyJob(940009).catch((e) => ({ jobId: 940009, checks: [], error: e.message }));
  assert.doesNotMatch(r.error || '', /No such job/);
  assert.match(r.error || '', /rate limit/);
});
