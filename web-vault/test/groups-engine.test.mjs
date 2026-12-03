// Groups rebuild W1, the engine: join, send, leave and NIP-42 against an in-memory NIP-29 relay, with throwaway keys.
// Tron's #2940 rules: a failed send/join/leave never goes out later after a sign-in; a redial closes the old REQs.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { isOwnRelay, resetRelayAuth, setRelayAuth } from "../src/net/relay-auth.js"
import {
  ACCOUNT_CHANGED, getGroups, groupNet, groupTimings, JOIN_PENDING, JOIN_UNCONFIRMED, NOT_SIGNED, joinGroup, leaveGroup, NOT_CONNECTED, READ_ONLY, resetGroups,
  retryGroupMessage, sendGroupMessage, setGroupsTestRelay, startGroups, TIMED_OUT,
} from "../src/net/groups.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"
import { NOT_IN_GROUP } from "../src/net/groups.js"
import { groupPhotoContent, groupPreviewText, sendGroupPhoto } from "../src/net/group-photo.js"

// A browser's localStorage, in memory: the saved group rows are read from it at sign-in.
const mem = new Map()
Object.defineProperty(globalThis, "localStorage", { configurable: true, value: {
  getItem: k => mem.get(k) ?? null, setItem: (k, v) => mem.set(k, String(v)), removeItem: k => mem.delete(k), clear: () => mem.clear(),
} })
const check = (name, fn) => test(name, { timeout: 8000 }, fn)
const realWS = pool._WebSocket
after(() => { pool._WebSocket = realWS; resetGroups(); pool.destroy() })

const RELAY_SK = generateSecretKey(), RELAY_PK = getPublicKey(RELAY_SK), STRANGER = generateSecretKey()
const A = generateSecretKey(), B = generateSecretKey()
const me = getPublicKey(A)
const URL1 = "wss://groups.test", URL2 = "wss://second.test"
const ref = (id, relay = URL1) => groupRef(relay, id).ref
const until = async (f, ms = 3000) => { for (let i = 0; i * 20 < ms && !f(); i++) await new Promise(r => setTimeout(r, 20)); return f() }
const sleep = ms => new Promise(r => setTimeout(r, ms))

/**
 * A NIP-29 relay in memory, one state per URL. Groups: { open, closed, privateAuth, silent }. `privateAuth` groups
 * answer REQs and EVENTs with auth-required until the socket's AUTH by a member lands; `silent` never sends an OK.
 * `log` records every frame it got as [type, url, detail].
 */
