// Quotes of the user's notes that don't tag them (nv-apple 2026-12-18, Tory's trace): Primal Web's mention `e` and
// noStrudel's `q` alone carry no `p` for the quoted note's author, so `#p=<me>` never brought them. Fake relays and
// stores: nothing published.
import test from "node:test"
import assert from "node:assert/strict"
import {
  quoteFilters, quoteTarget, fetchQuotes, classify, groupNotifications, fetchNotificationEvents, replyTarget,
  QUOTE_IDS_PER_FILTER, QUOTE_KINDS, QUOTE_DAYS,
} from "../src/net/notifications.js"
import { activityRows, notesFor, readInbound, fetchInbound, myNoteIds, readQuotes, keepQuotes, fetchMyQuotes } from "../src/net/vault-lists.js"
import { watchMentions } from "../src/net/notify-live.js"

const ME = "a".repeat(64), BOB = "b".repeat(64)
const now = () => Math.floor(Date.now() / 1000)
let n = 0
const id = () => (++n).toString(16).padStart(64, "0")
const ev = (tags, { kind = 1, pubkey = BOB, created_at = now() - 60, content = "nice" } = {}) => ({ id: id(), kind, pubkey, created_at, tags, content, sig: "" })
const store = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

const MINE = ev([], { pubkey: ME, content: "my note" })
const noStrudel = () => ev([["q", MINE.id]])
const primal = () => ev([["e", MINE.id, "", "mention"]])

test("the asks: a #q and a kind 1 #e filter per chunk of ids, kinds always set", () => {
  const ids = Array.from({ length: QUOTE_IDS_PER_FILTER + 5 }, id)
  const fs = quoteFilters(ids, { since: 10 })
  assert.equal(fs.length, 4)
  assert.deepEqual(fs[0].kinds, QUOTE_KINDS)
  assert.equal(fs[0]["#q"].length, QUOTE_IDS_PER_FILTER)
  assert.deepEqual(fs[1].kinds, [1])
  assert.deepEqual(fs[3]["#e"], ids.slice(QUOTE_IDS_PER_FILTER))
  for (const f of fs) { assert.ok(f.kinds?.length, "kinds on every tag filter"); assert.equal(f.since, 10) }
  assert.deepEqual(quoteFilters([]), [])
})

test("what counts: q or a kind 1's mention e on my note, no p for me, not mine", () => {
  const mine = new Set([MINE.id])
  assert.equal(quoteTarget(noStrudel(), ME, mine), MINE.id)
  assert.equal(quoteTarget(primal(), ME, mine), MINE.id)
  assert.equal(quoteTarget(ev([["e", MINE.id, "", "reply"]]), ME, mine), null, "a reply e isn't a quote")
  assert.equal(quoteTarget(ev([["e", MINE.id]]), ME, mine), null, "an unmarked e isn't a quote")
  assert.equal(quoteTarget(ev([["e", MINE.id, "", "mention"]], { kind: 1111 }), ME, mine), null, "mention e on kind 1 only")
  assert.equal(quoteTarget(ev([["q", MINE.id]], { kind: 1111 }), ME, mine), MINE.id)
  assert.equal(quoteTarget(ev([["q", id()]]), ME, mine), null, "someone else's note")
  assert.equal(quoteTarget(ev([["q", MINE.id], ["p", ME]]), ME, mine), null, "tagged: read the usual way")
  assert.equal(quoteTarget(ev([["q", MINE.id]], { pubkey: ME }), ME, mine), null, "my own")
  assert.equal(quoteTarget(noStrudel(), ME), null, "no ids and not found before")
})

test("fetchQuotes: one ask for all filters; keeps only real quotes; Notifications reads them as quoted you", async () => {
  const q1 = noStrudel(), q2 = primal(), reply = ev([["e", MINE.id, "", "reply"]])
  let asked = null
  const query = async (relays, filters) => { asked = { relays, filters }; return [q1, q2, reply, q1] }
  const got = await fetchQuotes(ME, ["wss://a", "wss://a", "wss://b"], [MINE.id], { query })
  assert.deepEqual(asked.relays, ["wss://a", "wss://b"])
  assert.equal(asked.filters.length, 2)
  assert.ok(asked.filters.every(f => f.since >= now() - QUOTE_DAYS * 86400 - 5), "the last QUOTE_DAYS")
  assert.deepEqual(new Set(got.map(e => e.id)), new Set([q1.id, q2.id]))
  // Found once, the note ids aren't needed again.
  assert.deepEqual(classify(q1, ME), { who: BOB, type: "quote", noteId: MINE.id, sats: 0, emoji: "", comment: "", created_at: q1.created_at, event: q1 })
  const rows = groupNotifications([q1, q2, reply], ME)
  assert.deepEqual(rows.map(r => [r.type, r.noteId]), [["quote", MINE.id], ["quote", MINE.id]])
})

