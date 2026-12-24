// Follow with slow, silent or refusing relays (bad relays, item 6). A follow list is built on the newest list any relay
// sent before its wait ended, finished or not, so a follow waits for every relay; only one that refuses the request
// ends its own wait at once. Tron's 13 cases (PR #4219 review), with the real setFollow and askRelay over fake sockets
// and every time cut to a twentieth (6 s -> 300 ms).
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { askRelay, followsOf, setFollow } from "../src/net/follows.js"
import { pool } from "../src/net/pool.js"

const wait = ms => new Promise(r => setTimeout(r, ms))
const pk = () => getPublicKey(generateSecretKey())
const S = Math.floor(Date.now() / 1000)
const people = Array.from({ length: 40 }, pk)
const [A, B, C, D] = ["a", "b", "c", "d"].map(n => `wss://${n}.example`), INDEX = "wss://purplepag.es"
const WAIT = 300

// url + account -> what that relay does: { ev, at: ms the list is sent, eose: ms (none: never), closed: ms }
const scripts = new Map()
pool.ensureRelay = async url => ({
  subscribe([f], p) {
    const r = scripts.get(f.authors[0])?.[url] ?? {}, timers = []
    if (r.ev) timers.push(setTimeout(() => p.onevent(r.ev), r.at ?? 1))
    if (r.eose != null) timers.push(setTimeout(() => p.oneose(), r.eose))
    if (r.closed != null) timers.push(setTimeout(() => p.onclose("rate-limited: slow down"), r.closed))
    return { close() { timers.forEach(clearTimeout) } }
  },
})

/** One follow or unfollow. `make(list)` -> { app: the list this browser holds, relays }. -> what went out, or why not */
async function change(make, { signMs = 0, follow = true } = {}) {
  const sk = generateSecretKey(), me = getPublicKey(sk), sent = [], saved = [], signed = []
  const { app, relays } = make((n, ago) => finalizeEvent({ kind: 3, created_at: S - ago, tags: people.slice(0, n).map(p => ["p", p]), content: "" }, sk))
  scripts.set(me, relays)
  const target = follow ? pk() : people[0], t0 = Date.now()
  const vault = { outbox: { query: async () => [app], event: async ev => { saved.push(ev); return { ok: true, message: "" } } } }
  const signEvent = async t => { signed.push(t); await wait(signMs); return finalizeEvent(t, sk) }
  let error = null
  try {
    await setFollow({ vault, signer: { signEvent }, pubkey: me, target, follow, readRelays: [], writeRelays: [A, B, C, D], ownRelays: [A, B, C, D],
      known: app, appCount: followsOf(app).length, ask: (url, f) => askRelay(url, f, WAIT), publish: (urls, ev) => { sent.push(ev); return urls.map(async () => "") } })
  } catch (e) { error = e }
  return { sent, saved, signed, error, target, ms: Date.now() - t0 }
}
/** A, B and C agree on `list`; D does `d`. Every index relay answers, with nothing unless `index` says otherwise. */
const agree = (list, d, index = { eose: 1 }) => ({ [A]: { ev: list, eose: 2 }, [B]: { ev: list, eose: 2 }, [C]: { ev: list, eose: 2 }, [D]: d, "wss://primus.nostr1.com": { eose: 1 }, "wss://user.kindpag.es": { eose: 1 }, [INDEX]: index })

/** The follow went out on the first `n` people's list, whole. */
const builtOn = (r, n) => {
  assert.equal(r.error, null)
  assert.equal(r.sent.length, 1)
  assert.deepEqual(followsOf(r.sent[0]), [...people.slice(0, n), r.target])
}
const nothingWentOut = (r, code) => {
  assert.equal(r.error?.code, code)
  assert.equal(r.sent.length + r.saved.length + r.signed.length, 0)
}