function nip29Relays({ log, down = new Set() }) {
  const relays = new Map()
  const stateOf = url => {
    if (!relays.has(url)) relays.set(url, { events: [], members: new Map(), groups: new Map(), sockets: new Set() })
    return relays.get(url)
  }
  const sign = (url, t) => { const ev = finalizeEvent({ created_at: Math.floor(Date.now() / 1000), content: "", ...t }, RELAY_SK); stateOf(url).events.push(ev); return ev }
  const matches = (f, ev) => (!f.kinds || f.kinds.includes(ev.kind)) && (!f.authors || f.authors.includes(ev.pubkey)) &&
    Object.entries(f).every(([k, v]) => !k.startsWith("#") || ev.tags.some(t => t[0] === k.slice(1) && v.includes(t[1]))) &&
    (f.since == null || ev.created_at >= f.since)
  class Sock {
    static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
    constructor(url) {
      this.url = url.replace(/\/$/, ""); this.readyState = 0; this.subs = new Map(); this.authed = ""; this.challenge = "c" + Math.random()
      log.push(["OPEN", this.url])
      setTimeout(() => {
        if (down.has(this.url)) { this.readyState = 3; this.onerror?.({}); return }
        this.readyState = 1; stateOf(this.url).sockets.add(this); this.onopen?.(); this.reply(["AUTH", this.challenge])
      })
    }
    get st() { return stateOf(this.url) }
    reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
    groupOf(id) { return this.st.groups.get(id) }
    needsAuth(id) { const g = this.groupOf(id); return g?.privateAuth && !this.authed }
    broadcast(ev) { for (const s of this.st.sockets) for (const [sid, fs] of s.subs) if (fs.some(f => matches(f, ev))) s.reply(["EVENT", sid, ev]) }
    send(raw) {
      const [type, a, ...rest] = JSON.parse(raw)
      if (type === "AUTH") {
        const ok = a.kind === 22242 && verifyEvent(a) && a.tags.some(t => t[0] === "challenge" && t[1] === this.challenge)
        if (ok) this.authed = a.pubkey
        log.push(["AUTH", this.url, ok])
        return this.reply(["OK", a.id, ok, ok ? "" : "auth-required: bad"])
      }
      if (type === "CLOSE") { this.subs.delete(a); log.push(["CLOSE", this.url, a]); return }
      if (type === "REQ") {
        log.push(["REQ", this.url, a])
        const id = rest[0]?.["#h"]?.[0] ?? rest[0]?.["#d"]?.[0]
        if (id && this.needsAuth(id)) return this.reply(["CLOSED", a, "auth-required: this group is private"])
        // relay29: a private group's content REQ is closed until AUTH, but its metadata REQ is answered without the
        // admins and members, and no CLOSED.
        const g = this.groupOf(id), readsLocked = g?.readAuth && !this.authed
        if (readsLocked && rest[0]?.["#h"]) return this.reply(["CLOSED", a, "auth-required: trying to read from a private group"])
        this.subs.set(a, rest)
        for (const ev of this.st.events) if (rest.some(f => matches(f, ev)) && !(readsLocked && (ev.kind === 39001 || ev.kind === 39002))) this.reply(["EVENT", a, ev])
        return this.reply(["EOSE", a])
      }
      if (type !== "EVENT") return
      const ev = a, h = ev.tags.find(t => t[0] === "h")?.[1], g = this.groupOf(h)
      log.push(["EVENT", this.url, ev.kind, ev.id])
      if (g?.silent) return
      if (!g) return this.reply(["OK", ev.id, false, "invalid: group doesn't exist"])
      if (this.needsAuth(h)) return this.reply(["OK", ev.id, false, "auth-required: sign in first"])
      const members = this.st.members.get(h) ?? new Set()
      if (ev.kind === 9021) {
        if (members.has(ev.pubkey)) return this.reply(["OK", ev.id, false, "duplicate: already a member"])
        if (g.closed) return this.reply(["OK", ev.id, false, "restricted: this group is closed"])
        members.add(ev.pubkey); this.st.members.set(h, members)
        this.reply(["OK", ev.id, true, ""])
        const put = sign(this.url, { kind: 9000, tags: [["h", h], ["p", ev.pubkey, "member"]] })
        setTimeout(() => this.broadcast(put), 30)
        return
      }
      if (ev.kind === 9022) { members.delete(ev.pubkey); return this.reply(["OK", ev.id, true, ""]) }
      if (ev.kind === 9) {
        if (!members.has(ev.pubkey)) return this.reply(["OK", ev.id, false, "restricted: you are not a member of this group"])
        if (this.st.events.some(e => e.id === ev.id)) return this.reply(["OK", ev.id, false, "duplicate: have it"])
        this.st.events.push(ev); this.reply(["OK", ev.id, true, ""]); this.broadcast(ev)
      }
    }
    close() { this.readyState = 3; this.st.sockets.delete(this); this.onclose?.({}) }
  }
  return {
    Sock, stateOf,
    group(url, id, opts = {}) {
      stateOf(url).groups.set(id, opts)
      sign(url, { kind: 39000, tags: [["d", id], ["name", `Group ${id}`], ...(opts.closed ? [["closed"]] : [])] })
      if (opts.members) {
        stateOf(url).members.set(id, new Set(opts.members))
        sign(url, { kind: 39002, tags: [["d", id], ...opts.members.map(pk => ["p", pk])] })
      }
    },
    /** Stores and broadcasts someone else's event, as a relay that keeps whatever it is given would. */
    inject(url, ev) {
      stateOf(url).events.push(ev)
      for (const s of stateOf(url).sockets) s.broadcast(ev)
    },
    kill(url) { down.add(url); for (const s of [...stateOf(url).sockets]) s.close() },
    revive(url) { down.delete(url) },
  }
}

const signerOf = (sk, { slowAuthMs = 0 } = {}) => ({
  signEvent: async t => { if (t.kind === 22242 && slowAuthMs) await sleep(slowAuthMs); return finalizeEvent(t, sk) },
})
let log, R, lastCtx
const again = () => startGroups(lastCtx)
function signIn({ sk = A, method = "nip07", signer = signerOf(sk) } = {}) {
  const session = { method, pubkey: getPublicKey(sk) }
  setRelayAuth({ session, signer })
  startGroups((lastCtx = { session, signer, account: null, vault: null }))
}

