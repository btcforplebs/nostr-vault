// A follow made while Restore, Recover a List or Nuclear unfollow is running is never lost (Tron's review of PR 4131,
// from Tron's tests): made while they read slow relays, or still at the signer when they start. Pretend relays that
// answer with what they held when asked, throwaway keys: nothing leaves this process.
import "./support/no-network.mjs"
import { draw } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { setFollow } from "../src/net/follows.js"
import { restoreList } from "../src/net/follow-backup.js"
import { nuclearUnfollow, undoNuclear } from "../src/net/nuclear-unfollow.js"
import { saveMerged } from "../src/net/list-merge-save.js"
import { pool } from "../src/net/pool.js"
const { NuclearPanel } = await import("../src/screens/WotNuclear.jsx")

const pk = () => getPublicKey(generateSecretKey()), now = () => Math.floor(Date.now() / 1000), wait = ms => new Promise(r => setTimeout(r, ms))
const R = ["wss://one.example", "wss://two.example"]
const memory = () => { const m = new Map(); return { all: async () => [...m.values()], put: async s => m.set(s.id, s), remove: async id => m.delete(id) } }

/** An account following a and b. `hold`: the first signature waits for it. */
function account(hold) {
  const sk = generateSecretKey(), me = getPublicKey(sk), a = pk(), b = pk(), d = pk(), store = memory()
  const list = (people, ago) => finalizeEvent({ kind: 3, created_at: now() - ago, tags: people.map(p => ["p", p]), content: "" }, sk)
  const held = [list([a, b], 60)]
  const find = f => held.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.ids || f.ids.includes(e.id))).sort((x, y) => y.created_at - x.created_at).slice(0, 1)
  const publish = (urls, ev) => { held.push(ev); return urls.map(() => Promise.resolve("")) }
  const slow = ms => async (_url, f) => { const events = find(f); await wait(ms); return { events, answered: true } }
  let asked = 0
  const ctx = { session: { pubkey: me, method: "nip07" }, signer: { signEvent: async t => { if (!asked++) await hold; return finalizeEvent(t, sk) } },
    account: { follows: [a, b], relays: { read: R, write: R, listed: R } },
    vault: { lists: { query: async f => find(f) }, outbox: { query: async f => find(f), event: async () => ({ ok: true, message: "" }) } } }
  pool.publish = publish
  return { ctx, a, b, d, held, store, publish, slow, list, newest: () => held.filter(e => e.kind === 3).sort((x, y) => y.created_at - x.created_at)[0],
    follow: target => setFollow({ vault: ctx.vault, signer: ctx.signer, pubkey: me, target, follow: true, readRelays: R, writeRelays: R, ownRelays: R, ask: slow(5), publish }).then(() => "ok", e => String(e.message)) }
}
const said = p => p.then(() => "ok", e => String(e.message))
const RUN = {
  Restore: (acc, ms) => said(restoreList({ ctx: acc.ctx, old: acc.list([acc.a, acc.b, acc.d], 900), shown: acc.held[0], store: acc.store, ask: acc.slow(ms) })),
  "Recover a List": (acc, ms) => said(saveMerged(acc.ctx, 3, { base: acc.held[0], tags: [["p", acc.a], ["p", acc.b], ["p", acc.d]], publish: acc.publish, store: acc.store,
    latest: async () => { const event = acc.newest(); await wait(ms); return { event, checked: true } } })),
  "Nuclear's Undo": (acc, ms) => said(undoNuclear({ ctx: acc.ctx, base: acc.list([acc.a, acc.b, acc.d], 900), event: acc.held[0], store: acc.store, ask: acc.slow(ms) })),
  // The real panel, pressed through; only the relays are handed in.
  "Nuclear unfollow": async (acc, ms) => {
    let result
    const unfollow = o => { const p = nuclearUnfollow({ ...o, store: acc.store, ask: acc.slow(ms), publish: acc.publish }); result = said(p); return p }
    const c = await draw(NuclearPanel, { ctx: acc.ctx, target: acc.b, cut: [], unfollow })
    await c.press("Show list"); await c.press(/^Unfollow 1 person/)
    const go = c.root.all(n => n.localName === "button" && /^Unfollow 1 person/.test(n.textContent)).at(-1)
    await c.fire(go, "click")
    while (!result) await wait(20)
    const r = await result
    c.unmount()
    return r
  },
}

for (const [name, run] of Object.entries(RUN)) {
  test(`${name} reading slow relays: a follow made meanwhile is kept`, async () => {
    const acc = account(), c = pk()
    const running = run(acc, 1500)
    await wait(name === "Nuclear unfollow" ? 900 : 50)
    const [follow, r] = [await acc.follow(c), await running]
    assert.equal(follow, "ok"); assert.equal(r, "ok")
    assert.ok(acc.newest().tags.some(t => t[1] === c), "the follow that said it worked is in the list")
  })
  test(`a follow at the signer when ${name} starts is kept`, async () => {
    let sign
    const acc = account(new Promise(r => { sign = r })), c = pk()
    const following = acc.follow(c)
    await wait(1100) // the next list's second is a later one
    const running = run(acc, 5)
    await wait(name === "Nuclear unfollow" ? 1000 : 300)
    sign()
    assert.equal(await following, "ok")
    const r = await running
    assert.ok(acc.newest().tags.some(t => t[1] === c), `kept; ${name}: ${r}`)
    if (name === "Nuclear unfollow") { assert.equal(r, "ok"); assert.ok(!acc.newest().tags.some(t => t[1] === acc.b), "and the cut is made") }
    else assert.match(r, /changed since you looked/)
  })
}
