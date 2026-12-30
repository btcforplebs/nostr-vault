// Muted words in a thread are one row, "Thread contains muted words" with Show (net/muted-thread.js), in both feed layouts
// and on the thread screen, and Show never brings back a muted person. Drawn for real in a small fake page.
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { h, render } from "preact"
import { act } from "preact/test-utils"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { Node, load } from "./message-dom.mjs"

const { FeedRows } = await load("/src/components/FeedRows.jsx")
const { ThreadScreen } = await load("/src/screens/ThreadScreen.jsx")
const { loadBlocks, resetBlocks } = await load("/src/net/blocks.js")
const { forgetWordShown } = await load("/src/net/word-hidden.js")
const { foldFeed } = await load("/src/net/muted-thread.js")
const { roots } = await load("/src/net/feed-roots.js")

const keys = Array.from({ length: 4 }, generateSecretKey), [me, ann, bob, bad] = keys, ME = getPublicKey(me), BAD = getPublicKey(bad)
let at = Math.floor(Date.now() / 1000) - 5000
const note = (sk, content, tags = []) => finalizeEvent({ kind: 1, content, tags, created_at: at++ }, sk)
const reply = (sk, content, root, parent = root) => note(sk, content, parent === root ? [["e", root.id, "", "root"]] : [["e", root.id, "", "root"], ["e", parent.id, "", "reply"]])
const ROW = "Thread contains muted words", OLD = "Hidden: muted word"

const store = evs => ({ query: async f => evs.filter(e => (!f.ids || f.ids.includes(e.id)) && (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey)) && (!f["#e"] || e.tags.some(t => t[0] === "e" && f["#e"].includes(t[1])))), event: async () => ({ ok: true }) })
const list = finalizeEvent({ kind: 10000, content: "", created_at: 100, tags: [["word", "scruples"], ["p", BAD]] }, me)
const session = { pubkey: ME, method: "readonly" }
Object.defineProperty(globalThis, "navigator", { value: { onLine: false }, configurable: true }) // the saved thread alone: no relay

const drawn = []
const settle = async () => { for (let i = 0; i < 12; i++) await act(() => new Promise(r => setTimeout(r, 4))) }
const draw = async v => { const host = new Node(1, "div"); drawn.push(host); await act(() => render(v, host)); await settle(); return host }
const rows = host => host.cls("hidden-post").map(n => n.childNodes[1].text)
const show = async host => { await act(() => host.cls("hidden-post")[0].all(n => n.localName === "button")[0].on.click()); await settle() }
const times = (host, s) => host.text.split(s).length - 1
const feed = (notes, layout) => draw(h(FeedRows, { notes, layout, memoryOnly: true }))
const thread = (evs, id) => draw(h(ThreadScreen, { id, ctx: { session, signer: { readOnly: true }, vault: { feed: store(evs), outbox: store([list]) }, account: { relays: { read: [], write: [] }, follows: keys.map(k => getPublicKey(k)) } } }))

beforeEach(async () => {
  await act(() => drawn.splice(0).forEach(host => render(null, host)))
  forgetWordShown(); resetBlocks(); roots.clear()
  await loadBlocks({ vault: { outbox: store([list]) }, session }, [], { opener: { reason: "test" } })
})

// A first post with the word, answered; and one without, where only replies have it.
const m = note(ann, "all about scruples"), m1 = reply(bob, "first answer", m), mBad = reply(bad, "from a muted person", m), m2 = reply(ann, "second answer", m, m1)
const r = note(ann, "a fine day"), r1 = reply(bob, "readable one", r), r2 = reply(bob, "scruples one", r), r2a = reply(ann, "under the hidden one", r, r2), r2bad = reply(bad, "muted person below it", r, r2)
const r3 = reply(ann, "scruples two", r), r4 = reply(bob, "readable two", r)
const A = [m, m1, mBad, m2], B = [r, r1, r2, r2a, r2bad, r3, r4]

for (const layout of ["threaded", "expanded"]) test(`${layout} feed: a first post with a muted word makes the thread one row; Show opens it, never the muted person`, async () => {
  const notes = A.filter(e => e !== mBad || layout === "threaded").reverse() // the feed's own gate takes the person out; the card does too
  const host = await feed(notes, layout)
  assert.deepEqual(rows(host), [ROW])
  for (const t of ["all about", "first answer", "second answer", "muted person"]) assert.equal(times(host, t), 0, t)
  await show(host)
  assert.deepEqual(rows(host), [])
  for (const t of ["all about", "first answer", "second answer"]) assert.ok(times(host, t) > 0, t)
  assert.equal(times(host, "muted person"), 0)
})