beforeEach(() => {
  resetGroups(); resetRelayAuth()
  for (const r of [...pool.relays.values()]) r.close()
  pool.relays.clear()
  log = []
  R = nip29Relays({ log })
  pool._WebSocket = R.Sock
  groupTimings.send = 600; groupTimings.join = 900; groupTimings.connect = 500; groupTimings.backoffMax = 200; groupTimings.nip11 = 300
  groupNet.fetch = async () => ({ json: async () => ({ pubkey: RELAY_PK }) }) // NIP-11: the relay names its key
  globalThis.localStorage?.clear?.()
})

check("join an open group: joined after the relay adds us, the row shows, its relay counts as own, the name loads", async () => {
  R.group(URL1, "open1")
  signIn()
  const r = await joinGroup(ref("open1"), "")
  assert.deepEqual(r, { state: "joined", reason: "" })
  assert.deepEqual(getGroups().entries.map(e => e.ref.id), ["open1"])
  assert.ok(isOwnRelay(URL1))
  assert.ok(await until(() => getGroups().groups.get(groupKey(ref("open1")))?.info?.name === "Group open1"))
})

check("send: sending, then sent and in the chat once; a refused send fails with the relay's reason and Retry keeps it failed", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  assert.equal(await sendGroupMessage("hello", ref("open1")), null)
  assert.equal(getGroups().outgoing[0].state, "sending")
  assert.ok(await until(() => getGroups().outgoing.length === 0))
  const g = () => getGroups().groups.get(groupKey(ref("open1")))
  assert.deepEqual(g().messages.map(m => [m.text, m.mine]), [["hello", true]])
  // Taken out behind our back: the next send is refused.
  R.stateOf(URL1).members.get("open1").delete(me)
  await sendGroupMessage("again", ref("open1"))
  assert.ok(await until(() => getGroups().outgoing[0]?.state === "failed"))
  assert.equal(getGroups().outgoing[0].reason, "You are not a member of this group")
  retryGroupMessage(getGroups().outgoing[0].id)
  assert.ok(await until(() => getGroups().outgoing[0]?.state === "failed"))
})

check("a closed group refuses the join: failed with its reason, nothing saved", async () => {
  R.group(URL1, "shut", { closed: true })
  signIn()
  const r = await joinGroup(ref("shut"))
  assert.deepEqual(r, { state: "failed", reason: "This group is closed" })
  assert.equal(getGroups().entries.length, 0)
})

check("a relay that never answers: the join fails on time and the leave keeps the row", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  R.stateOf(URL1).groups.get("open1").silent = true
  const r = await leaveGroup(ref("open1"))
  assert.deepEqual(r, { state: "failed", reason: TIMED_OUT })
  assert.deepEqual(getGroups().entries.map(e => e.ref.id), ["open1"])
  R.group(URL2, "quiet", { silent: true })
  assert.equal((await joinGroup(ref("quiet", URL2))).reason, TIMED_OUT)
})

check("leave: once the relay takes it, the row goes", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  assert.equal((await leaveGroup(ref("open1"))).state, "sent")
  assert.equal(getGroups().entries.length, 0)
  assert.ok(!R.stateOf(URL1).members.get("open1").has(me))
})

check("a private group: the REQ and the join go through after the automatic sign-in", async () => {
  R.group(URL1, "priv", { privateAuth: true })
  signIn()
  const r = await joinGroup(ref("priv"))
  assert.equal(r.state, "joined")
  assert.deepEqual(log.filter(e => e[0] === "AUTH").map(e => e[2]), [true])
  assert.equal(log.filter(e => e[0] === "EVENT" && e[2] === 9021).length, 2, "refused once, sent once more after the AUTH OK")
})

check("Tron #2940 MUST: a join that failed while the sign-in was still running is never sent after it", async () => {
  R.group(URL1, "priv", { privateAuth: true })
  signIn({ signer: signerOf(A, { slowAuthMs: 1300 }) }) // the AUTH is signed after the 900 ms join deadline
  const r = await joinGroup(ref("priv"))
  assert.deepEqual(r, { state: "failed", reason: TIMED_OUT })
  assert.ok(await until(() => log.some(e => e[0] === "AUTH"), 3000), "the sign-in itself still happens")
  await sleep(300)
  assert.equal(log.filter(e => e[0] === "EVENT" && e[2] === 9021).length, 1, "the refused join is not sent again")
  assert.ok(!R.stateOf(URL1).members.get("priv")?.has(me), "so the relay never added us")
})

