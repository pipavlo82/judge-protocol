// The page opened with ?network=arc-mainnet, running the real main.js: it asks the mainnet judge for rulings, and no line
// says it reads what it does not read there (Circle's contract, the testnet RPC, the relay).
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fakeChain, ACP, JUDGE } from './helpers/fake-chain.mjs';
import { fakeDom } from './helpers/fake-dom.mjs';
import { synthJob } from './helpers/synth.mjs';

const NOW = Math.floor(Date.now() / 1000);
const JOB = 940300;
const realFetch = globalThis.fetch;
const $ = (s) => globalThis.document.querySelector(s);
const says = (status, body) => ({ ok: status < 400, status, json: async () => body, text: async () => JSON.stringify(body) });
const asked = [];
let mainnet;

/** The recorded testnet chain, answering for the mainnet addresses. */
function chainFor(extraJobs) {
  const chain = fakeChain({ extraJobs, headTime: NOW });
  const swap = (s, pairs) => pairs.reduce((t, [a, b]) => t.replace(new RegExp(a.slice(2), 'gi'), b.slice(2)), s);
  return async (url, init) => {
    assert.equal(String(url), mainnet.directRpc, 'every chain read goes to Arc mainnet');
    const res = await chain.fetch(url, { ...init, body: swap(init.body, [[mainnet.acp, ACP], [mainnet.judge, JUDGE]]) });
    return says(res.status, JSON.parse(swap(await res.text(), [[ACP, mainnet.acp], [JUDGE, mainnet.judge]])));
  };
}

before(async () => {
  globalThis.location = { hostname: 'judge-protocol-verifier.vercel.app', protocol: 'https:', search: '?network=arc-mainnet' };
  globalThis.document = fakeDom();
  mainnet = (await import('../app.js')).NETWORKS['arc-mainnet'];
  const chain = chainFor(await synthJob({ id: JOB, criteria: { version: 1, checks: [{ kind: 'length', params: { min: 3 } }] },
    content: 'Some deliverable text.', noVerdict: true, expiredAt: NOW + 7200 }));
  globalThis.fetch = async (url, init) => {
    if (!String(url).includes('/api/judge')) return chain(url, init);
    asked.push(`${init?.method ?? 'GET'} ${url}`);
    return init?.method === 'POST' ? says(503, { result: 'retry-later' }) : says(200, { result: 'pending' });
  };
  await import('../main.js');
});
after(() => { globalThis.fetch = realFetch; delete globalThis.location; });

test('the mainnet view names the escrow and the RPC it really reads', () => {
  const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
  for (const id of ['escrow-name', 'chain-path', 'relay-note']) {
    assert.ok(html.includes(`<span id="${id}">`), `index.html has #${id}`);
    assert.doesNotMatch($(`#${id}`).textContent, /Circle|testnet|\/api\/rpc/, id);
  }
  assert.match($('#escrow-name').textContent, /ArcBounty/);
  assert.match($('#chain-path').textContent, /rpc\.mainnet\.arc\.io/);
  assert.match($('#net-tag').textContent, /^ARC MAINNET · CHAIN 5042$/);
  assert.match(globalThis.document.title, /on Arc mainnet$/, 'the browser tab');
  assert.match($('#funds-note').textContent, /^Arc mainnet, read straight from Arc's public RPC\./);
});

// This view said "the hosted judge still rules on Arc testnet only" for three months after the mainnet judge went up.
test('the mainnet limits say how to ask the mainnet judge, and that it ruled only on our own jobs so far', () => {
  const limits = $('#limits').textContent;
  assert.match(limits, /judge-protocol-api-mainnet\.vercel\.app/);
  assert.match(limits, /best effort with no uptime guarantee/);
  assert.match(limits, /claimRefund/);
  assert.match(limits, /jobs 16 and 17/);
  assert.doesNotMatch(limits, /testnet only|nobody can/);
});

test('the mainnet view links to every other network', () => {
  const links = $('#rpcmode').all('a').map((a) => a.textContent);
  assert.deepEqual(links, ['Arc testnet', 'Avalanche Fuji']);
});

test('the ask button on the mainnet view asks the mainnet judge and no other', async () => {
  $('#jobInput').value = String(JOB);
  await $('#goBtn').click();
  await $('#result').all('button').find((b) => /Ask the judge/.test(b.textContent)).click();
  const api = 'https://judge-protocol-api-mainnet.vercel.app/api/judge';
  assert.deepEqual(asked, [`GET ${api}?jobId=${JOB}`, `POST ${api}`]);
});