test("the Notifications page asks for quotes on the newest page only, and they don't move the paging", async () => {
  const q = noStrudel(), tagged = ev([["p", ME]], { created_at: now() - 100 })
  const quotesAsked = []
  const quotes = async (me, urls, ids) => { quotesAsked.push(ids); return [q] }
  const query = async () => [tagged]
  const first = await fetchNotificationEvents(ME, ["wss://a"], { query, quotes, quoteIds: async () => [MINE.id] })
  assert.deepEqual(new Set(first.events.map(e => e.id)), new Set([q.id, tagged.id]))
  assert.equal(first.until, tagged.created_at, "paging from the #p answers")
  await fetchNotificationEvents(ME, ["wss://a"], { query, quotes, quoteIds: async () => [MINE.id], until: first.until })
  assert.equal(quotesAsked.length, 1, "older pages don't ask again")
  await fetchNotificationEvents(ME, ["wss://a"], { query, quotes, quoteIds: async () => [] })
  assert.equal(quotesAsked.length, 1, "no notes, no ask")
})

test("the Vault list and Notes show a quote with no p for me as a quote of my note", () => {
  const q = ev([["q", MINE.id]]), p = ev([["e", MINE.id, "", "mention"]])
  const rows = activityRows([q, p], ME, { mine: [MINE] })
  assert.deepEqual(new Set(rows.map(r => `${r.kind}:${r.openId}`)), new Set([`quote:${q.id}`, `quote:${p.id}`]))
  assert.deepEqual(activityRows([ev([["q", id()]])], ME, { mine: [MINE] }), [], "a quote of someone else's note")
  assert.deepEqual(activityRows([ev([["e", MINE.id, "", "reply"]])], ME, { mine: [MINE] }), [], "a p-less reply isn't counted")
  assert.equal(notesFor([MINE], [q], ME, "tagged").length, 1)
  // Outside your web: still left out, as a tagged note from outside is.
  assert.deepEqual(activityRows([ev([["q", MINE.id]])], ME, { mine: [MINE], trusted: new Set() }), [])
})

test("kept in this browser and read back with the inbox, the note they quote remembered", async () => {
  const storage = store(), q = ev([["q", MINE.id]]), other = ev([["q", id()]])
  keepQuotes(ME, [q, other], { storage, mine: new Set([MINE.id]) })
  const held = readQuotes(ME, storage)
  assert.deepEqual(held.map(e => e.id), [q.id], "only what quotes my note")
  const tagged = ev([["p", ME]])
  const vault = { inbox: { query: async () => [tagged] } }
  const inbound = await readInbound(vault, ME, { storage })
  assert.deepEqual(new Set(inbound.map(e => e.id)), new Set([tagged.id, q.id]))
  assert.deepEqual((await readInbound(vault, ME, { storage, until: q.created_at - 1 })).map(e => e.id), [tagged.id], "paged by until")
  // Without the note in `mine` (older than the outbox page), the kept quote still reads as one.
  assert.deepEqual(activityRows(held, ME, { mine: [] }).map(r => r.kind), ["quote"])
  // A bad entry is skipped, not trusted.
  storage.setItem(`nv-vault-quotes:${ME}`, JSON.stringify([{ ev: ev([["q", id()]]), on: MINE.id }, "junk"]))
  assert.deepEqual(readQuotes(ME, storage), [])
})

test("my note ids: the last QUOTE_DAYS of my notes from Haven's outbox, kinds set", async () => {
  let asked
  const vault = { outbox: { query: async f => { asked = f; return [MINE, ev([], { pubkey: BOB })] } } }
  assert.deepEqual(await myNoteIds(vault, ME), [MINE.id])
  assert.deepEqual(asked.authors, [ME])
  assert.ok(asked.kinds.includes(1))
  assert.ok(asked.since <= now() - QUOTE_DAYS * 86400 + 5)
  assert.deepEqual(await myNoteIds({}, ME), [])
})

