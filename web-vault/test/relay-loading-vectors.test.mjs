// The shared relay-loading vectors (docs/relay-loading/vectors.json, lane R0) against the web twin: relay-directory.js
// (normalize, directory), planner.js (router, planner merge and replan) and cursor-book.js (planner cursor). The pool
// section is the engine's (E2): the web pool is pool.js, capped at 24 (under the 30).
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { relayKey, parseLists, freshness, RelayDirectory, INDEXERS, INDEX_ONLY } from "../src/net/relay-directory.js"
import { postsPlan, repliesRelays, noteTiers, mentionsRelays, dmSendRelays, dmReadRelays, publishRelays, mergeAsks } from "../src/net/planner.js"
import { advance, CursorBook } from "../src/net/cursor-book.js"
import { MAX_OPEN_RELAYS } from "../src/net/pool.js"

const V = JSON.parse(fs.readFileSync(new URL("../../docs/relay-loading/vectors.json", import.meta.url)))
const C = V.constants
const DEAD = new Set(C.dead)
const dead = k => DEAD.has(k)
const gen = g => Array.from({ length: g.count }, (_, n) => `${g.prefix}${String(n).padStart(g.pad, "0")}`)
const obj = m => Object.fromEntries([...m].map(([k, v]) => [k, v]))

test("constants match the web twin", () => {
  assert.deepEqual(INDEXERS, C.indexers)
  assert.deepEqual([...INDEX_ONLY].sort(), [...C.index_only].sort())
  assert.ok(MAX_OPEN_RELAYS <= C.pool_cap, "the web pool stays under the public socket cap")
})

for (const c of V.normalize) test(`normalize ${JSON.stringify(c.in)}`, () => assert.equal(relayKey(c.in), c.out))

for (const c of V.directory.parse) test(`directory.parse: ${c.name}`, () => {
  const got = parseLists(c.events)
  assert.deepEqual(Object.fromEntries([...got].map(([pk, l]) => [pk, { write: l.write, read: l.read, dm: l.dm }])), c.want)
})

for (const c of V.directory.freshness) test(`directory.freshness: ${c.name}`, () => assert.equal(freshness(c.entry, c.now), c.want))

// A manual clock: timers fire when the test moves time on.
function clock() {
  let t = 0
  const timers = []
  return {
    now: () => t,
    timer: (fn, ms) => { timers.push({ at: t + ms, fn }); return timers.length },
    async to(ms) {
      for (;;) {
        timers.sort((a, b) => a.at - b.at)
        const next = timers[0]
        if (!next || next.at > ms) break
        timers.shift(); t = next.at; next.fn()
        await new Promise(r => setImmediate(r))
      }
      t = ms
    },
  }
}

for (const c of V.directory.batching) test(`directory.batching: ${c.name}`, async () => {
  const k = clock(), sent = []
  let release
  const hold = new Promise(r => { release = r })
  const query = async (relays, filter) => { sent.push({ at_ms: k.now(), authors: filter.authors, kinds: filter.kinds, relays }); await hold; return [] }
  const dir = new RelayDirectory({ query, ownRead: () => c.own_read, storage: null, now: k.now, timer: k.timer })
  for (const pk of c.fresh) dir.file([{ id: "x" + pk, pubkey: pk, kind: 10002, created_at: 1, tags: [] }])
  // In flight: an ask already out for them.
  if (c.in_flight.length) { dir.get(c.in_flight); await k.to(0); await k.to(C.directory_batch_window_ms); sent.length = 0 }
  const base = k.now()
  for (const a of c.asks) {
    await k.to(base + a.t_ms)
    dir.get(a.pubkeys ?? gen(a.generate))
  }
  await k.to(base + 10_000)
  release()
  const rel = sent.map(s => ({ ...s, at_ms: s.at_ms - base }))
  if (c.want) assert.deepEqual(rel, c.want)
  else {
    assert.deepEqual(rel.map(s => s.authors.length), c.want_split)
    assert.equal(rel[0].authors[0], c.want_first_author)
    assert.equal(rel.at(-1).authors.at(-1), c.want_last_author)
  }
})

