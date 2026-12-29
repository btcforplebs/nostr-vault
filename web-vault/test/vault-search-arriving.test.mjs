// An open Vault search while your own posts still come into this browser (Tory's live check 2026-12-25): it said
// "Nothing in your Vault matches" for a post that landed a moment later, and stayed that way.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { vaultSearchSession } from "../src/net/vault-search-session.js"
import { keepOrder, sectionsOf, shapeVault } from "../src/net/vault-search.js"
import { QUIET_MS, ownFillStarted, watchOwnPosts } from "../src/net/own-posts-loading.js"
import { runImportJob } from "../src/net/import-jobs.js"
import { savedOne } from "../src/net/vault-saved.js"
import { forgetAsked } from "../src/net/vault-mine.js"

const ME = "a".repeat(64), WRITER = "c".repeat(64)
let seq = 0
const ev = (pubkey, kind, content, tags = [], created_at = 1000 + ++seq) => ({ id: (++seq).toString(16).padStart(64, "0"), pubkey, kind, content, tags, created_at })
const wait = ms => new Promise(r => setTimeout(r, ms))
const store = (evs = []) => ({ evs, down: false, async query(f) {
  if (this.down) throw new Error("no answer")
  return evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey)) && (!f.ids || f.ids.includes(e.id)) && (f.until == null || e.created_at <= f.until)
    && (!f.search || e.content.toLowerCase().includes(f.search))).sort((a, b) => b.created_at - a.created_at).slice(0, f.limit ?? 250)
} })
const lands = (s, e, route = "/") => { s.evs.push(e); savedOne(route, e) }
const mem = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const ids = evs => evs.map(e => e.id)

/** A session over one outbox, its loading played by `load.on` / `load.end()`. */
function open(outbox, { on = true, net = null } = {}) {
  const seen = [], load = { on }
  const s = vaultSearchSession({ accounts: [{ pubkey: ME, stores: [outbox] }], net, onUpdate: f => seen.push(f), gapMs: 5,
    watch: (pk, tell) => { load.end = () => { load.on = false; tell({ ended: true }) }; load.quiet = () => { load.on = false; tell({ ended: false }) }; return { loading: () => load.on, stop() { load.stopped = true } } } })
  return { s, seen, load, last: () => seen.at(-1) }
}

test("your post shows in the open search when it lands, and nothing says it is missing before that", async () => {
  const outbox = store(), { s, seen, load, last } = open(outbox)
  await s.find("garden"); await wait(10)
  assert.deepEqual([last().posts.length, last().loading], [0, true])
  const post = ev(ME, 1, "my garden beds"), other = ev(ME, 1, "coffee")
  lands(outbox, other); lands(outbox, post); await wait(30)
  assert.deepEqual([ids(last().posts), last().loading], [[post.id], true])
  load.end(); await wait(20)
  assert.deepEqual([ids(last().posts), last().loading, last().pending], [[post.id], false, false])
  assert.equal(seen.some(f => !f.posts.length && !f.loading && !f.pending), false)
  s.close()
  assert.equal(load.stopped, true)
  const n = seen.length
  lands(outbox, ev(ME, 1, "garden two")); await wait(20)
  assert.equal(seen.length, n, "a closed search hears nothing")
})

test("a post stored just before the loading ends is found before anything says nothing matches", async () => {
  const outbox = store(), { s, seen, load, last } = open(outbox)
  await s.find("garden"); await wait(10)
  const like = ev(WRITER, 1, "her garden"), post = ev(ME, 1, "garden")
  outbox.evs.push(post, like, ev(ME, 7, "+", [["e", like.id]])) // stored by another tab: this one isn't told
  load.end(); await wait(20)
  assert.deepEqual([ids(last().posts), ids(last().likes)], [[post.id], [like.id]], "what came with your posts is read again too")
  assert.equal(seen.some(f => !f.posts.length && !f.loading && !f.pending), false)
  s.close()
})

test("the wait is over with nothing found: only then is it nothing, and a later post still shows", async () => {
  const outbox = store(), { s, load, last } = open(outbox)
  await s.find("garden"); await wait(10)
  load.quiet()
  assert.deepEqual([last().posts.length, last().loading, last().pending], [0, false, false])
  const post = ev(ME, 1, "garden at last")
  lands(outbox, post); await wait(20)
  assert.deepEqual(ids(last().posts), [post.id])
  s.close()
})

test("rows on screen keep their place: a newer post goes after them, a new section below; a new search sorts again", async () => {
  const liked = ev(WRITER, 1, "garden she wrote"), a = ev(ME, 1, "garden a", [], 500), b = ev(ME, 1, "garden b", [], 400), c = ev(ME, 1, "garden c", [], 900)
  const outbox = store([liked, ev(ME, 7, "+", [["e", liked.id]])]), { s, last } = open(outbox)
  await s.find("garden"); await wait(10)
  assert.deepEqual(ids(last().likes), [liked.id])
  lands(outbox, a); lands(outbox, b); await wait(30)
  assert.deepEqual(ids(last().posts), [a.id, b.id])
  lands(outbox, c); await wait(30)
  assert.deepEqual(ids(last().posts), [a.id, b.id, c.id])
  assert.deepEqual(sectionsOf(last()).slice(0, 2).map(x => x.id), ["likes", "posts"])
  await s.find("garden "); await wait(10)
  assert.deepEqual(ids(last().posts), [c.id, a.id, b.id])
  assert.equal(sectionsOf(last())[0].id, "posts")
  s.close()
})

