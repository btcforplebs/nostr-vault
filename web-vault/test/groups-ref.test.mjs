// Groups rebuild W1, the pure half: the group ref parser, the NIP-29 event readers and the kind 10009 list, read from
// the same fixture the Apple and Android parsers test (HavenApp/MediaLogicTests/.../Fixtures/Groups/nip29_events.json).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { naddrEncode } from "nostr-tools/nip19"
import {
  canonicalId, chatTags, confirmsMember, contentFilter, groupInfo, groupMembers, groupMessage, groupRef, insertMessage,
  joinTags, leaveTags, membershipFilter, metadataFilters, parseGroupRef, relayReason,
} from "../src/net/group-ref.js"
import { addingEntry, entryTags, groupStore, listEntries, loadGroupStore, mergedEntries, newestList, removingEntry, saveGroupStore } from "../src/net/groups-list.js"
import { joinMachine, JOIN_PENDING, NOT_CONNECTED, sendOutcome, TIMED_OUT } from "../src/net/groups.js"

const fx = JSON.parse(readFileSync(new URL("../../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/Groups/nip29_events.json", import.meta.url)))
const ref = groupRef(fx.relay, fx.group).ref
const me = fx.me
const naddr = (kind, identifier, relays) => naddrEncode({ kind, identifier, relays, pubkey: "c".repeat(64) })

test("host'id assumes wss and trims", () => {
  assert.deepEqual(parseGroupRef("  spatia-arcana.com'greytriathoughd \n").ref, { relay: "wss://spatia-arcana.com", id: "greytriathoughd" })
  assert.equal(canonicalId(parseGroupRef("spatia-arcana.com'greytriathoughd").ref), "spatia-arcana.com'greytriathoughd")
})

test("an naddr of kind 39000 uses its first relay hint; another kind or no relay is refused", () => {
  const code = naddr(39000, "studygroup1", ["wss://Groups.Example.com/", "wss://second.example.com"])
  assert.deepEqual(parseGroupRef(code).ref, { relay: "wss://groups.example.com", id: "studygroup1" })
  assert.equal(parseGroupRef("nostr:" + code).ref.id, "studygroup1")
  assert.equal(parseGroupRef(naddr(30023, "x", ["wss://a.com"])).error, "notAGroup")
  assert.equal(parseGroupRef(naddr(39000, "x", [])).error, "noRelay")
})

test("relay and id typed apart keep the port and path", () => {
  const r = groupRef("wss://relay.example.com:4443/groups/", "_").ref
  assert.equal(r.relay, "wss://relay.example.com:4443/groups")
  // A relay with a path is named whole (Apple #3234): host'id would name the relay at the root.
  assert.equal(canonicalId(r), "wss://relay.example.com:4443/groups'_")
  assert.equal(canonicalId(groupRef("wss://relay.example.com:4443", "_").ref), "relay.example.com:4443'_")
})

test("mesh and .fips relays are refused, the fixture's too", () => {
  assert.equal(parseGroupRef("abc.fips'g").error, "meshRelay")
  assert.equal(groupRef("wss://npub1xyz.FIPS.", "g").error, "meshRelay")
  assert.equal(groupRef("fipsmesh://abc/", "g").error, "meshRelay")
  assert.equal(groupRef("nvfips://abc", "g").error, "meshRelay")
  assert.equal(parseGroupRef(naddr(39000, "g", ["wss://n.fips"])).error, "meshRelay")
  assert.equal(parseGroupRef(fx.fipsRef).error, "meshRelay")
})

test("ws:// only to this machine and only when allowed; loopback refused otherwise", () => {
  assert.equal(groupRef("ws://relay.example.com", "g", { allowLoopback: true }).error, "insecureRelay")
  assert.equal(groupRef("ws://127.0.0.1:7447", "g").error, "loopbackRelay")
  assert.equal(groupRef("wss://localhost:3355", "g").error, "loopbackRelay")
  assert.equal(groupRef("wss://[::1]", "g").error, "loopbackRelay")
  assert.equal(groupRef("wss://0.0.0.0", "g").error, "loopbackRelay")
  assert.equal(parseGroupRef("127.0.0.1'g").error, "loopbackRelay")
  assert.equal(groupRef("wss://[2001:db8::1]:4443/", "g").ref.relay, "wss://[2001:db8::1]:4443")
  assert.equal(groupRef("ws://127.0.0.1:7447", "g", { allowLoopback: true }).ref.relay, "ws://127.0.0.1:7447")
  assert.equal(groupRef("https://relay.example.com", "g").error, "badRelay")
})

test("Tron #2947 LOW 5: this machine however it is spelled", () => {
  for (const r of ["wss://127.0.0.2", "wss://127.1", "wss://localhost.", "wss://vault.localhost", "wss://[::]", "wss://[::ffff:127.0.0.1]", "wss://[0:0:0:0:0:0:0:1]", "wss://LOCALHOST:443"])
    assert.equal(groupRef(r, "g").error, "loopbackRelay", r)
  assert.equal(groupRef("wss://128.0.0.1", "g").ref.relay, "wss://128.0.0.1")
  assert.equal(groupRef("wss://notlocalhost.com", "g").ref.relay, "wss://notlocalhost.com")
})

