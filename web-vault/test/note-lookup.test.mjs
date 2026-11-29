// An opened nevent whose hint relay and our defaults don't have the note: it is read from its author's kind 10002
// write relays, a few at a time, skipping loopback / LAN / plain ws:// entries (Logen 97b6186e). The case is the real
// one: Kitty_Kawasaki's note, hinted at poster.place, held only by relay.bnos.space and soloco.nl, with
// ws://localhost:4869 in the author's own list. Relays are stubbed: no real relay is reached.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { decode } from "nostr-tools/nip19"
import { fetchNoteFromAuthor, publicRelay, rememberNoteRef, OUTBOX_BATCH } from "../src/net/note-lookup.js"
import { parseQuery } from "../src/net/search.js"
import { syncThread } from "../src/net/thread.js"
import { pool } from "../src/net/pool.js"

const fx = JSON.parse(readFileSync(new URL("./fixtures/kitty-nevent.json", import.meta.url)))
const { note, relayList } = fx
const DEFAULTS = ["wss://relay.primal.net", "wss://relay.btcforplebs.com"]
// Where the note really is (live read 2026-11-29); every other relay has nothing.
const HOLDERS = new Set(["wss://relay.bnos.space/", "wss://soloco.nl/"])
const matches = (f, e) => (!f.ids || f.ids.includes(e.id)) && (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey))

function stubQuery() {
  const asked = []
  const query = async (relays, f) => {
    asked.push({ relays, f })
    if (f.kinds?.[0] === 10002) return matches(f, relayList) ? [relayList] : []
    return relays.some(r => HOLDERS.has(r)) && matches(f, note) ? [note] : []
  }
  return { asked, query }
}

test("the nevent decodes to the note, its poster.place hint and its author", () => {
  const q = parseQuery(fx.nevent)
  assert.deepEqual(q, { type: "note", id: note.id, relays: ["wss://poster.place/relay"], author: note.pubkey })
})

test("publicRelay: wss public hosts only; loopback, LAN, .local and plain ws:// are dropped", () => {
  assert.equal(publicRelay("wss://relay.bnos.space/"), "wss://relay.bnos.space/")
  for (const u of ["ws://localhost:4869/", "wss://127.0.0.1:7777", "wss://192.168.1.4", "wss://box.local", "ws://relay.example.com", "wss://10.0.0.2"])
    assert.equal(publicRelay(u), null, u)
})

test("hint + defaults miss: the author's write relays find it, 3 at a time, localhost and read-only skipped", async () => {
  const { asked, query } = stubQuery()
  const q = parseQuery(fx.nevent)
  const asked0 = [...DEFAULTS]
  const got = await fetchNoteFromAuthor(q.id, { author: q.author, hints: q.relays, asked: asked0, relays: DEFAULTS, query, outboxes: undefined })
  assert.equal(got?.id, note.id)
  const idAsks = asked.filter(a => a.f.ids).map(a => a.relays)
  assert.deepEqual(idAsks[0], ["wss://poster.place/relay"], "the hint first")
  // relayList: bnos, ws://localhost (write), soloco, twinkle, data.haus, noswhere, nostrsigil (read only), purplepag.es
  assert.deepEqual(idAsks[1], ["wss://relay.bnos.space/", "wss://soloco.nl/", "wss://nostr.twinkle.lol/"])
  assert.equal(idAsks.length, 2, "stops at the first batch that has it")
  assert.ok(idAsks.every(rs => rs.length <= OUTBOX_BATCH))
  const all = idAsks.flat()
  assert.ok(!all.some(u => u.includes("localhost")), "never dials the author's ws://localhost")
  assert.ok(!all.includes("wss://relay.nostrsigil.com/"), "a read-only relay is not an outbox")
})

test("opening the nevent's thread by bare id still reaches the author's relays (remembered ref)", async t => {
  const q = parseQuery(fx.nevent)
  rememberNoteRef(q.id, q)
  const subscribeEose = pool.subscribeEose
  pool.subscribeEose = (_urls, _f, p) => { queueMicrotask(() => p.onclose?.(["closed automatically on eose"])); return { close() {} } }
  t.after(() => { pool.subscribeEose = subscribeEose })
  const { asked, query } = stubQuery()
  const stored = []
  const vault = { feed: { query: async f => stored.filter(e => matches(f, e)), event: async ev => { stored.push(ev); return { ok: true } } } }
  const fromAuthor = (id, opts) => fetchNoteFromAuthor(id, { ...opts, query })
  const synced = await syncThread(vault, q.id, DEFAULTS, { maxWait: 200, settle: 10, inboxes: async () => new Map(), fromAuthor })
  await synced.done
  assert.equal(synced.note?.id, note.id, "the thread has its note")
  assert.ok(stored.some(e => e.id === note.id), "written into Haven /feed")
  assert.ok(asked.some(a => a.f.ids && a.relays.includes("wss://relay.bnos.space/")))
  assert.ok(!asked.some(a => a.f.ids && a.relays.some(u => u.startsWith("ws://"))))
})

test("a quote card's own copy opens its thread without asking any relay", async () => {
  const id = decode(fx.nevent).data.id
  rememberNoteRef(id, { event: note, author: note.pubkey })
  const got = await fetchNoteFromAuthor(id, { query: async () => { throw new Error("network used") } })
  assert.equal(got.id, note.id)
})
