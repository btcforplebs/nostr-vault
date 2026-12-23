// A profile pages back per relay, not from the oldest note of the merged list (net/person-pages.js). Tom's jb55 check
// 2026-12-10: a sparse relay (50 notes back to October) next to a busy one (50 back to Dec 3) set the next page's
// `until` to October, and Nov 5 - Dec 3 never showed. Fake relays answer from fixed note sets; throwaway key.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { forgetLists, olderPersonNotes, openPersonNotes, setPeopleStore, syncPersonNotes, readPersonNotes } from "../src/net/person.js"
import { clip, frontier, noteAnswer, relayCursors } from "../src/net/person-pages.js"
import { DEFAULT_RELAYS } from "../src/net/pool.js"

const them = generateSecretKey(), pk = getPublicKey(them)
const H = 3600, NOW = 1_800_000_000
const note = (at, text) => finalizeEvent({ kind: 1, created_at: at, tags: [], content: text }, them)
// The busy relay: a note every 3 hours for 25 days. The sparse one: a note every 2 days for 120 days.
const busy = Array.from({ length: 200 }, (_, i) => note(NOW - i * 3 * H, `busy ${i}`))
const sparse = Array.from({ length: 60 }, (_, i) => note(NOW - 1 * H - i * 48 * H, `sparse ${i}`))
const BUSY = DEFAULT_RELAYS[0], SPARSE = "wss://sparse.example/"
const lists = { relays: { read: [], write: [SPARSE] }, contacts: undefined, found: true }

// A relay answers as a real one: newest first, at or before `until`, from `since` on, at most `limit`.
function relays(asks = []) {
  const held = { [BUSY]: busy, [SPARSE]: sparse }
  return async (urls, f, o = {}) => {
    asks.push({ urls, until: f.until, since: f.since })
    const evs = urls.flatMap(u => held[u] ?? held[u.replace(/\/$/, "")] ?? [])
      .filter(e => (f.until == null || e.created_at <= f.until) && (f.since == null || e.created_at >= f.since))
      .sort((a, b) => b.created_at - a.created_at).slice(0, f.limit)
    for (const e of evs) o.onevent?.(e)
    return evs
  }
}
const vault = (saved = []) => ({ feed: { async query(f) { return saved.filter(e => !f.until || e.created_at <= f.until).sort((a, b) => b.created_at - a.created_at).slice(0, f.limit) } } })
const all = [...busy, ...sparse].sort((a, b) => b.created_at - a.created_at)
// No note the relays hold is missing between the list's newest and oldest.
const noGap = list => {
  const ids = new Set(list.map(e => e.id)), low = list.at(-1).created_at
  const missing = all.filter(e => e.created_at >= low && !ids.has(e.id))
  assert.equal(missing.length, 0, `${missing.length} notes skipped, e.g. ${missing[0]?.content}`)
}
const fresh = () => { forgetLists(); setPeopleStore({ async get() { return null }, async put() {} }) }

test("frontier: the shallowest point of the relays with more; a relay done holds nothing back", () => {
  const c = relayCursors()
  noteAnswer(c, "wss://a", [{ created_at: 50 }, { created_at: 40 }])
  noteAnswer(c, "wss://b", [{ created_at: 45 }, { created_at: 10 }])
  assert.equal(frontier(c), 40)
  assert.deepEqual(clip([{ created_at: 45 }, { created_at: 12 }], c).map(e => e.created_at), [45])
  noteAnswer(c, "wss://a", [{ created_at: 40 }], { until: 40 }) // only the note at its point: nothing older
  assert.equal(frontier(c), 10)
  noteAnswer(c, "wss://b", [], { until: 10 })
  assert.equal(frontier(c), undefined)
})

test("paging back skips no days when one relay is sparse and another busy", async () => {
  fresh()
  const asks = [], query = relays(asks)
  const sync = (v, p, r, o = {}) => syncPersonNotes(v, p, r, { ...o, query })
  const cursors = relayCursors(), v = vault()
  let list = await openPersonNotes(v, pk, Promise.resolve(lists), { sync, read: readPersonNotes, cursors, drawMs: 1 })
  noGap(list)
  // The old way would ask everyone from the sparse relay's 50th note, ~100 days back.
  for (let i = 0; i < 20 && list.length < all.length; i++) {
    const page = await olderPersonNotes(v, pk, cursors, { sync, read: readPersonNotes })
    const ids = new Set(list.map(e => e.id))
    list = [...list, ...page.filter(e => !ids.has(e.id))].sort((a, b) => b.created_at - a.created_at)
    noGap(list)
  }
  assert.equal(list.length, all.length, "every note, busy and sparse")
  // Each relay was asked from its own point: the busy relay steps back at most one page (50 notes, 150 h) per ask,
  // never jumping to where the sparse relay's page ended.
  const busyUntils = asks.filter(a => a.urls.length === 1 && a.urls[0].startsWith(BUSY) && a.until).map(a => a.until)
  assert.ok(busyUntils.length >= 3)
  assert.ok(busyUntils.every((t, i) => i === 0 || t < busyUntils[i - 1]), "steps back each time")
  assert.ok(busyUntils.every((t, i) => (i === 0 ? NOW : busyUntils[i - 1]) - t <= 50 * 3 * H), "never past a page")
})

test("opening fills the gap between the saved notes and the fresh ones", async () => {
  fresh()
  const query = relays()
  const sync = (v, p, r, o = {}) => syncPersonNotes(v, p, r, { ...o, query })
  // Haven saved the busy relay's notes 80-119 on an earlier visit; the relays' first page reaches only note 49.
  const v = vault(busy.slice(80, 120))
  const cursors = relayCursors()
  const list = await openPersonNotes(v, pk, Promise.resolve(lists), { sync, read: readPersonNotes, cursors, limit: 300, drawMs: 1 })
  noGap(list)
  const shown = new Set(list.map(e => e.id))
  for (const e of busy.slice(50, 80)) assert.ok(shown.has(e.id), `${e.content} fills the gap`)
  assert.ok(shown.has(busy[80].id), "the newest saved note shows")
})

test("an older page asks the relays even with plenty saved (no Haven-only shortcut over a gap)", async () => {
  fresh()
  const asks = [], query = relays(asks)
  const sync = (v, p, r, o = {}) => syncPersonNotes(v, p, r, { ...o, query })
  // Haven holds 60 old notes far below the first page, nothing in between.
  const v = vault(busy.slice(140, 200))
  const cursors = relayCursors()
  const list = await openPersonNotes(v, pk, Promise.resolve(lists), { sync, read: readPersonNotes, cursors, drawMs: 1 })
  noGap(list)
  const before = asks.length
  let page = list
  // What is held with no gap above it comes first; the notes under the gap never do.
  for (let i = 0; i < 5 && asks.length === before; i++) { page = await olderPersonNotes(v, pk, cursors, { sync, read: readPersonNotes }); noGap(page) }
  assert.ok(asks.length > before, "the relays were asked")
  assert.ok(page.length > list.length)
})