check("Tron #2940 MUST: a leave that failed while the sign-in ran doesn't take us out later", async () => {
  R.group(URL1, "priv", { privateAuth: true })
  signIn()
  await joinGroup(ref("priv"))
  for (const r of [...pool.relays.values()]) r.close() // a fresh connection: the next EVENT needs a new sign-in
  pool.relays.clear()
  signIn({ signer: signerOf(A, { slowAuthMs: 900 }) }) // same account: rows kept
  const r = await leaveGroup(ref("priv"))
  assert.deepEqual(r, { state: "failed", reason: TIMED_OUT })
  await sleep(1200)
  assert.ok(R.stateOf(URL1).members.get("priv").has(me), "still a member: the failed leave was withdrawn")
  assert.deepEqual(getGroups().entries.map(e => e.ref.id), ["priv"])
})

check("relay down: a send fails at once as not connected, the row says it can't reach it, and it comes back", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  R.kill(URL1)
  assert.ok(await until(() => getGroups().relay(URL1).state === "down", 4000))
  assert.match(getGroups().relay(URL1).reason, /Can't reach groups\.test/)
  await sendGroupMessage("x", ref("open1"))
  assert.ok(await until(() => getGroups().outgoing[0]?.state === "failed"))
  assert.equal(getGroups().outgoing[0].reason, NOT_CONNECTED)
  R.revive(URL1)
  again() // the tab comes back / the browser is online
  assert.ok(await until(() => getGroups().relay(URL1).state === "connected", 4000))
  retryGroupMessage(getGroups().outgoing[0].id)
  assert.ok(await until(() => getGroups().outgoing.length === 0))
})

check("Tron #2940 SHOULD 1: redials don't pile up REQs; each live socket holds each of our REQs once", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  for (let i = 0; i < 3; i++) {
    R.kill(URL1)
    await until(() => getGroups().relay(URL1).state === "down", 4000)
    R.revive(URL1)
    again()
    assert.ok(await until(() => getGroups().relay(URL1).state === "connected", 4000))
  }
  await sleep(200)
  const live = [...R.stateOf(URL1).sockets]
  assert.equal(live.length, 1, "one socket")
  assert.equal(live[0].subs.size, 2, "content + metadata, once each")
})

check("account switch mid-join: the join ends as switched; the new account starts with no rows", async () => {
  R.group(URL1, "priv", { privateAuth: true })
  signIn({ signer: signerOf(A, { slowAuthMs: 400 }) })
  const p = joinGroup(ref("priv"))
  await sleep(50)
  signIn({ sk: B })
  assert.deepEqual(await p, { state: "failed", reason: ACCOUNT_CHANGED })
  assert.equal(getGroups().entries.length, 0)
  assert.ok(!isOwnRelay(URL1))
  await sleep(600) // A's slow AUTH finishes on this test's sockets, not the next one's
})

check("read-only: no join, no send", async () => {
  R.group(URL1, "open1")
  const session = { method: "readonly", pubkey: me }, signer = { readOnly: true }
  setRelayAuth({ session, signer }); startGroups({ session, signer })
  assert.equal((await joinGroup(ref("open1"))).reason, READ_ONLY)
  assert.equal(await sendGroupMessage("x", ref("open1")), READ_ONLY)
  assert.equal(log.filter(e => e[0] === "EVENT").length, 0)
})

check("loopback rows need the test switch", () => {
  setGroupsTestRelay(false)
  assert.equal(groupRef("ws://127.0.0.1:2929", "g").error, "loopbackRelay")
})

check("a private group's members load after the sign-in, though the relay answered the first REQ without them", async () => {
  R.group(URL1, "priv", { readAuth: true, members: [me, "d".repeat(64)] })
  globalThis.localStorage.setItem(`nv-groups-v1:${me}`, JSON.stringify({ remoteRead: true, remoteTags: [["group", "priv", URL1]] }))
  signIn()
  const g = () => getGroups().groups.get(groupKey(ref("priv")))
  assert.deepEqual(getGroups().entries.map(e => e.ref.id), ["priv"], "the saved row shows at once")
  assert.ok(await until(() => g()?.members?.length === 2), "members after the sign-in")
  assert.equal(g().info.name, "Group priv")
  assert.equal(g().problem, "")
  assert.deepEqual(log.filter(e => e[0] === "AUTH").map(e => e[2]), [true])
})