const listsOf = w => new Map(Object.entries(w))
for (const c of V.router.posts) test(`router.posts: ${c.name}`, () => {
  let authors = c.authors, lists
  if (authors.generate) {
    authors = gen(authors.generate)
    lists = new Map(authors.map((pk, n) => [pk, [c.write.generate.relay.replace("{n}", String(n).padStart(c.write.generate.pad, "0"))]]))
  } else lists = listsOf(c.write)
  const got = postsPlan(authors, lists, c.own_read, { dead, unavailable: c.unavailable ?? [], publicFallback: c.public_fallback, maxExtra: c.max_extra ?? C.posts_max_extra, coverage: C.posts_coverage })
  if (c.want) {
    assert.deepEqual(obj(got.extra), c.want.extra)
    assert.deepEqual(got.ownOnly, c.want.own_only)
    assert.deepEqual(got.noList, c.want.no_list)
    assert.deepEqual(obj(got.fallback), c.want.fallback)
  } else {
    const keys = [...got.extra.keys()].sort()
    assert.equal(keys.length, c.want_extra_count)
    assert.equal(keys[0], c.want_extra_first)
    assert.equal(keys.at(-1), c.want_extra_last)
  }
})

for (const c of V.router.replies) test(`router.replies: ${c.name}`, () =>
  assert.deepEqual(repliesRelays(c.own_read, c.note.hint, c.lists[c.note.author]?.read ?? null, { dead }), c.want))
for (const c of V.router.note) test(`router.note: ${c.name}`, () =>
  assert.deepEqual(noteTiers(c.note.hint, c.lists[c.note.author]?.write ?? null, { dead }), c.want_tiers))
for (const c of V.router.mentions) test(`router.mentions: ${c.name}`, () => assert.deepEqual(mentionsRelays(c.own_read, { dead }), c.want))
for (const c of V.router.dm_send) test(`router.dm_send: ${c.name}`, () => assert.deepEqual(dmSendRelays(c.lists[c.recipient]?.dm, { dead }), c.want))
for (const c of V.router.dm_read) test(`router.dm_read: ${c.name}`, () => assert.deepEqual(dmReadRelays(c.own_dm, { dead }), c.want))
for (const c of V.router.publish) test(`router.publish: ${c.name}`, () =>
  assert.deepEqual(publishRelays(c.own_write, c.tagged, pk => c.lists[pk]?.read ?? null, { dead }), c.want))

const expandFilter = f => f.authors?.generate ? { ...f, authors: gen(f.authors.generate) } : f
const summarize = f => {
  const { authors, ...rest } = f
  return authors ? { ...rest, authors_count: authors.length, authors_first: authors[0], authors_last: authors.at(-1) } : rest
}
for (const c of V.planner.merge) test(`planner.merge: ${c.name}`, () => {
  const got = mergeAsks(c.asks.map(a => ({ ...a, filter: expandFilter(a.filter) })))
  assert.deepEqual(got.map(r => ({ ...r, filters: r.filters.map(summarize) })), c.want)
})

for (const c of V.planner.cursor) test(`planner.cursor: ${c.name}`, () => {
  if (c.book) {
    const book = new CursorBook(c.limit)
    for (const [k, u] of Object.entries(c.book)) book.set(k, u)
    book.applyPage(c.apply.key, c.apply.page)
    assert.deepEqual(book.points(), c.want_book)
  } else assert.deepEqual(advance(c.until, c.page, c.limit), c.want)
})

for (const c of V.planner.replan) test(`planner.replan: ${c.name}`, () => {
  const lists = listsOf(c.write)
  const first = postsPlan(c.authors, lists, c.own_read, { dead, coverage: c.coverage })
  assert.deepEqual(obj(first.extra), c.first_want)
  const then = postsPlan(c.authors, lists, c.own_read, { dead, coverage: c.coverage, unavailable: [c.event.relay] })
  assert.deepEqual(obj(then.extra), c.then_want)
  assert.deepEqual(then.unreached, c.then_unreached)
})
