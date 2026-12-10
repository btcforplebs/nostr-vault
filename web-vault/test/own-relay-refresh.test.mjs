// A follow tapped while the page knows none of the user's own relays looks their 10002 up first, saves it, then
// follows; only a list confirmed missing says "no relay list" (src/net/own-relay-refresh.js; iOS #3451, Logen
// 2026-12-10 beaaaac2).
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { setFollow, followsOf } from "../src/net/follows.js"
import { lookupOwnRelayList, refreshOwnRelays, outcome, INDEXERS } from "../src/net/own-relay-refresh.js"
import { DEFAULT_RELAYS } from "../src/net/pool.js"

const me = generateSecretKey(), mePk = getPublicKey(me)
const pk = () => getPublicKey(generateSecretKey())
const nowS = () => Math.floor(Date.now() / 1000)
const mine = (kind, tags, at = nowS() - 600) => finalizeEvent({ kind, created_at: at, tags, content: "" }, me)
function fakeVault(seed = []) {
  const evs = [...seed]
  return {
    saved: evs,
    outbox: {
      async query(f) { return evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey))) },
      async event(ev) { evs.push(ev); return { ok: true, message: "" } },
    },
  }
}
const four = ["wss://a.example", "wss://b.example", "wss://c.example", "wss://d.example"]
const relayList = mine(10002, four.map(u => ["r", u]))
const kind3 = mine(3, [["p", pk()], ["p", pk()]])
// `holders` answer with the user's 10002 and kind 3; `silent` never answer; everyone else answers with nothing.
const net = ({ holders = [], silent = [] } = {}) => async (url, filter) => {
  if (silent.includes(url)) return { events: [], answered: false }
  if (!holders.includes(url)) return { events: [], answered: true }
  return { events: [relayList, kind3].filter(e => filter.kinds.includes(e.kind)), answered: true }
}
const signer = { signEvent: async t => finalizeEvent(t, me) }
const okPublish = urls => urls.map(() => Promise.resolve(""))
const noWait = { waits: [1, 1], sleep: async () => {} }

test("outcome: a usable list is found; no usable write relay or every relay answering with none is none", () => {
  assert.equal(outcome(relayList, {}), "found")
  assert.equal(outcome(mine(10002, [["r", "ws://localhost:3355"]]), {}), "none")
  assert.equal(outcome(mine(10002, [["r", "wss://a.example", "read"]]), {}), "none")
  assert.equal(outcome(undefined, { asked: 5, answered: 5 }), "none")
  assert.equal(outcome(undefined, { asked: 5, answered: 4 }), "unknown")
  assert.equal(outcome(undefined, { asked: 0, answered: 0 }), "unknown")
})

test("lookup: a list on the network is verified, saved to the vault and returned", async () => {
  const vault = fakeVault()
  const asked = []
  const ask = async (url, f) => { asked.push(url); return net({ holders: [INDEXERS[0]] })(url, f) }
  const got = await lookupOwnRelayList({ vault, pubkey: mePk, relays: DEFAULT_RELAYS, ask })
  assert.equal(got.outcome, "found")
  assert.deepEqual(got.relays.listed, four)
  assert.ok(vault.saved.some(e => e.id === relayList.id))
  for (const u of [...DEFAULT_RELAYS, ...INDEXERS]) assert.ok(asked.includes(u), u)
})

test("lookup: a list already in the vault (a late sign-in answer) is used without asking", async () => {
  const got = await lookupOwnRelayList({ vault: fakeVault([relayList]), pubkey: mePk, relays: DEFAULT_RELAYS, ask: async () => assert.fail("asked") })
  assert.equal(got.outcome, "found")
})

test("lookup: a forged or someone else's list is ignored", async () => {
  const other = finalizeEvent({ kind: 10002, created_at: nowS(), tags: [["r", "wss://x.example"]], content: "" }, generateSecretKey())
  const forged = { ...relayList, tags: [["r", "wss://evil.example"]] }
  const ask = async () => ({ events: [other, forged], answered: true })
  const got = await lookupOwnRelayList({ vault: fakeVault(), pubkey: mePk, relays: DEFAULT_RELAYS, ask })
  assert.equal(got.outcome, "none")
})

test("refresh: relays that don't answer are asked again; a list that turns up then is used", async () => {
  let round = 0
  const ask = async (url, f) => (round >= 2 ? net({ holders: [INDEXERS[0]] }) : net({ silent: [INDEXERS[0]] }))(url, f)
  const sleeps = []
  const got = await refreshOwnRelays({ vault: fakeVault(), pubkey: mePk, relays: DEFAULT_RELAYS, ask },
    { waits: [3000, 6000], sleep: async ms => { sleeps.push(ms); round++ } })
  assert.equal(got.outcome, "found")
  assert.deepEqual(sleeps, [3000, 6000])
})

test("follow with no own relays known: looks the 10002 up, saves it, then follows on those relays", async () => {
  const vault = fakeVault()
  const sent = []
  const publish = (urls, ev) => { sent.push(...urls); return okPublish(urls) }
  const r = await setFollow({ vault, signer, pubkey: mePk, target: pk(), follow: true, readRelays: DEFAULT_RELAYS, writeRelays: DEFAULT_RELAYS,
    ownRelays: [], ask: net({ holders: [...four, INDEXERS[0]] }), publish, refreshRelays: o => refreshOwnRelays(o, noWait) })
  assert.equal(followsOf(r.event).length, 3)
  assert.ok(vault.saved.some(e => e.kind === 10002))
  for (const u of four) assert.ok(sent.includes(u), u)
})

test("follow with no own relays known: a list confirmed missing shows the new no-relay-list text", async () => {
  await assert.rejects(setFollow({ vault: fakeVault(), signer, pubkey: mePk, target: pk(), follow: true, writeRelays: DEFAULT_RELAYS,
    ownRelays: [], ask: net(), publish: okPublish, refreshRelays: o => refreshOwnRelays(o, noWait) }),
  { code: "noRelayList", message: "Couldn't follow: your account has no relay list yet, so your follow list has nowhere to go. Nothing changed. Add a relay in Settings › Relays, then try again." })
})

test("follow with no own relays known: relays still silent after the retries never say 'no relay list'", async () => {
  await assert.rejects(setFollow({ vault: fakeVault(), signer, pubkey: mePk, target: pk(), follow: false, writeRelays: DEFAULT_RELAYS,
    ownRelays: [], ask: net({ silent: [DEFAULT_RELAYS[0]] }), publish: okPublish, refreshRelays: o => refreshOwnRelays(o, noWait) }),
  { code: "relayListUnknown", message: /^Couldn't unfollow: your relay list couldn't be checked/ })
})