test("keepOrder: what is gone goes, hashtags and links hold too", () => {
  const n = (text, at) => ev(ME, 1, text, [], at), x = n("garden #gardenbed https://a.example", 1), y = n("garden #gardening https://b.example", 2)
  const shape = own => shapeVault([{ pubkey: ME, own }], "garden")
  const kept = keepOrder(shape([x]), shape([y, x]))
  assert.deepEqual([kept.hashtags, kept.links.map(l => l.url)], [["gardenbed", "gardening"], ["https://a.example", "https://b.example"]])
  assert.deepEqual(ids(keepOrder(kept, shape([y])).posts), [y.id])
})

test("a store too busy to answer takes no row away; a deleted post goes", async () => {
  const post = ev(ME, 1, "garden"), outbox = store([post]), { s, last } = open(outbox)
  await s.find("garden"); await wait(10)
  outbox.down = true
  savedOne("/", ev(ME, 1, "garden two")); await wait(20)
  assert.deepEqual(ids(last().posts), [post.id])
  outbox.down = false
  outbox.evs.length = 0
  savedOne("/", ev(ME, 5, "", [["e", post.id]])); await wait(20)
  assert.equal(last().posts.length, 0)
  s.close()
})

test("posts landing ask no relay anything; other people's notes don't start a read", async () => {
  forgetAsked()
  const asked = [], liked = "d".repeat(64)
  const net = { latestBookmarks: async () => { asked.push("list"); return null }, privateMarks: () => new Set(["e:" + "e".repeat(64)]), onPrivate: () => () => {},
    marks: async (pub, priv) => { asked.push(["marks", pub, priv]); return new Map() }, notes: async i => { asked.push(["notes", i]); return [] }, save() {} }
  const outbox = store([ev(ME, 7, "+", [["e", liked]])]), { s, seen, load } = open(outbox, { net })
  await s.find("garden"); await wait(20)
  const before = JSON.stringify(asked)
  lands(outbox, ev(ME, 1, "garden")); await wait(20)
  assert.equal(JSON.stringify(asked), before)
  const n = seen.length
  savedOne("/feed", ev(WRITER, 1, "garden")); await wait(20)
  assert.equal(seen.length, n)
  load.end(); await wait(20)
  assert.equal(JSON.stringify(asked).includes("garden"), false, "typed words never leave")
  for (const a of asked.filter(x => x[0] === "marks")) assert.deepEqual(a, ["marks", [], ["e:" + "e".repeat(64)]], "a private bookmark is only ever asked for as private")
  s.close()
})

test("loading: a first fill and a running setup count, and it ends when they do", async () => {
  const storage = mem(), told = [], w = watchOwnPosts(ME, x => told.push(x.ended), { storage, online: () => true })
  assert.equal(w.loading(), false)
  const end = ownFillStarted(ME)
  assert.equal(w.loading(), true)
  end(); end()
  assert.deepEqual([w.loading(), told], [false, [false, true]])
  let finish
  const ctx = { vault: { outbox: {} }, session: { pubkey: ME }, account: { relays: { read: [], write: ["wss://a.example"] }, follows: [] } }
  const done = new Promise(r => runImportJob(ctx, "setup", { storage, done: r, deps: { run: () => new Promise(f => { finish = f }) } }))
  await wait(5)
  assert.equal(w.loading(), true)
  finish(); await done
  assert.deepEqual([w.loading(), told], [false, [false, true, false, true]])
  w.stop()
})

test("a job that never ends stops counting QUIET_MS after the last post, and opening the search again doesn't restart it", t => {
  t.mock.timers.enable({ apis: ["setTimeout", "Date"], now: 1_000_000 })
  const storage = mem(), told = []
  storage.setItem(`nv-import-jobs:${ME}`, JSON.stringify({ version: 1, account: ME, jobs: [{ name: "setup", status: "running", started_at: 5 }] }))
  const w = watchOwnPosts(ME, x => told.push(x.ended), { storage, online: () => true })
  t.mock.timers.tick(QUIET_MS - 1000)
  assert.equal(w.loading(), true)
  savedOne("/", ev(ME, 1, "one more"))
  t.mock.timers.tick(QUIET_MS - 1000)
  assert.deepEqual([w.loading(), told], [true, []])
  t.mock.timers.tick(1000)
  assert.deepEqual([w.loading(), told], [false, [false]])
  w.stop()
  const again = watchOwnPosts(ME, () => {}, { storage, online: () => true })
  assert.equal(again.loading(), false)
  again.stop()
  assert.equal(watchOwnPosts("b".repeat(64), () => {}, { storage, online: () => true }).loading(), false, "another account's isn't this one's")
})

test("the screen says loading before it says nothing, and prepareVault marks its fill", () => {
  const src = readFileSync(new URL("../src/screens/VaultSearch.jsx", import.meta.url), "utf8")
  assert.ok(src.indexOf("total === 0 && found.loading") > 0 && src.indexOf("total === 0 && found.loading") < src.indexOf("Nothing in your Vault matches"))
  assert.match(readFileSync(new URL("../src/net/vault-ready.js", import.meta.url), "utf8"), /ownFillStarted\(pubkey\)[^]*notes\.then\(ownIn, ownIn\)/)
})