const old = l => l(30, 600), newer = l => l(33, 60)
const CASES = [
  ["0: every relay agrees and answers", l => ({ app: old(l), relays: agree(old(l), { ev: old(l), eose: 2 }) }), {}, r => builtOn(r, 30)],
  ["1: the newer list is on one slow relay (another device just followed 3 people)", l => ({ app: old(l), relays: agree(old(l), { ev: newer(l), at: 150, eose: 151 }) }), {}, r => builtOn(r, 33)],
  ["2: the newer list arrives early, from a relay that never says it's finished", l => ({ app: old(l), relays: agree(old(l), { ev: newer(l), at: 3 }) }), {}, r => builtOn(r, 33)],
  ["3: as 2, with the signer open for a while", l => ({ app: old(l), relays: agree(old(l), { ev: newer(l), at: 3 }) }), { signMs: 150 }, r => builtOn(r, 33)],
  ["4: the newer list arrives at 2 s, and the signer takes 3 s", l => ({ app: old(l), relays: agree(old(l), { ev: newer(l), at: 100, eose: 101 }) }), { signMs: 150 }, r => builtOn(r, 33)],
  ["5: most relays and the app hold a cut-down list, one slow relay the last full one", l => ({ app: l(4, 60), relays: agree(l(4, 60), { ev: old(l), at: 150, eose: 151 }) }), {}, r => nothingWentOut(r, "shrink")],
  ["6: as 5, the full list arrives early and the relay never finishes", l => ({ app: l(4, 60), relays: agree(l(4, 60), { ev: old(l), at: 3 }) }), {}, r => nothingWentOut(r, "shrink")],
  ["7: unfollowing the only follow while a slow relay holds a newer list of 9", l => ({ app: l(1, 600), relays: agree(l(1, 600), { ev: l(9, 60), at: 150, eose: 151 }) }), { follow: false },
    r => { assert.equal(r.error, null); assert.deepEqual(followsOf(r.sent[0]), people.slice(1, 9)) }],
  ["8: the newer list is only on purplepag.es, slowly", l => ({ app: old(l), relays: agree(old(l), { ev: old(l), eose: 2 }, { ev: newer(l), at: 150, eose: 151 }) }), {}, r => builtOn(r, 33)],
  ["9: one relay refuses: the others' list, without its wait", l => ({ app: old(l), relays: agree(old(l), { closed: 2 }) }), {}, r => { builtOn(r, 30); assert.ok(r.ms < WAIT - 50, `${r.ms} ms`) }],
  ["9b: one relay sends the newer list and then refuses", l => ({ app: old(l), relays: agree(old(l), { ev: newer(l), at: 1, closed: 3 }) }), {}, r => builtOn(r, 33)],
  ["10: the app holds the newer list, the relays an older one", l => ({ app: newer(l), relays: agree(old(l), { ev: old(l), at: 150, eose: 151 }) }), {}, r => builtOn(r, 33)],
  ["11: two of four refuse: refused, at once", l => ({ app: old(l), relays: { ...agree(old(l), { closed: 2 }), [C]: { closed: 2 } } }), {}, r => { nothingWentOut(r, "relays"); assert.ok(r.ms < WAIT - 50, `${r.ms} ms`) }],
  // Past the wait, as before this change: the list isn't seen.
  ["12: the newer list comes after the whole wait", l => ({ app: old(l), relays: agree(old(l), { ev: newer(l), at: 350, eose: 351 }) }), {}, r => { builtOn(r, 30); assert.ok(r.ms >= WAIT - 5) }],
]
for (const [name, make, opts, check] of CASES) test(`follow, case ${name}`, async () => check(await change(make, opts)))

test("askRelay: a relay that refuses is no answer at once, and what it sent is kept", async () => {
  const sk = generateSecretKey(), ev = finalizeEvent({ kind: 3, created_at: S, tags: [], content: "" }, sk), t0 = Date.now()
  scripts.set(ev.pubkey, { [A]: { ev, closed: 5 } })
  assert.deepEqual(await askRelay(A, { kinds: [3], authors: [ev.pubkey] }, 5000), { events: [ev], answered: false, connected: true })
  assert.ok(Date.now() - t0 < 1000)
})