check("Tron #2947 SHOULD 1: Retry after a withdrawn failure is signed in and sent like any send", async () => {
  R.group(URL1, "priv", { privateAuth: true })
  signIn()
  await joinGroup(ref("priv"))
  const fresh = () => { for (const r of [...pool.relays.values()]) r.close(); pool.relays.clear() }
  fresh()
  signIn({ signer: signerOf(A, { slowAuthMs: 900 }) })
  await sendGroupMessage("first try", ref("priv"))
  assert.ok(await until(() => getGroups().outgoing[0]?.state === "failed"))
  assert.equal(getGroups().outgoing[0].reason, TIMED_OUT)
  await sleep(1000)
  fresh() // a new connection: the retry is refused with auth-required again
  signIn()
  retryGroupMessage(getGroups().outgoing[0].id)
  assert.ok(await until(() => getGroups().outgoing.length === 0), "sent after the sign-in")
  assert.ok(R.stateOf(URL1).events.some(e => e.content === "first try"))
})

check("Tron #2947 SHOULD 2: a stranger's 9000 naming me doesn't complete a join", async () => {
  R.group(URL1, "shut", { closed: true })
  signIn()
  const p = joinGroup(ref("shut"))
  await sleep(150)
  R.inject(URL1, finalizeEvent({ kind: 9000, created_at: Math.floor(Date.now() / 1000), tags: [["h", "shut"], ["p", me, "member"]], content: "" }, STRANGER))
  R.inject(URL1, finalizeEvent({ kind: 39002, created_at: Math.floor(Date.now() / 1000), tags: [["d", "shut"], ["p", me]], content: "" }, STRANGER))
  assert.deepEqual(await p, { state: "failed", reason: "This group is closed" })
  assert.equal(getGroups().entries.length, 0)
})

check("Tron #2947 SHOULD 2: on a relay with no NIP-11 key, a stranger's 39000 first and their 9000 confirm nothing", async () => {
  groupNet.fetch = async () => { throw new Error("no NIP-11") }
  R.inject(URL1, finalizeEvent({ kind: 39000, created_at: 1, tags: [["d", "open1"], ["name", "Stranger's name"]], content: "" }, STRANGER))
  R.group(URL1, "open1")
  R.inject(URL1, finalizeEvent({ kind: 39002, created_at: 1, tags: [["d", "open1"], ["p", "d".repeat(64)]], content: "" }, STRANGER))
  signIn()
  const p = joinGroup(ref("open1"))
  // While the join waits: the name shows (display only), the stranger's member list doesn't.
  assert.ok(await until(() => getGroups().groups.get(groupKey(ref("open1")))?.info?.name, 800), "a 39000 still names it")
  assert.equal(getGroups().groups.get(groupKey(ref("open1"))).members, null, "members from an unknown signer aren't shown")
  assert.deepEqual(await p, { state: "failed", reason: JOIN_UNCONFIRMED })
  assert.equal(getGroups().entries.length, 0, "not saved")
})

check("a NIP-11 that never answers ends unconfirmed on time and doesn't hold the REQs", async () => {
  groupNet.fetch = () => new Promise(() => {})
  R.group(URL1, "open1")
  signIn()
  const p = joinGroup(ref("open1"))
  assert.ok(await until(() => getGroups().groups.get(groupKey(ref("open1")))?.info?.name === "Group open1", 800), "the metadata REQ went out without the NIP-11")
  const t0 = Date.now()
  assert.equal((await p).reason, JOIN_UNCONFIRMED)
  assert.ok(Date.now() - t0 < 1500, "ends on the join deadline")
})

check("Tron #2947 SHOULD 2: with the relay's key, its own 9000 joins and someone else's 39000 is ignored", async () => {
  R.inject(URL1, finalizeEvent({ kind: 39000, created_at: 9e9, tags: [["d", "open1"], ["name", "Hijacked"]], content: "" }, STRANGER))
  R.group(URL1, "open1")
  signIn()
  assert.equal((await joinGroup(ref("open1"))).state, "joined")
  await sleep(100)
  assert.equal(getGroups().groups.get(groupKey(ref("open1"))).info.name, "Group open1")
})

