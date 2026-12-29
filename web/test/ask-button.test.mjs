// The ask-the-judge button on the real page code (main.js), against the judge service's own request handler: it is
// offered only while the judge would start a ruling, and a refusal for being late does not bring it back.
import { test, before, afterEach } from 'node:test';
import assert from 'node:assert/strict';
import { fakeChain } from './helpers/fake-chain.mjs';
import { fakeDom } from './helpers/fake-dom.mjs';
import { synthJob } from './helpers/synth.mjs';

const { createJudgeHandler } = await import('../../judge-service/api/judge.js');
const { config } = await import('../../judge-service/src/config.js');
const NOW = 1_800_000_000;
const JOB = 940200;
const realFetch = globalThis.fetch;
const $ = (s) => globalThis.document.querySelector(s);
const button = () => $('#result').all('button').find((b) => /Ask the judge/.test(b.textContent));

before(async () => {
  globalThis.document = fakeDom();
  globalThis.fetch = fakeChain().fetch;
  await import('../main.js');
});
afterEach(() => { globalThis.fetch = realFetch; });

/** The judge service's real handler, reading a job with this deadline on a chain whose newest block is `head()`. */
function realJudge(expiredAt, head) {
  const publicClient = {
    readContract: async ({ functionName }) => (functionName === 'getJob'
      ? { client: '0x' + '1'.repeat(40), evaluator: config.judgeAddress, status: 2, expiredAt: BigInt(expiredAt) } : { timestamp: 0n }),
    getBlock: async () => ({ timestamp: BigInt(head()) }),
  };
  const handler = createJudgeHandler({ clients: { publicClient, signerAccount: {}, relayerWallet: {} } });
  return async (url, init = {}) => {
    let body;
    const res = { setHeader() {}, end() {}, status(c) { this.code = c; return this; }, json(b) { body = b; } };
    await handler({ method: init.method ?? 'GET', headers: { 'content-type': 'application/json' }, body: init.body,
      query: Object.fromEntries(new URL(url).searchParams) }, res);
    return { ok: res.code < 400, status: res.code, json: async () => body };
  };
}
const says = (status, body) => async () => ({ ok: status < 400, status, json: async () => body });

/** Open the job on the page, `left` seconds before its deadline, with `judge` answering the page's requests. */
async function open(left, judge, headTime = NOW) {
  const jobs = await synthJob({ id: JOB, criteria: { version: 1, checks: [{ kind: 'length', params: { min: 3 } }] },
    content: 'Some deliverable text.', noVerdict: true, expiredAt: NOW + left });
  const chain = fakeChain({ extraJobs: jobs, headTime });
  globalThis.fetch = (url, init) => (String(url).startsWith('https://judge-protocol-api.vercel.app/') ? judge(url, init) : chain.fetch(url, init));
  $('#jobInput').value = String(JOB);
  await $('#goBtn').click();
}

test('the judge decides whether the button is offered, whatever this computer\'s clock says', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: NOW * 1000 });
  await open(600, says(200, { result: 'expired', status: 'Submitted' }));
  assert.equal(button(), undefined, 'the judge would refuse');
  assert.match($('#result').textContent, /TOO LATE TO START A RULING/);
  await open(40, says(200, { result: 'pending', status: 'Submitted' }));
  assert.ok(button(), 'the judge would start one');
});

test('when the judge cannot be asked, the page goes by the clocks it can read', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: NOW * 1000 });
  for (const judge of [async () => { throw new TypeError('Failed to fetch'); }, says(503, { result: 'retry-later' })]) {
    await open(40, judge);
    assert.equal(button(), undefined);
    await open(600, judge);
    assert.ok(button());
  }
});

test('a page left open into the last minute: the judge refuses the click and the button does not come back', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: NOW * 1000 });
  await open(61, realJudge(NOW + 61, () => Math.floor(Date.now() / 1000)));
  const btn = button();
  assert.ok(btn, 'with 61 seconds left the judge still starts');
  t.mock.timers.setTime((NOW + 21) * 1000);
  await btn.click();
  assert.match($('#result').textContent, /too close to its deadline/);
  assert.equal(btn.disabled, true, 'refused for good');
  await new Promise((r) => { setTimeout(r, 2000); }); // the page reads the job again by itself
  assert.equal(button(), undefined);
  assert.match($('#result').textContent, /TOO LATE TO START A RULING/);
});

test('a temporary failure leaves the button usable', async (t) => {
  t.mock.timers.enable({ apis: ['Date'], now: NOW * 1000 });
  await open(600, async (url, init) => (init?.method === 'POST' ? says(503, { result: 'retry-later', reason: 'try again shortly' })()
    : says(200, { result: 'pending' })()));
  const btn = button();
  await btn.click();
  assert.match($('#result').textContent, /try again shortly/);
  assert.equal(btn.disabled, false);
});