test("the poll asks for quotes too: kept, offered to the inbox, handed on", async () => {
  const storage = store(), q = ev([["q", MINE.id]]), offered = [], handed = []
  const vault = {
    outbox: { query: async () => [MINE] },
    inbox: { event: async e => { offered.push(e.id); return { ok: false } }, query: async () => [] },
  }
  const query = async () => Object.assign([], { complete: true })
  const evs = await fetchInbound(vault, ME, ["wss://a"], { query, storage, held: false, on: e => handed.push(...e), quotes: async () => [q] })
  assert.deepEqual(evs.map(e => e.id), [q.id])
  assert.deepEqual(offered, [q.id])
  assert.deepEqual(handed.map(e => e.id), [q.id])
  assert.deepEqual(readQuotes(ME, storage).map(e => e.id), [q.id])
  // `quotes: false` leaves them out.
  assert.deepEqual(await fetchInbound(vault, ME, ["wss://a"], { query, storage, held: false, quotes: false }), [])
  assert.deepEqual(await fetchMyQuotes({ outbox: { query: async () => [] } }, ME, ["wss://a"], { quotes: async () => [q] }), [], "no notes, no ask")
})

test("live: once my note ids are in, a second REQ for quotes; a quote arrives, a p-less reply doesn't", async () => {
  const filters = [], params = []
  let closed = 0
  const subscribe = (urls, f, p) => { filters.push(f); params.push(p); return { close: () => { closed++ } } }
  const got = [], held = []
  const vault = { inbox: { event: async e => { held.push(e.id); return { ok: true } } } }
  const w = watchMentions({ vault, me: ME, relays: ["wss://a"], subscribe, batchMs: 5, onArrive: evs => got.push(...evs), quoteIds: async () => [MINE.id] })
  await new Promise(r => setTimeout(r, 10))
  assert.equal(filters.length, 3, "the #p REQ, then #q and #e")
  assert.deepEqual(filters[1]["#q"], [MINE.id])
  assert.deepEqual(filters[2]["#e"], [MINE.id])
  assert.ok(filters.slice(1).every(f => f.kinds?.length && f.since > 0 && f.limit === undefined), "from now, kinds set, no limit on a live REQ")
  const q = primal()
  params[2].onevent(q)
  params[2].onevent(ev([["e", MINE.id, "", "reply"]]))
  await new Promise(r => setTimeout(r, 30))
  assert.deepEqual(got.map(e => e.id), [q.id])
  assert.deepEqual(held, [q.id])
  w.close()
  assert.equal(closed, 3, "closing the watch closes the quote REQs too")
  // No note ids: no second REQ.
  const f2 = []
  watchMentions({ vault, me: ME, relays: ["wss://a"], subscribe: (u, f) => { f2.push(f); return { close() {} } }, quoteIds: async () => [] }).close()
  await new Promise(r => setTimeout(r, 5))
  assert.equal(f2.length, 1)
})

test("a Primal quote that does tag me (mention e + p) reads as a quote, not a reply (Tron, #3914)", () => {
  const q = ev([["e", MINE.id, "", "mention"], ["p", ME]])
  assert.deepEqual(classify(q, ME), { who: BOB, type: "quote", noteId: MINE.id, sats: 0, emoji: "", comment: "", created_at: q.created_at, event: q })
  assert.deepEqual(activityRows([q], ME, { mine: [MINE] }).map(r => r.kind), ["quote"])
  // A reply that also quotes: the reply's parent is the marked one, never the mention.
  const parent = id()
  assert.equal(replyTarget([["e", parent], ["e", MINE.id, "", "mention"]]), parent)
  assert.equal(replyTarget([["e", MINE.id, "", "mention"]]), null)
  const replyQuoting = ev([["e", parent, "", "reply"], ["e", MINE.id, "", "mention"], ["p", ME]])
  assert.equal(classify(replyQuoting, ME).type, "reply")
  assert.equal(classify(replyQuoting, ME).noteId, parent)
  assert.deepEqual(activityRows([replyQuoting], ME, { mine: [MINE] }).map(r => r.kind), ["reply"])
})
