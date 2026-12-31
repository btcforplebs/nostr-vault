// Issue 4529: a message goes to the contact's newest message relays (kind 10050). The real send (net/dms.js), directory
// and pool over real sockets to relays on 127.0.0.1, one per host name used here; throwaway keys. Any other host is
// refused and fails the last test, so nothing leaves this machine.
import test, { after, afterEach } from "node:test"
import assert from "node:assert/strict"
import { WebSocketServer } from "ws"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"

const relays = new Map(), strangers = new Set(), Real = globalThis.WebSocket
globalThis.WebSocket = class extends Real {
  constructor(url) {
    const r = relays.get(new URL(url).hostname)
    if (!r) strangers.add(url)
    super(`ws://127.0.0.1:${r ? r.port : 1}`)
  }
}
const { DEFAULT_RELAYS, pool } = await import("../src/net/pool.js")
const { dropFailed, getMessages, resetMessages, sendMessage } = await import("../src/net/dms.js")
const { DIRECTORY_FRESH_MS, DM_CHECK_WAIT_MS, RelayDirectory } = await import("../src/net/relay-directory.js")
const { resetRelayAuth, setRelayAuth } = await import("../src/net/relay-auth.js")
const { roomKey } = await import("../src/net/dm-room.js")

/** A relay on 127.0.0.1 known as wss://<host>. `takes`: whether it accepts messages; `silent`: its REQs never end. */
async function relay(host, { lists = [], takes = true, silent = false } = {}) {
  const server = new WebSocketServer({ host: "127.0.0.1", port: 0 }), r = { url: `wss://${host}`, lists, takes, silent, asks: 0, got: [], server }
  await new Promise(ok => server.on("listening", ok))
  r.port = server.address().port
  server.on("connection", ws => ws.on("message", raw => {
    const [type, a, ...filters] = JSON.parse(raw), say = m => ws.send(JSON.stringify(m))
    if (type === "EVENT") { r.got.push(a); r.onEvent?.(a); say(["OK", a.id, r.takes, r.takes ? "" : "blocked: moved away"]) }
    if (type !== "REQ") return
    if (filters.some(f => f.kinds?.includes(10050))) { r.asks++; r.onAsk?.() }
    for (const ev of r.lists) if (filters.some(f => f.kinds?.includes(ev.kind) && f.authors?.includes(ev.pubkey))) say(["EVENT", a, ev])
    if (!r.silent) say(["EOSE", a])
  }))
  relays.set(host, r)
  return r
}
const purple = await relay("purplepag.es"), kind = await relay("user.kindpag.es"), read = await relay("read.example")
const own = await relay("own.example")
for (const url of DEFAULT_RELAYS) await relay(new URL(url).hostname)
after(() => { pool.destroy(); for (const r of relays.values()) { for (const c of r.server.clients) c.terminate(); r.server.close() } })
afterEach(() => { purple.lists = []; read.lists = []; read.silent = false; read.onAsk = null; resetRelayAuth() })

const NOW = Math.floor(Date.now() / 1000), H = 3600_000
const person = () => { const sk = generateSecretKey(); return { sk, pk: getPublicKey(sk) } }
const inbox = (who, at, list) => finalizeEvent({ kind: 10050, created_at: NOW + at, content: "", tags: list.map(r => ["relay", r.url]) }, who.sk)
const general = (who, at, list) => finalizeEvent({ kind: 10002, created_at: NOW + at, content: "", tags: list.map(r => ["r", r.url]) }, who.sk)
/** What the browser kept: a saved file with their old list, last checked `checked` ago (null: saved before that was kept). */
function saved(entries) {
  const kept = {}
  for (const [who, at, list, checked] of entries) kept[who.pk] = { status: "list", write: null, read: null, dm: list.map(r => r.url), at10002: 0, at10050: NOW + at, fetched_at: Date.now() - (checked ?? H), last_used: Date.now() - H, ...(checked == null ? {} : { dm_checked_at: Date.now() - checked }) }
  const storage = { text: JSON.stringify(kept), getItem: () => storage.text, setItem: (_, v) => { storage.text = v } }
  const directory = new RelayDirectory({ storage, ownRead: () => [read.url] })
  return { directory, storage, of: who => directory.peek(who.pk) }
}
function sender() {
  const me = person(), s = { ...me, signed: [] }
  read.lists.push(inbox(me, -9, [own]))
  const key = pk => nip44.getConversationKey(me.sk, pk)
  s.crypto = { encrypt: async (pk, t) => nip44.encrypt(t, key(pk)), decrypt: async (pk, t) => nip44.decrypt(t, key(pk)) }
  s.ctx = { vault: {}, session: { method: "nip07", pubkey: me.pk }, signer: { signEvent: async t => { s.signed.push(t.kind); return finalizeEvent(t, me.sk) } }, account: { relays: { read: [read.url], write: [own.url] } } }
  resetMessages(me.pk); setRelayAuth({ session: s.ctx.session })
  s.send = (to, directory, text = "hi") => sendMessage(s.ctx, to, text, { crypto: s.crypto, chat: { event: async () => ({ ok: true }) }, wait: 1000, directory })
  return s
}
let n = 0
const some = (count, opts) => Promise.all(Array.from({ length: count }, () => relay(`r${++n}.example`, opts)))
const lookups = async work => { const was = kind.asks; await work(); return kind.asks - was }
const ids = r => r.got.map(e => e.id)
const failed = () => [...getMessages().messages.values()].filter(m => m.failed)