test("threaded feed: only replies have it: one row where the first would be, the rest reads, Show puts each in its place", async () => {
  const host = await feed([...B].reverse(), "threaded")
  assert.deepEqual(rows(host), [ROW])
  const order = ["a fine day", "readable one", ROW, "readable two"].map(t => host.text.indexOf(t))
  assert.ok(order.every((n, i) => n >= 0 && (!i || n > order[i - 1])), String(order))
  for (const t of ["scruples", "under the hidden one", "muted person"]) assert.equal(times(host, t), 0, t)
  await show(host)
  assert.deepEqual(rows(host), [])
  const open = ["a fine day", "readable one", "scruples one", "under the hidden one", "scruples two", "readable two"].map(t => host.text.indexOf(t))
  assert.ok(open.every((n, i) => n >= 0 && (!i || n > open[i - 1])), `all of them, none left in the fold: ${open}`)
  assert.equal(times(host, "muted person"), 0)
})

test("a single post with no thread around it keeps its own row, in either layout", async () => {
  for (const layout of ["threaded", "expanded"]) {
    forgetWordShown()
    const host = await feed([m, r], layout)
    assert.deepEqual(rows(host), [OLD])
    await show(host)
    assert.ok(times(host, "all about scruples") > 0)
  }
})

test("full cards: each thread is a row of its own, where its first hidden post was", () => {
  const blocked = Object.assign(new Set([BAD]), { words: ["scruples"], hashtags: new Set(), threads: new Set() })
  const other = note(bob, "scruples elsewhere"), notes = [r4, r3, other, m2, r2a, r2, m1, r1, m, r]
  const got = foldFeed(notes, blocked).items.map(n => (n.fold ? `row ${n.rootId === m.id ? "m" : "r"}` : n.content))
  assert.deepEqual(got, ["readable two", "row r", "scruples elsewhere", "row m", "readable one", "a fine day"])
  const all = foldFeed(notes, blocked, new Set([m.id, r.id]))
  assert.deepEqual(all.items, notes)
  assert.deepEqual(all.open, new Set([m.id, m1.id, m2.id, r2.id, r2a.id, r3.id]))
  assert.equal(foldFeed(notes, new Set()).items, notes)
})

test("thread screen: one row, opened from the first post or from any reply; Show opens it all but the muted person", async () => {
  for (const id of [m.id, m1.id, m2.id]) {
    const host = await thread(A, id)
    assert.deepEqual(rows(host), [ROW], id === m.id ? "first post" : "reply")
    for (const t of ["all about", "first answer", "second answer", "muted person", "someone you blocked"]) assert.equal(times(host, t), 0, t)
    await show(host)
    assert.deepEqual(rows(host), [])
    for (const t of ["all about", "first answer", "second answer"]) assert.ok(times(host, t) > 0, t)
    assert.equal(times(host, "muted person"), 0)
  }
})

test("thread screen: only replies have it: one row, the rest reads, and leaving the thread folds it again", async () => {
  const host = await thread(B, r.id)
  assert.deepEqual(rows(host), [ROW])
  const order = ["a fine day", "readable one", ROW, "readable two"].map(t => host.text.indexOf(t))
  assert.ok(order.every((n, i) => n >= 0 && (!i || n > order[i - 1])), String(order))
  for (const t of ["scruples", "under the hidden one", "muted person"]) assert.equal(times(host, t), 0, t)
  await show(host)
  for (const t of ["scruples one", "under the hidden one", "scruples two"]) assert.ok(times(host, t) > 0, t)
  assert.equal(times(host, "muted person"), 0)
  assert.deepEqual(rows(await thread(B, r.id)), [ROW])
})

test("a muted person's own first post stays theirs: no row and no Show, even with the word in it", async () => {
  const theirs = note(bad, "scruples from them"), answer = reply(bob, "an answer", theirs)
  const host = await thread([theirs, answer], theirs.id)
  assert.equal(host.cls("hidden-post").length, 0)
  assert.match(host.text, /someone you blocked/)
  assert.equal(times(host, "scruples from them"), 0)
})
