// The page opened with ?network=avalanche-fuji, running the real main.js: every chain read goes to Fuji, no line says it
// reads what it does not read there (Circle's contract, an Arc RPC, the relay), and it never offers a judge that is not
// there to ask.
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { fakeChain, ACP, JUDGE } from './helpers/fake-chain.mjs';
import { fakeDom } from './helpers/fake-dom.mjs';
import { synthJob } from './helpers/synth.mjs';

const NOW = Math.floor(Date.now() / 1000);
const OPEN = 940400, SETTLED = 940401;
const realFetch = globalThis.fetch;
const $ = (s) => globalThis.document.querySelector(s);
const says = (status, body) => ({ ok: status < 400, status, json: async () => body, text: async () => JSON.stringify(body) });
const elsewhere = [];
let fuji;

before(async () => {
  globalThis.location = { hostname: 'judge-protocol-verifier.vercel.app', protocol: 'https:', search: '?network=avalanche-fuji' };
  globalThis.document = fakeDom();
  fuji = (await import('../app.js')).NETWORKS['avalanche-fuji'];
  assert.ok(fuji, 'app.js knows avalanche-fuji');
  const criteria = { version: 1, checks: [{ kind: 'length', params: { min: 3 } }] };
  // The recorded testnet chain, answering for the Fuji addresses.
  const chain = fakeChain({ headTime: NOW, extraJobs: {
    ...await synthJob({ id: OPEN, criteria, content: 'Some deliverable text.', noVerdict: true, expiredAt: NOW + 7200 }),
    ...await synthJob({ id: SETTLED, criteria, content: 'Some deliverable text.' }),
  } });
  const swap = (s, pairs) => pairs.reduce((t, [a, b]) => t.replace(new RegExp(a.slice(2), 'gi'), b.slice(2)), s);
  globalThis.fetch = async (url, init) => {
    if (String(url) !== fuji.directRpc) { elsewhere.push(String(url)); return says(503, {}); }
    const res = await chain.fetch(url, { ...init, body: swap(init.body, [[fuji.acp, ACP], [fuji.judge, JUDGE]]) });
    return says(res.status, JSON.parse(swap(await res.text(), [[ACP, fuji.acp], [JUDGE, fuji.judge]])));
  };
  await import('../main.js');
});
after(() => { globalThis.fetch = realFetch; delete globalThis.location; });

async function verify(id) {
  $('#jobInput').value = String(id);
  await $('#goBtn').click();
}

test('the Fuji view names the chain, the escrow and the RPC it really reads', () => {
  assert.match($('#net-tag').textContent, /^AVALANCHE FUJI · CHAIN 43113$/);
  assert.match(globalThis.document.title, /on Avalanche Fuji$/, 'the browser tab');
  for (const id of ['escrow-name', 'chain-path', 'relay-note', 'funds-note']) {
    assert.doesNotMatch($(`#${id}`).textContent, /Circle|\bArc\b|arc\.io|\/api\/rpc/, id);
  }
  assert.match($('#escrow-name').textContent, /Avalanche Fuji/);
  assert.match($('#chain-path').textContent, /publicnode\.com/);
  assert.match($('#funds-note').textContent, /no real funds/i);
  assert.match($('#addrs').textContent, /Hook/, 'the reputation hook runs there, so the footer links it');
  assert.equal($('#jobInput').placeholder, 'job id, e.g. 1', 'a job that exists there');
});

test('the Fuji view shows what we measured on Avalanche, not on Arc', () => {
  for (const id of ['lede-gap', 'measure-title', 'measure-note', 'measure']) {
    const text = $(`#${id}`).textContent;
    assert.ok(text.trim(), `${id} says something`);
    assert.doesNotMatch(text, /\bArc\b|Circle|acp-measurement/, id);
  }
  assert.match($('#measure-title').textContent, /Avalanche/);
  assert.match($('#lede-gap').textContent, /Fuji/);
  assert.match($('#measure').textContent, /14,639/);
  assert.match($('#measure-note').textContent, /REPUTATION-CENSUS/);
});

test('its limits say whose jobs these are and that nobody can ask for a ruling there yet', () => {
  const limits = $('#limits').textContent;
  assert.match(limits, /our own test jobs/);
  assert.match(limits, /No hosted judge/);
  assert.doesNotMatch(limits, /daily sweep|vercel\.app/, 'those describe the judges on Arc');
});

test('a settled job verifies from Fuji alone', async () => {
  await verify(SETTLED);
  assert.match($('#result').textContent, /VERIFIED/i);
  assert.deepEqual(elsewhere, []);
});

test('an open job says there is no hosted judge, and the page asks none', async () => {
  await verify(OPEN);
  assert.match($('#result').textContent, /no hosted judge on Avalanche Fuji/i);
  assert.equal($('#result').all('button').filter((b) => /Ask the judge/.test(b.textContent)).length, 0);
  assert.deepEqual(elsewhere, [], 'no request left for another host');
});