test("a list checked within 24 hours is used at once, with no lookup", async () => {
  const bo = person(), me = sender(), [old, fresh] = await some(2), book = saved([[bo, -100, [old], 23 * H]])
  read.lists.push(inbox(bo, -5, [fresh]))
  assert.equal(await lookups(() => me.send(bo.pk, book.directory)), 0)
  assert.deepEqual([old.got.length, fresh.got.length], [1, 0])
})

test("checked over 24 hours ago, or saved without a check time: looked up before the send, then kept with both dates", async () => {
  for (const checked of [25 * H, null]) {
    const bo = person(), me = sender(), [old, fresh] = await some(2), book = saved([[bo, -100, [old], checked]])
    const list = inbox(bo, -5, [fresh])
    read.lists.push(list); purple.lists = [inbox(bo, -100, [old])]
    assert.equal(await lookups(() => me.send(bo.pk, book.directory)), 1)
    assert.deepEqual([old.got.length, fresh.got.length], [0, 1])
    assert.equal(book.of(bo).at10050, list.created_at)
    assert.ok(Date.now() - book.of(bo).dm_checked_at < 5000)
    assert.equal(await lookups(() => me.send(bo.pk, book.directory)), 0, "checked just now")
    await new Promise(r => setTimeout(r, 1100)) // the directory saves a second later
    const kept = JSON.parse(book.storage.text)[bo.pk]
    assert.deepEqual([kept.dm, kept.at10050], [[fresh.url], list.created_at]); assert.ok(kept.dm_checked_at)
  }
})

test("a lookup held open by a slow relay is waited on 3 seconds: a newer list heard by then is used, else the saved one", async () => {
  const bo = person(), cy = person(), me = sender(), [boOld, boNew, cyOld] = await some(3)
  const book = saved([[bo, -100, [boOld], 25 * H], [cy, -100, [cyOld], 25 * H]])
  await me.send(me.pk, book.directory) // your own list is held from here on
  read.lists.push(inbox(bo, -5, [boNew])); read.silent = true
  const at = Date.now()
  await Promise.all([me.send(bo.pk, book.directory), me.send(cy.pk, book.directory)])
  const ms = Date.now() - at
  assert.ok(ms >= DM_CHECK_WAIT_MS - 50 && ms < DM_CHECK_WAIT_MS + 1500, `${ms} ms`)
  assert.deepEqual([boOld.got.length, boNew.got.length, cyOld.got.length], [0, 1, 1])
})

test("every relay failed: one fresh lookup, and the same signed message to the relays not tried yet", async () => {
  const bo = person(), me = sender(), [a, b] = await some(2, { takes: false }), [fresh] = await some(1), book = saved([[bo, -100, [a, b], H]])
  read.lists.push(inbox(bo, -5, [b, fresh]))
  assert.equal(await lookups(() => me.send(bo.pk, book.directory)), 1)
  assert.deepEqual([a.got.length, b.got.length, fresh.got.length], [1, 1, 1], "b isn't sent to twice")
  assert.deepEqual(ids(fresh), ids(a))
  assert.deepEqual(me.signed, [13, 13], "one seal for them, one for your own copy")
  assert.equal(failed().length, 0)
})

test("the second round failed too: Not delivered, no loop; Try again looks it up again instead of reusing the relays", async () => {
  const bo = person(), me = sender(), [a, b] = await some(2, { takes: false }), [fresh] = await some(1), book = saved([[bo, -100, [a], H]])
  read.lists.push(inbox(bo, -50, [b]))
  assert.equal(await lookups(() => assert.rejects(me.send(bo.pk, book.directory), /none of their 2 relays took it/)), 1)
  assert.deepEqual([a.got.length, b.got.length], [1, 1])
  read.lists.push(inbox(bo, -5, [fresh]))
  const [bubble] = failed()
  assert.equal(await lookups(() => bubble.resend()), 1)
  assert.deepEqual([a.got.length, b.got.length, fresh.got.length], [1, 2, 1])
  assert.equal(failed().length, 0)
})

