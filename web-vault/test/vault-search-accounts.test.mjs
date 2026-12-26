// The Vault's search over every account signed in, and the notes you liked long ago (search audit 2026-12-25, finding 2
// and "all accounts"): reactions are read past the store's 250-row answer, old liked notes are asked for in the
// background, results name their account, and no signer or relay is asked about another account.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { CATCH_UP, catchUp, forgetAsked, missingOf, readMine, resolveMine } from "../src/net/vault-mine.js"
import { shapeVault } from "../src/net/vault-search.js"
import { vaultSearchSession } from "../src/net/vault-search-session.js"
import { keptStore, othersMatching, storesOf } from "../src/net/vault-other-accounts.js"

const ME = "a".repeat(64), ALT = "b".repeat(64), WRITER = "c".repeat(64)
let seq = 0
const hex = () => (++seq).toString(16).padStart(64, "0")
const ev = (pubkey, kind, content, tags = [], created_at = 1000 + seq) => ({ id: hex(), pubkey, kind, content, tags, created_at })
const tick = async (n = 12) => { for (let i = 0; i < n; i++) await new Promise(r => setTimeout(r, 0)) }

/** A store with Haven's own rule: more than 1,000 asked for at once is answered with 250 (haven-go/idbstore). */
const store = evs => ({ asked: [], async query(f) {
  this.asked.push(f)
  const most = f.limit > 0 && f.limit <= 1000 ? f.limit : 250
  return evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey)) && (!f.ids || f.ids.includes(e.id)) && (f.until == null || e.created_at <= f.until)
    && (!f.search || e.content.toLowerCase().includes(f.search))).sort((a, b) => b.created_at - a.created_at).slice(0, most)
} })

test("likes are read past the newest 250, page after page, even when a whole page shares one second", async () => {
  const notes = Array.from({ length: 2600 }, (_, i) => ev(WRITER, 1, `note ${i}`))
  const likes = notes.map((n, i) => ev(ME, 7, "+", [["e", n.id]], i < 1200 ? 500 : 1000 + i))
  const raw = await readMine([store(likes), store(notes)], ME)
  assert.ok(raw.likes.length >= 2400, `${raw.likes.length} likes read`) // one second holding over 1,000 is the only loss
  assert.equal(raw.likes[0].id, likes.at(-1).id)
  assert.equal(resolveMine(raw).likes.length, raw.likes.length)
  assert.deepEqual(missingOf(raw), [])
})

test("the missing notes are asked for a few at a time, once, and only what was asked for is taken", async () => {
  forgetAsked()
  const ids = Array.from({ length: 250 }, hex), asks = []
  let now = 0, most = 0
  const ask = async part => { asks.push(part); most = Math.max(most, ++now); await tick(1); now--; return [...part.slice(0, 2).map(id => ({ id })), { id: "f".repeat(64) }] }
  const got = []
  assert.equal(await catchUp(ids, { ask, onFound: evs => got.push(...evs) }), 6)
  assert.deepEqual(asks.map(a => a.length), [100, 100, 50])
  assert.ok(most <= CATCH_UP.atOnce)
  assert.equal(got.some(e => e.id === "f".repeat(64)), false)
  await catchUp(ids, { ask, onFound() {} })
  assert.equal(asks.length, 3, "a note nobody has isn't asked for again")
  const more = Array.from({ length: 10 }, hex)
  await catchUp(more, { ask: async () => { throw new Error("offline") }, onFound() {} })
  let asked = 0
  await catchUp(more, { ask: async () => { asked++; return [] }, onFound() {} })
  assert.equal(asked, 1, "an ask that failed is made again")
})

const session = (accounts, net, over = {}) => {
  const seen = []
  const s = vaultSearchSession({ accounts, net, onUpdate: f => seen.push(f), ...over })
  return { s, seen, last: () => seen.at(-1) }
}
const quietNet = o => ({ latestBookmarks: async () => null, privateMarks: () => new Set(), onPrivate: () => () => {}, marks: async () => new Map(), notes: async () => [], save() {}, ...o })

