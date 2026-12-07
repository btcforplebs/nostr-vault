// Profile load audit 2026-12-07 #3: other people's notes and lists kept across page loads, so a revisit after a
// reload draws at once.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { memoryPeople, toRecord, fromRecord, PEOPLE_NOTES, PEOPLE_OWN_NOTES, peopleStore } from "../src/net/people-store.js"
import { fetchPersonLists, forgetLists, openPersonNotes, readPersonNotes, syncPersonNotes, setPeopleStore, KEEP_WRITE_MS } from "../src/net/person.js"
import { followsOf } from "../src/net/follows.js"
import { pool } from "../src/net/pool.js"

const them = generateSecretKey(), pk = getPublicKey(them)
const note = (at, content = "n") => finalizeEvent({ kind: 1, created_at: at, tags: [], content }, them)
const vault = () => ({ feed: { async query() { return [] } } })

test("record: newest PEOPLE_NOTES notes, follow list packed and back", () => {
  const me = getPublicKey(generateSecretKey())
  const k3 = finalizeEvent({ kind: 3, created_at: 9, tags: [["p", me]], content: "" }, them)
  const notes = Array.from({ length: PEOPLE_NOTES + 5 }, (_, i) => note(100 + i))
  const back = fromRecord(toRecord(pk, { notes, lists: { relays: { read: [], write: ["wss://w.example"] }, contacts: k3, found: true } }))
  assert.equal(back.notes.length, PEOPLE_NOTES + 5, "a page, plus their own notes past it (up to PEOPLE_OWN_NOTES)")
  assert.equal(back.notes[0].created_at, 100 + PEOPLE_NOTES + 4, "newest first")
  assert.deepEqual(back.lists.relays.write, ["wss://w.example"])
  assert.ok(followsOf(back.lists.contacts).includes(me))
  assert.equal(back.lists.contacts.created_at, 9)
})

test("memory store keeps the most recently opened, drops the oldest", async () => {
  const s = memoryPeople(2)
  await s.put("a", { notes: [] }); await new Promise(r => setTimeout(r, 2))
  await s.put("b", { notes: [] }); await new Promise(r => setTimeout(r, 2))
  await s.put("c", { notes: [] })
  assert.equal(s.size(), 2)
  assert.equal(await s.get("a"), null)
})

test("no IndexedDB (node): a store that keeps nothing", async () => {
  const s = peopleStore("x".repeat(64), undefined)
  await s.put("y", { notes: [note(1)] })
  assert.equal(await s.get("y"), null)
})

test("record keeps their own notes past a page of replies and reposts", () => {
  const replies = Array.from({ length: PEOPLE_NOTES }, (_, i) => finalizeEvent({ kind: 1, created_at: 1000 + i, tags: [["e", "a".repeat(64), "", "reply"]], content: "re" }, them))
  const own = Array.from({ length: PEOPLE_OWN_NOTES + 5 }, (_, i) => note(100 + i, "own"))
  const back = fromRecord(toRecord(pk, { notes: [...replies, ...own] }))
  assert.equal(back.notes.length, PEOPLE_NOTES + PEOPLE_OWN_NOTES)
  assert.equal(back.notes.filter(e => e.content === "own").length, PEOPLE_OWN_NOTES)
})

test("a page load's notes and lists come back on the next one, before any relay", async () => {
  forgetLists()
  const store = memoryPeople()
  setPeopleStore(store)
  const n = note(500, "kept")
  const lists = { relays: { read: [], write: ["wss://theirs.example"] }, contacts: undefined, found: true }
  // First page load: the relays answer; the notes are written once the burst settles.
  const sync = (v, p, relays, o = {}) => syncPersonNotes(v, p, relays, { ...o, query: async () => [n] })
  await openPersonNotes(vault(), pk, Promise.resolve(lists), { sync })
  await new Promise(r => setTimeout(r, KEEP_WRITE_MS + 50))
  const orig = pool.subscribeEose
  pool.subscribeEose = (r, f, p) => { setTimeout(() => p.onevent(finalizeEvent({ kind: 10002, created_at: 5, tags: [["r", "wss://theirs.example", "write"]], content: "" }, them)), 5); setTimeout(() => p.onclose([]), 20); return { close() {} } }
  try { await fetchPersonLists(pk, []) } finally { pool.subscribeEose = orig }
  // Next page load: memory is empty; the store answers at once.
  forgetLists()
  const t0 = Date.now()
  const got = await readPersonNotes(vault(), pk)
  assert.deepEqual(got.map(e => e.id), [n.id])
  let asked = 0
  pool.subscribeEose = (r, f, p) => { asked++; setTimeout(() => p.onclose([]), 5); return { close() {} } }
  try {
    const l = await fetchPersonLists(pk, [])
    assert.ok(Date.now() - t0 < 50, "drawn from the store, not the relays")
    assert.deepEqual(l.relays.write, ["wss://theirs.example"])
    assert.ok(l.fresh, "asked again behind the kept lists")
    await l.fresh
    assert.ok(asked >= 1)
  } finally { pool.subscribeEose = orig; forgetLists(); setPeopleStore(null) }
})