test("bad relays and ids", () => {
  assert.equal(groupRef("wss://user:pw@relay.example.com", "g").error, "badRelay")
  assert.equal(groupRef("wss://relay.example.com?x=1", "g").error, "badRelay")
  assert.equal(groupRef("not a url", "g").error, "badRelay")
  assert.equal(groupRef("wss://relay.example.com", "bad id").error, "badId")
  assert.equal(groupRef("wss://relay.example.com", "").error, "badId")
  assert.equal(groupRef("wss://relay.example.com", "a".repeat(129)).error, "badId")
  assert.equal(parseGroupRef("no quote here").error, "notAGroup")
  assert.equal(parseGroupRef("host'a'b").error, "notAGroup")
})

test("one group, however its relay is spelled", () => {
  assert.deepEqual(parseGroupRef("Relay.Example.com'g").ref, groupRef("WSS://relay.example.com/", "g").ref)
})

test("metadata: name, about, picture and flags, for this group only", () => {
  const info = groupInfo(fx.metadata, ref)
  assert.equal(info.name, "Study Group")
  assert.equal(info.about, "ask, share, learn")
  assert.equal(new URL(info.picture).host, "img.example.com")
  assert.equal(info.isPrivate, false)
  assert.equal(info.isClosed, false)
  assert.equal(groupInfo(fx.metadata, groupRef("wss://groups.example.com", "another").ref), null)
})

test("admins keep their roles; members each once; junk skipped", () => {
  assert.deepEqual(groupMembers(fx.admins, ref), [{ pubkey: "a".repeat(64), roles: ["admin"] }])
  const members = groupMembers(fx.members, ref)
  assert.equal(members.length, 3)
  assert.ok(members.some(m => m.pubkey === me))
  assert.equal(groupMembers(fx.metadata, ref), null)
})

test("messages of this group only, in order, once", () => {
  let list = []
  for (const name of ["chatMine", "chatOther", "chatOtherGroup", "chatMine", "join"]) {
    const m = groupMessage(fx[name], ref, me)
    if (m) list = insertMessage(list, m)
  }
  assert.deepEqual(list.map(m => m.text), ["welcome", "GM jumped in here"])
  assert.deepEqual(list.map(m => m.mine), [false, true])
})

test("a join is confirmed by a 9000 or 39002 naming me", () => {
  assert.ok(confirmsMember(fx.putUser, ref, me.toUpperCase()))
  assert.ok(confirmsMember(fx.members, ref, me))
  assert.ok(!confirmsMember(fx.putUser, ref, "d".repeat(64)))
  assert.ok(!confirmsMember(fx.chatMine, ref, me))
})

test("filters: #h for content, #d for metadata (the Android October bug)", () => {
  assert.deepEqual(contentFilter(ref), { kinds: [9], "#h": ["studygroup1"], limit: 200 })
  assert.deepEqual(metadataFilters(ref), [
    { kinds: [39000, 39001, 39002], "#d": ["studygroup1"] },
    { kinds: [39004], "#d": ["studygroup1"] },
  ])
  assert.deepEqual(membershipFilter(ref, me.toUpperCase(), 7)["#p"], [me])
})

test("metadata REQ: relay29 refuses a filter mixing 39000-39002 with any other kind (gang 'blocked: it's not allowed to mix metadata kinds with others')", () => {
  const META = new Set([39000, 39001, 39002])
  const filters = metadataFilters(ref)
  for (const f of filters) {
    const meta = f.kinds.filter(k => META.has(k)).length
    assert.ok(meta === 0 || meta === f.kinds.length, `filter mixes metadata kinds with others: ${JSON.stringify(f.kinds)}`)
  }
  assert.deepEqual(filters.flatMap(f => f.kinds).sort(), [39000, 39001, 39002, 39004], "one REQ still asks for name, admins, members and voice")
})

test("tags", () => {
  assert.deepEqual(chatTags(ref), [["h", "studygroup1"]])
  assert.deepEqual(joinTags(ref, " "), [["h", "studygroup1"]])
  assert.deepEqual(joinTags(ref, "abc"), [["h", "studygroup1"], ["code", "abc"]])
  assert.deepEqual(leaveTags(ref), [["h", "studygroup1"]])
})

test("10009: the newest copy, its entries, a tie to the lower id", () => {
  const newest = newestList([fx.list10009Older, fx.list10009, fx.metadata], me)
  assert.equal(newest.created_at, 1764590082)
  const entries = listEntries(newest.tags)
  assert.deepEqual(entries.map(e => canonicalId(e.ref)), ["groups.example.com'studygroup1", "other.example.com'named"])
  assert.deepEqual(entries.map(e => e.name), [null, "Other"])
  const a = { id: "2".repeat(64), pubkey: me, created_at: 5, kind: 10009, tags: [] }, b = { ...a, id: "1".repeat(64) }
  assert.equal(newestList([a, b], me).id, b.id)
  assert.equal(newestList([a], "e".repeat(64)), null)
})