test("your own posts show before the likes are in; an old liked note comes from the relays and is saved", async () => {
  forgetAsked()
  const post = ev(ME, 1, "my marigold"), old = ev(WRITER, 1, "old marigold note")
  const outbox = store([post, ev(ME, 7, "+", [["e", old.id]])])
  let answer
  const saved = [], asked = []
  const net = quietNet({ notes: ids => { asked.push(ids); return new Promise(r => { answer = () => r([old]) }) }, save: e => saved.push(e.id) })
  const { s, last } = session([{ pubkey: ME, stores: [outbox, store([])] }], net)
  await s.find("marigold"); await tick()
  assert.deepEqual([last().posts.map(e => e.id), last().likes.length, last().pending], [[post.id], 0, true], "shown while the relays are still asked")
  assert.deepEqual(asked, [[old.id]])
  answer(); await tick()
  assert.deepEqual([last().likes.map(e => e.id), last().pending, saved], [[old.id], false, [old.id]])
  s.close()
})

test("every account is searched and each result names its own; relays hear nothing about the other accounts", async () => {
  forgetAsked()
  const mine = ev(ME, 1, "marigold here"), theirs = ev(ALT, 1, "marigold there #marigold https://x.example/a"), shared = ev(WRITER, 1, "a marigold")
  const gone = hex(), list = ev(ALT, 10003, "sealed", [["e", shared.id], ["e", gone]])
  const asked = []
  const net = quietNet({ notes: async ids => { asked.push(...ids); return [] }, marks: async (a, b) => { asked.push(...a, ...b); return new Map() } })
  const { s, last } = session([
    { pubkey: ME, stores: [store([mine, shared, ev(ME, 7, "+", [["e", shared.id]])])] },
    { pubkey: ALT, stores: [store([theirs, list, shared, ev(ALT, 7, "+", [["e", shared.id]]), ev(ALT, 7, "+", [["e", hex()]])])] },
  ], net)
  await s.find("marigold"); await tick()
  const f = last()
  assert.equal(f.accounts, 2)
  assert.deepEqual(f.posts.map(e => e.id), [theirs.id, mine.id], "newest first across the accounts")
  assert.deepEqual([f.who.posts.get(mine.id), f.who.posts.get(theirs.id)], [[ME], [ALT]])
  assert.deepEqual([f.likes.length, f.who.likes.get(shared.id)], [1, [ME, ALT]], "liked by both: once, under both")
  assert.deepEqual(f.who.bookmarks.get(shared.id), [ALT])
  assert.deepEqual([f.who.hashtags.get("marigold"), f.who.links.get("https://x.example/a")], [[ALT], [ALT]])
  assert.deepEqual(asked, [], "its missing notes and bookmarks are left alone")
  s.close()
})