test("an old copy on an index relay never replaces a newer saved list, and its relays aren't tried", async () => {
  const bo = person(), me = sender(), [older] = await some(1), [now] = await some(1, { takes: false }), book = saved([[bo, -10, [now], 25 * H]])
  purple.lists = [inbox(bo, -1000, [older])]
  await assert.rejects(me.send(bo.pk, book.directory), /none of their 1 relay took it/)
  assert.deepEqual([now.got.length, older.got.length], [1, 0])
  assert.deepEqual([book.of(bo).dm, book.of(bo).at10050], [[now.url], NOW - 10])
  for (const m of failed()) dropFailed(m.id)
})

test("no relay has their list any more: the saved one is kept and used, and stays unchecked", async () => {
  const bo = person(), me = sender(), [old] = await some(1), book = saved([[bo, -100, [old], 25 * H]])
  await me.send(bo.pk, book.directory)
  assert.equal(old.got.length, 1)
  assert.ok(Date.now() - book.of(bo).dm_checked_at > 24 * H)
})

test("a 10002 filed by another screen doesn't renew the message list's check time, nor stand in for a lookup", async () => {
  const bo = person(), cy = person(), me = sender(), [old, fresh, cyRead, cyInbox] = await some(4), book = saved([[bo, -100, [old], 25 * H]])
  book.directory.file([general(bo, -5, [old]), general(cy, -5, [cyRead])]) // their profiles were opened
  read.lists.push(inbox(bo, -5, [fresh]), inbox(cy, -5, [cyInbox]))
  await me.send(bo.pk, book.directory); await me.send(cy.pk, book.directory)
  assert.deepEqual([old, fresh, cyRead, cyInbox].map(r => r.got.length), [0, 1, 0, 1])
})

test("3 relays a round, in their list's order; without a 10050 there is no second round", async () => {
  const bo = person(), cy = person(), me = sender(), five = await some(5, { takes: false }), four = await some(4, { takes: false })
  const book = saved([[bo, -100, five, H]])
  read.lists.push(inbox(bo, -100, five), general(cy, -5, four))
  five[4].takes = true
  await me.send(bo.pk, book.directory)
  assert.deepEqual(five.map(r => r.got.length), [1, 1, 1, 1, 1])
  await assert.rejects(me.send(cy.pk, book.directory), /none of their 3 relays took it/)
  assert.deepEqual(four.map(r => r.got.length), [1, 1, 1, 0])
})

test("a group: each person's own list; who already has it isn't sent to again", async () => {
  const [al, bo, cy] = [person(), person(), person()], me = sender(), [alNow, boNew, cyOld, cyNew] = await some(4), [boOld] = await some(1, { takes: false })
  const book = saved([[al, -100, [alNow], H], [bo, -100, [boOld], H], [cy, -100, [cyOld], null]])
  read.lists.push(inbox(al, -100, [alNow]), inbox(bo, -5, [boNew]), inbox(cy, -5, [cyNew]))
  await me.send(roomKey([al.pk, bo.pk, cy.pk]), book.directory)
  assert.deepEqual([alNow, boOld, boNew, cyOld, cyNew].map(r => r.got.length), [1, 1, 1, 0, 1])
  assert.deepEqual(ids(boNew), ids(boOld), "the same signed wrap")
  assert.deepEqual(me.signed, [13, 13, 13, 13])
  assert.equal(failed().length, 0)
})

test("another account signed in mid-send: nothing more goes out, and neither account signs again", async () => {
  // During the lookup before the send, then during the one after every relay failed; one person, then a group.
  for (const checked of [25 * H, H]) for (const group of [false, true]) {
    const bo = person(), cy = person(), me = sender(), other = person(), [old] = await some(1, { takes: false }), [fresh] = await some(1)
    const book = saved([[bo, -100, [old], checked], [cy, -100, [old], checked]])
    await me.send(me.pk, book.directory)
    const signed = me.signed.length
    read.lists.push(inbox(bo, -5, [fresh]), inbox(cy, -5, [fresh]))
    let otherSigned = 0, atSwitch = 0
    read.onAsk = () => {
      if (atSwitch) return
      atSwitch = me.signed.length || 1
      setRelayAuth({ session: { method: "nip07", pubkey: other.pk }, signer: { signEvent: async t => { otherSigned++; return finalizeEvent(t, other.sk) } } })
      resetMessages(other.pk)
    }
    await assert.rejects(me.send(group ? roomKey([bo.pk, cy.pk]) : bo.pk, book.directory))
    const people = group ? 2 : 1
    assert.ok(atSwitch, "the switch happened during the lookup")
    assert.equal(old.got.length, checked === H ? people : 0)
    assert.equal(fresh.got.length, 0)
    assert.equal(otherSigned, 0)
    assert.equal(me.signed.length - signed, people + 1, "each seal once")
    assert.equal(getMessages().messages.size, 0, "nothing of it shows in the other account")
  }
})

test("no host but these relays was dialed", () => assert.deepEqual([...strangers], []))
