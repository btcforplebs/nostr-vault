// Groups rebuild W3: joins and leaves made here go into the account's kind 10009 (Logen Q1 = yes), under Tron's #2940
// SHOULD 2: never without the list read this session, and only one `group` tag at a time on that copy's raw tags.
// Apple twin: Services/Groups/GroupService+List.swift (A4).
import test from "node:test"
import assert from "node:assert/strict"
import { groupStore, writeGroupList } from "../src/net/groups-list.js"
import { ListNotSaved } from "../src/net/list-edit.js"
import { groupRef } from "../src/net/group-ref.js"

const me = "a".repeat(64)
const ctx = { session: { pubkey: me, method: "nip07" }, signer: { signEvent: async () => { throw new Error("not here") } } }
const R = "wss://groups.example.com"
const ref = id => groupRef(R, id).ref
const OTHER = ["group", "elsewhere", "wss://other.example", "From another app"]
const ODD = ["group", "meshy", "wss://abc.fips", "Can't open"]
const published = { id: "p1", kind: 10009, pubkey: me, created_at: 10, content: "private-part", tags: [["r", "wss://keep.example"], OTHER, ODD, ["group", "old", R, "Old"]] }
const storeWith = (joins = [], leaves = []) => {
  const s = groupStore({}, {})
  for (const id of joins) s.joined({ ref: ref(id), name: `Name ${id}` })
  for (const id of leaves) s.left(ref(id))
  return s
}
const recorder = (answers = []) => {
  const calls = []
  const publish = async (c, kind, tags, opts) => {
    calls.push({ kind, tags, previous: opts.previous })
    const a = answers.shift()
    if (a instanceof Error) throw a
    return { event: { id: `w${calls.length}`, kind, pubkey: me, created_at: 20, tags, content: opts.previous?.content ?? "" } }
  }
  return { calls, publish }
}

test("no write without the list read this session, without joins or leaves, or read-only", async () => {
  const { calls, publish } = recorder()
  const store = storeWith(["new"])
  assert.equal(await writeGroupList({ ctx, me, published, checked: false, store, publish }), null)
  assert.equal(await writeGroupList({ ctx, me, published, checked: true, store: storeWith(), publish }), null)
  assert.equal(await writeGroupList({ ctx: { ...ctx, session: { pubkey: me, method: "readonly" } }, me, published, checked: true, store, publish }), null)
  assert.equal(await writeGroupList({ ctx: { ...ctx, signer: { readOnly: true } }, me, published, checked: true, store, publish }), null)
  assert.equal(await writeGroupList({ ctx, me: "b".repeat(64), published, checked: true, store, publish }), null, "another account's store")
  assert.equal(calls.length, 0)
})

test("a join adds one tag and a leave removes one; every other tag and the content stay as they were", async () => {
  const { calls, publish } = recorder()
  const ev = await writeGroupList({ ctx, me, published, checked: true, store: storeWith(["new"], ["old"]), publish })
  assert.equal(calls.length, 1)
  assert.equal(calls[0].kind, 10009)
  assert.equal(calls[0].previous, published, "publishList re-reads and refuses a newer copy")
  assert.deepEqual(calls[0].tags, [["r", "wss://keep.example"], OTHER, ODD, ["group", "new", R, "Name new"]])
  assert.equal(ev.content, "private-part")
  assert.deepEqual(published.tags.at(-1), ["group", "old", R, "Old"], "the copy read is not changed in place")
})

test("first list ever: written from nothing; a list already up to date is not signed again", async () => {
  const { calls, publish } = recorder()
  await writeGroupList({ ctx, me, published: null, checked: true, store: storeWith(["new"]), publish })
  assert.deepEqual(calls[0].tags, [["group", "new", R, "Name new"]])
  assert.equal(calls[0].previous, undefined)
  const has = { ...published, tags: [...published.tags, ["group", "new", R, "Name new"]] }
  assert.equal(await writeGroupList({ ctx, me, published: has, checked: true, store: storeWith(["new"]), publish }), has)
  assert.equal(await writeGroupList({ ctx, me, published, checked: true, store: storeWith([], ["gone"]), publish }), published, "leaving a group it doesn't list")
  assert.equal(calls.length, 1)
})

test("another app saved since: the same edits once more on its copy; relays silent: nothing written", async () => {
  const newer = { id: "p2", kind: 10009, pubkey: me, created_at: 15, content: "", tags: [["group", "theirs", "wss://x.example"]] }
  const { calls, publish } = recorder([new ListNotSaved("changed", newer, true)])
  await writeGroupList({ ctx, me, published, checked: true, store: storeWith(["new"]), publish })
  assert.equal(calls.length, 2)
  assert.equal(calls[1].previous, newer)
  assert.deepEqual(calls[1].tags, [["group", "theirs", "wss://x.example"], ["group", "new", R, "Name new"]])

  const silent = recorder([new ListNotSaved("relays didn't answer", published, false)])
  await assert.rejects(writeGroupList({ ctx, me, published, checked: true, store: storeWith(["new"]), publish: silent.publish }), /didn't answer/)
  assert.equal(silent.calls.length, 1, "no second try after a failed read")

  const twice = recorder([new ListNotSaved("changed", newer, true), new ListNotSaved("changed again", { ...newer, id: "p3" }, true)])
  await assert.rejects(writeGroupList({ ctx, me, published, checked: true, store: storeWith(["new"]), publish: twice.publish }))
  assert.equal(twice.calls.length, 2, "one retry only")

  const stranger = recorder([new ListNotSaved("changed", { ...newer, pubkey: "c".repeat(64) }, true)])
  await assert.rejects(writeGroupList({ ctx, me, published, checked: true, store: storeWith(["new"]), publish: stranger.publish }))
  assert.equal(stranger.calls.length, 1, "never edits someone else's list")
})

test("two writes for one account run one after the other", async () => {
  let running = 0, most = 0
  const publish = async (c, kind, tags, opts) => { most = Math.max(most, ++running); await new Promise(r => setTimeout(r, 30)); running--; return { event: { id: "x", tags } } }
  await Promise.all([
    writeGroupList({ ctx, me, published, checked: true, store: storeWith(["a1"]), publish }),
    writeGroupList({ ctx, me, published, checked: true, store: storeWith(["a2"]), publish }),
  ])
  assert.equal(most, 1)
})