test("private bookmarks count once opened, never by asking; a later search or a closed one changes nothing old", async () => {
  const secret = ev(WRITER, 1, "private marigold"), list = ev(ME, 10003, "sealed", [])
  let opened = new Set(), tell
  const net = quietNet({ privateMarks: () => opened, onPrivate: cb => { tell = cb; return () => { tell = null } } })
  const { s, seen, last } = session([{ pubkey: ME, stores: [store([list, secret])] }], net)
  await s.find("marigold"); await tick()
  assert.deepEqual([last().bookmarks.length, last().pending], [0, false])
  opened = new Set([`e:${secret.id}`]); tell(); await tick()
  assert.deepEqual(last().bookmarks.map(e => e.id), [secret.id])
  s.blocked(new Set([WRITER]))
  assert.equal(last().bookmarks.length, 0)
  const a = s.find("private"), b = s.find("nothing like it")
  await a; await b; await tick()
  assert.equal(seen.some(f => f.query === "private"), false)
  s.close()
  const n = seen.length
  await s.find("marigold"); await tick()
  assert.equal(seen.length, n)
  assert.equal(tell, null)
  const src = ["net/vault-search-session.js", "net/vault-other-accounts.js", "screens/VaultSearch.jsx"].map(f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")).join("\n").replace(/\/\/.*$|\/\*[\s\S]*?\*\//gm, "")
  assert.doesNotMatch(src, /decrypt|loadBookmarks|\.signer/, "nothing here can ask a signer")
})

test("one account: nothing to name", () => {
  const f = shapeVault([{ pubkey: ME, own: [ev(ME, 1, "a marigold")], mine: null }], "marigold")
  assert.equal(f.posts.length, 1)
  assert.equal(f.who.hashtags.size, 0)
})

// A browser store as Haven writes it (haven-go/idbstore record): { id, j, ca, k, pk }, index "pk_k_ca".
function fakeIdb(dbs) {
  const opens = [], live = new Set()
  const req = value => { const r = {}; queueMicrotask(() => { r.result = value; r.onsuccess?.() }); return r }
  globalThis.IDBKeyRange = { bound: (lo, hi) => ({ lo, hi }) }
  return { opens, live, databases: async () => Object.keys(dbs).map(name => ({ name })),
    open(name) {
      opens.push(name)
      const db = { objectStoreNames: { contains: n => n === "events" }, close: () => live.delete(db),
        transaction: (n, mode = "readonly") => { assert.equal(mode, "readonly"); return { objectStore: () => ({
          get: id => req(dbs[name].find(r => r.id === id)),
          index: ix => { assert.equal(ix, "pk_k_ca"); return { getAll: ({ lo }) => req(dbs[name].filter(r => r.pk === lo[0] && r.k === lo[1])) } } }) } } }
      live.add(db)
      return req(db)
    } }
}
const row = e => ({ id: e.id, j: JSON.stringify(e), ca: e.created_at, k: e.kind, pk: e.pubkey, tg: [] })

test("another account's notes are read from its own database, read only, closed after each read", async () => {
  const a = ev(ALT, 1, "marigold one"), b = ev(ALT, 1, "marigold two"), other = ev(ALT, 1, "tulip"), art = ev(WRITER, 30023, "x", [["d", "bread"]])
  const idb = fakeIdb({ [`haven:${ALT}:outbox`]: [a, b, other, art].map(row).concat({ id: "bad", j: "{", ca: 1, k: 1, pk: ALT }) })
  const s = keptStore(ALT, "outbox", idb)
  assert.deepEqual((await s.query({ kinds: [1], authors: [ALT], search: "MARIGOLD", limit: 500 })).map(e => e.id), [b.id, a.id])
  assert.deepEqual((await s.query({ kinds: [1], authors: [ALT], until: a.created_at, limit: 1 })).map(e => e.id), [a.id])
  assert.equal(idb.opens.length, 1, "its own notes are read once")
  assert.deepEqual((await s.query({ ids: [other.id, hex()] })).map(e => e.id), [other.id])
  assert.deepEqual((await s.query({ kinds: [30023], authors: [WRITER], "#d": ["bread"] })).map(e => e.id), [art.id])
  assert.deepEqual(await s.query({ kinds: [30023], authors: [WRITER], "#d": ["rye"] }), [])
  assert.equal(idb.live.size, 0, "nothing left open: a sign-out has to delete it")
  assert.deepEqual(await keptStore(WRITER, "outbox", idb).query({ kinds: [1], authors: [WRITER] }), [], "no database, and none made")
  assert.equal(idb.opens.some(n => n.includes(WRITER)), false)
  const vault = { outbox: {}, inbox: {}, feed: {} }
  assert.deepEqual((await othersMatching(vault, ME, [ME, ALT], "marigold", { idb, box: false })).map(e => e.id), [b.id, a.id])
  assert.equal(storesOf(vault, ME, ALT, { box: true })[0], vault.outbox, "a box keeps every account in one vault")
})