test("merge: leaves dropped, joins added once; tags round-trip", () => {
  const e = (t, name = null) => ({ ref: parseGroupRef(t).ref, name })
  const a = e("a.com'one"), b = e("b.com'two", "Two"), c = e("c.com'three")
  assert.deepEqual(mergedEntries([a, b], [b, c], [a.ref]), [b, c])
  const tags = entryTags([b, c])
  assert.deepEqual(tags, [["group", "two", "wss://b.com", "Two"], ["group", "three", "wss://c.com"]])
  assert.deepEqual(listEntries(tags), [b, c])
})

test("one-tag edits keep every other tag as it was (for the W3 write)", () => {
  const raw = [["group", "x", "ws://other-client"], ["r", "wss://groups.example.com"], ["group", "studygroup1", "wss://groups.example.com/"], ["d", "?"]]
  assert.deepEqual(removingEntry(ref, raw), [raw[0], raw[1], raw[3]])
  assert.deepEqual(addingEntry({ ref, name: null }, raw), raw, "already there: unchanged")
  const n = groupRef("wss://new.example", "g").ref
  assert.deepEqual(addingEntry({ ref: n, name: "N" }, raw), [...raw, ["group", "g", "wss://new.example", "N"]])
})

test("the browser's copy: joins and leaves count until the published list catches up; per account", () => {
  const mem = new Map(), storage = { getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, v) }
  const a = { ref: parseGroupRef("a.com'one").ref, name: null }, b = { ref: parseGroupRef("b.com'two").ref, name: null }
  const s = groupStore({})
  s.setRemote([a])
  s.joined(b)
  assert.deepEqual(s.shown.map(x => x.ref.id), ["one", "two"])
  s.left(a.ref)
  assert.deepEqual(s.shown.map(x => x.ref.id), ["two"])
  s.setRemote([a, b]) // the list has the join but not the leave yet
  assert.deepEqual(s.shown.map(x => x.ref.id), ["two"])
  assert.equal(s.joins.length, 0)
  s.setRemote([b]) // and now the leave
  assert.equal(s.leaves.length, 0)
  saveGroupStore("pk1", s, storage)
  assert.deepEqual(loadGroupStore("pk1", {}, storage).shown.map(x => x.ref.id), ["two"])
  assert.deepEqual(loadGroupStore("pk2", {}, storage).shown, [])
})

test("a saved ws:// loopback row is dropped without the test switch", () => {
  const s = groupStore({ remoteRead: true, remoteTags: [["group", "g", "ws://127.0.0.1:2929"]] })
  assert.equal(s.shown.length, 0)
  assert.equal(groupStore(s.data, { allowLoopback: true }).shown.length, 1)
})

test("what a send's answer means", () => {
  assert.equal(sendOutcome({ ok: true }, ref).state, "sent")
  assert.equal(sendOutcome({ ok: false, message: "duplicate: have it" }, ref).state, "sent")
  assert.equal(sendOutcome({ ok: false, message: "restricted: you are not a member of this group" }, ref).reason, "You are not a member of this group")
  assert.equal(sendOutcome({ ok: false, noConnection: true }, ref).reason, NOT_CONNECTED)
  assert.equal(sendOutcome({ ok: false, timeout: true }, ref).reason, TIMED_OUT)
  assert.match(sendOutcome({ ok: false, message: "auth-required: please authenticate" }, ref).reason, /asks you to sign in/)
  assert.equal(relayReason(""), "The relay turned it down.")
})

test("a join: joined only after the relay took it and added us, in either order; pending is a failure", () => {
  let j = joinMachine()
  assert.equal(j.answered({ ok: true }, ref), "requested")
  assert.equal(j.memberConfirmed(), "joined")
  j = joinMachine()
  assert.equal(j.memberConfirmed(), null) // before the OK
  assert.equal(j.answered({ ok: true }, ref), "joined")
  j = joinMachine()
  assert.equal(j.answered({ ok: false, message: "duplicate: already a member" }, ref), "joined")
  j = joinMachine()
  assert.equal(j.answered({ ok: false, message: "blocked: already a member" }, ref), "joined", "relay29 v0.5.1's words")
  j = joinMachine()
  assert.equal(j.answered({ ok: false, message: "restricted: closed group" }, ref), "failed")
  assert.equal(j.reason, "Closed group")
  j = joinMachine()
  j.answered({ ok: true }, ref)
  assert.equal(j.expire(), "failed")
  assert.equal(j.reason, JOIN_PENDING)
  j = joinMachine()
  assert.equal(j.expire(), "failed")
  assert.equal(j.reason, TIMED_OUT)
})