check("Tron #2947 LOW 3 + 4: joinGroup re-checks the relay, and a declined signature dials nothing and signs in nowhere", async () => {
  signIn()
  assert.match((await joinGroup({ relay: "wss://x.fips", id: "g" })).reason, /Mesh/)
  assert.match((await joinGroup({ relay: "ws://127.0.0.2:1", id: "g" })).reason, /this computer/)
  const session = { method: "nip07", pubkey: me }, signer = { signEvent: async () => { throw new Error("declined") } }
  setRelayAuth({ session, signer }); startGroups({ session, signer })
  assert.equal((await joinGroup(ref("open1", URL2))).reason, NOT_SIGNED)
  assert.ok(!isOwnRelay(URL2))
  assert.equal(log.filter(e => e[0] === "OPEN" && e[1] === URL2).length, 0)
})

check("a relay whose NIP-11 `self` differs from `pubkey` (pyramid): `self` signs, so it joins and its 39000 names the group", async () => {
  const OPERATOR = getPublicKey(STRANGER)
  groupNet.fetch = async () => ({ json: async () => ({ self: RELAY_PK, pubkey: OPERATOR }) })
  R.inject(URL1, finalizeEvent({ kind: 39000, created_at: 9e9, tags: [["d", "open1"], ["name", "Operator's name"]], content: "" }, STRANGER))
  R.group(URL1, "open1")
  signIn()
  assert.equal((await joinGroup(ref("open1"))).state, "joined")
  assert.ok(await until(() => getGroups().groups.get(groupKey(ref("open1")))?.info?.name === "Group open1"), "the self-signed 39000 is believed")
  await sleep(100)
  assert.equal(getGroups().groups.get(groupKey(ref("open1"))).info.name, "Group open1", "the operator key isn't the signer")
})

check("Tron #2947 LOW: a NIP-11 that failed once is asked again by the next join", async () => {
  let calls = 0
  groupNet.fetch = async () => { if (calls++ === 0) throw new Error("slow"); return { json: async () => ({ pubkey: RELAY_PK }) } }
  R.group(URL1, "open1"); R.group(URL1, "open2")
  signIn()
  assert.equal((await joinGroup(ref("open1"))).reason, JOIN_UNCONFIRMED)
  assert.equal((await joinGroup(ref("open2"))).state, "joined")
  assert.equal(calls, 2)
})

check("group audio G5: the room and who is in it come only from the relay's key; a stranger's 39000/39004 change nothing", async () => {
  R.group(URL1, "talk")
  signIn()
  await joinGroup(ref("talk"))
  const g = () => getGroups().groups.get(groupKey(ref("talk")))
  const t = Math.floor(Date.now() / 1000) + 5
  const someone = getPublicKey(B)
  // A stranger first: a fake room and fake faces.
  R.inject(URL1, finalizeEvent({ kind: 39000, created_at: t, content: "", tags: [["d", "talk"], ["name", "fake"], ["livekit"]] }, STRANGER))
  R.inject(URL1, finalizeEvent({ kind: 39004, created_at: t, content: "", tags: [["d", "talk"], ["participant", someone]] }, STRANGER))
  await sleep(80)
  assert.equal(g().voice?.hasRoom ?? false, false)
  assert.equal(g().voiceHere, null)
  // The relay's own.
  R.inject(URL1, finalizeEvent({ kind: 39000, created_at: t + 1, content: "", tags: [["d", "talk"], ["name", "Talk"], ["livekit"]] }, RELAY_SK))
  R.inject(URL1, finalizeEvent({ kind: 39004, created_at: t + 1, content: "", tags: [["d", "talk"], ["participant", someone]] }, RELAY_SK))
  assert.ok(await until(() => g().voice?.hasRoom === true && g().voiceHere?.[0] === someone))
  assert.ok(log.some(([type, url, sid]) => type === "REQ" && url === URL1), "the metadata REQ asks for 39004 too")
})

check("a mention from the @ list rides as a p tag on the group message (Messages step 3)", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  const other = getPublicKey(B)
  assert.equal(await sendGroupMessage(`hi nostr:${other}`, ref("open1"), { mentions: [other, other, "not-hex"] }), null)
  assert.ok(await until(() => getGroups().outgoing.length === 0))
  const sent = R.stateOf(URL1).events.find(e => e.kind === 9 && e.pubkey === me)
  assert.deepEqual(sent.tags, [["h", "open1"], ["p", other]], "one p per person, nothing that isn't a pubkey")
  await sendGroupMessage("plain", ref("open1"))
  assert.ok(await until(() => getGroups().outgoing.length === 0))
  assert.deepEqual(R.stateOf(URL1).events.filter(e => e.kind === 9 && e.pubkey === me).at(-1).tags, [["h", "open1"]])
})

