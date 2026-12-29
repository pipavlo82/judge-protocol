// Who writes ERC-8004 reputation on a chain: a pure function of the ReputationRegistry's entries.
//
// An entry is { agent, client, index, tag1, tag2, revoked }, where client is the address that gave the feedback and
// index is the registry's own number for it (each client's entries on an agent run 1, 2, 3 ...).

/**
 * How many agents an IdentityRegistry holds, from exists(id). Ids are given out in order from 0, so this doubles until
 * an id is missing, then bisects.
 */
export async function countAgents(exists) {
  if (!(await exists(0))) return 0;
  let lo = 0, hi = 1; // lo exists; hi is the next candidate
  while (await exists(hi)) { lo = hi; hi *= 2; }
  while (hi - lo > 1) {
    const mid = Math.floor((lo + hi) / 2);
    if (await exists(mid)) lo = mid; else hi = mid;
  }
  return lo + 1;
}

/** Throws unless every client's entries on every agent run 1..n with no hole and no repeat. */
function checkComplete(rows) {
  const indexes = new Map();
  for (const r of rows) {
    const key = `agent ${r.agent}, client ${r.client.toLowerCase()}`;
    if (!indexes.has(key)) indexes.set(key, []);
    indexes.get(key).push(r.index);
  }
  for (const [key, list] of indexes) {
    list.sort((x, y) => x - y);
    list.forEach((index, i) => {
      if (index !== i + 1) throw new Error(`${key}: entry ${Math.min(index, i + 1)} is missing or repeated`);
    });
  }
}

export function summarizeFeedback(rows, agents) {
  checkComplete(rows);
  const live = rows.filter((r) => !r.revoked);
  const givers = new Map(), tags = new Map();
  for (const r of live) {
    const address = r.client.toLowerCase();
    const giver = givers.get(address) ?? { entries: 0, agents: new Set() };
    giver.entries++; giver.agents.add(r.agent);
    givers.set(address, giver);
    const tag = tags.get(r.tag1) ?? { entries: 0, second: new Set() };
    tag.entries++; tag.second.add(r.tag2);
    tags.set(r.tag1, tag);
  }
  const mostFirst = (x, y) => y.entries - x.entries;
  return {
    agents,
    ratedAgents: new Set(live.map((r) => r.agent)).size,
    entries: live.length,
    revoked: rows.length - live.length,
    givers: [...givers].map(([address, g]) =>
      ({ address, entries: g.entries, agents: g.agents.size, share: g.entries / live.length })).sort(mostFirst),
    tags: [...tags].map(([tag, t]) =>
      ({ tag, entries: t.entries, share: t.entries / live.length, second: [...t.second] })).sort(mostFirst),
  };
}