check("a kind 7 in the group is a reaction on the message it names, never a chat message (Messages step 2)", async () => {
  R.group(URL1, "open1")
  signIn()
  await joinGroup(ref("open1"))
  await sendGroupMessage("react to me", ref("open1"))
  assert.ok(await until(() => getGroups().outgoing.length === 0))
  const target = R.stateOf(URL1).events.find(e => e.kind === 9).id
  const r = finalizeEvent({ kind: 7, created_at: Math.floor(Date.now() / 1000), content: "🔥", tags: [["h", "open1"], ["e", target], ["p", me], ["k", "9"]] }, B)
  R.stateOf(URL1).events.push(r)
  for (const s of R.stateOf(URL1).sockets) { s.broadcast(r); break }
  const g = () => getGroups().groups.get(groupKey(ref("open1")))
  assert.ok(await until(() => g().reactions.size === 1))
  assert.deepEqual({ ...g().reactions.get(r.id) }, { id: r.id, from: getPublicKey(B), at: r.created_at, target, emoji: "🔥" })
  assert.deepEqual(g().messages.map(m => m.text), ["react to me"])
})

check("a photo in a group: up to Blossom first, then a kind 9 with the link after the words and an imeta tag (Messages step 6)", async () => {
  R.group(URL1, "open1")
  signIn()
  const file = { type: "image/jpeg" }
  const uploads = []
  const upload = async (f, o) => { uploads.push([f, o.servers]); return { url: "https://blossom.example/" + "ab".repeat(32) + ".jpg", sha256: "ab".repeat(32), mime: "image/jpeg", size: 1234, server: "https://blossom.example" } }
  // Not in the group yet: nothing goes up.
  assert.equal(await sendGroupPhoto({}, ref("open1"), "x", file, { upload, servers: ["https://blossom.example"], size: async () => null }), NOT_IN_GROUP)
  assert.equal(uploads.length, 0)
  await joinGroup(ref("open1"))
  const other = getPublicKey(B)
  assert.equal(await sendGroupPhoto({}, ref("open1"), " look ", file, { mentions: [other], upload, servers: ["https://blossom.example"], size: async () => ({ width: 640, height: 480 }) }), null)
  assert.deepEqual(uploads, [[file, ["https://blossom.example"]]])
  assert.ok(await until(() => getGroups().outgoing.length === 0))
  const sent = R.stateOf(URL1).events.filter(e => e.kind === 9 && e.pubkey === me).at(-1)
  const url = "https://blossom.example/" + "ab".repeat(32) + ".jpg"
  assert.equal(sent.content, `look\n${url}`)
  assert.deepEqual(sent.tags, [["h", "open1"], ["p", other], ["imeta", `url ${url}`, "m image/jpeg", `x ${"ab".repeat(32)}`, "dim 640x480", "size 1234"]])
  // Only imeta rides along with a message.
  await sendGroupMessage("t", ref("open1"), { imeta: [["p", "x"], ["imeta"], ["imeta", 5], ["imeta", "url https://a.example/b.png"]] })
  assert.ok(await until(() => getGroups().outgoing.length === 0))
  assert.deepEqual(R.stateOf(URL1).events.filter(e => e.kind === 9 && e.pubkey === me).at(-1).tags, [["h", "open1"], ["imeta", "url https://a.example/b.png"]])
})

check("group photo text: words then the link; the row's preview drops the link, or says Photo", () => {
  assert.equal(groupPhotoContent(" look ", "https://b.example/x.jpg"), "look\nhttps://b.example/x.jpg")
  assert.equal(groupPhotoContent("", "https://b.example/x.jpg"), "https://b.example/x.jpg")
  assert.equal(groupPreviewText("https://b.example/x.jpg"), "Photo")
  assert.equal(groupPreviewText("look\nhttps://b.example/x.JPG"), "look")
  assert.equal(groupPreviewText("see https://b.example/page"), "see https://b.example/page", "a link that isn't a photo stays")
  assert.equal(groupPreviewText("https://b.example/x.jpg is cool"), "https://b.example/x.jpg is cool", "only a link at the end")
})
