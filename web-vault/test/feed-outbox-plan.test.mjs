// W-O1 (outbox model): the Following feed also reads each follow's own write relays, chosen greedily as the apps and
// the engine choose them (FeedOutboxPlan / feedOutboxPlan). Stubbed relays and storage: nothing is reached.
import test from "node:test"
import assert from "node:assert/strict"
import { syncFeed } from "../src/net/sync.js"
import { watchFollowing } from "../src/net/feed-live.js"
import {
  OUTBOX_EXTRA_RELAYS, OUTBOX_LISTS_KEEP_MS, OUTBOX_NONE_KEEP_MS, followingPlan, keepOutboxes, keptOutboxes, outboxKey, outboxPlan, planFor,
  sharedFollowingPlan, forgetSharedPlan,
} from "../src/net/feed-outbox-plan.js"
import { followOutboxes } from "../src/net/relay-suggestions.js"

const pk = n => String(n).padStart(64, "0")
const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), m } }

test("a relay key: public wss by hostname only, one spelling, dead hosts out (nos.lol is not one here)", () => {
  assert.equal(outboxKey("wss://Relay.Example.com/"), "wss://relay.example.com")
  assert.equal(outboxKey("wss://nos.lol/"), "wss://nos.lol")
  assert.equal(outboxKey("wss://relay.example.com:444/inbox/"), "wss://relay.example.com:444/inbox")
  for (const bad of ["ws://relay.example.com", "wss://127.0.0.1", "wss://127.1", "wss://0x7f.1", "wss://[::1]", "wss://10.0.0.2:4848",
    "wss://localhost", "wss://box.local", "wss://abc.onion", "wss://dotless", "wss://nostr.mom", "nonsense", null])
    assert.equal(outboxKey(bad), null, String(bad))
})

test("the plan: each follow from 2 of their relays, one of yours counting as one; greedy, ties by address", () => {
  const w = new Map([
    [pk(1), ["wss://mine.example.com", "wss://mine2.example.com", "wss://big.example.com"]], // two of yours: nothing added
    [pk(2), ["wss://big.example.com"]], // one relay only: that one
    [pk(3), ["wss://BIG.example.com/", "wss://small.example.com"]], // both
    [pk(4), ["wss://big.example.com", "wss://mine.example.com"]], // one of yours + big
    [pk(5), ["wss://small.example.com", "wss://tiny.example.com"]],
    [pk(6), ["ws://127.0.0.1:4869"]], // nothing usable: no list
  ])
  const plan = outboxPlan([pk(1), pk(2), pk(3), pk(4), pk(5), pk(6), pk(7)], w, ["wss://mine.example.com/", "wss://mine2.example.com"])
  assert.deepEqual([...plan], [
    ["wss://big.example.com", [pk(2), pk(3), pk(4)]],
    ["wss://small.example.com", [pk(3), pk(5)]],
    ["wss://tiny.example.com", [pk(5)]],
  ])
  assert.deepEqual(plan.noList, [pk(6)], "pk(7)'s list was never fetched: not counted as having none")
})

test("an avoided relay is left out and its follows go to their next relay; all avoided counts as unreachable", () => {
  const w = new Map([
    [pk(1), ["wss://slow.example.com", "wss://a.example.com", "wss://b.example.com"]],
    [pk(2), ["wss://slow.example.com"]],
  ])
  const plan = outboxPlan([pk(1), pk(2)], w, [], 20, { avoid: new Set(["wss://slow.example.com"]) })
  assert.deepEqual([...plan], [["wss://a.example.com", [pk(1)]], ["wss://b.example.com", [pk(1)]]])
  assert.deepEqual(plan.unreachable, [pk(2)])
})

test("public relays: only when asked, only for follows with no usable list, never one of yours", () => {
  const w = new Map([[pk(1), []], [pk(2), ["wss://a.example.com"]]])
  const off = outboxPlan([pk(1), pk(2)], w, ["wss://relay.btcforplebs.com"])
  assert.deepEqual([...off.keys()], ["wss://a.example.com"])
  const on = outboxPlan([pk(1), pk(2)], w, ["wss://relay.btcforplebs.com"], 20, { publicRelays: ["wss://relay.primal.net", "wss://relay.snort.social", "wss://relay.btcforplebs.com"] })
  assert.deepEqual([...on], [["wss://a.example.com", [pk(2)]], ["wss://relay.primal.net", [pk(1)]], ["wss://relay.snort.social", [pk(1)]]])
})

test("lists are kept 24 h in this browser; only new follows are asked; a failed ask plans from what is known", async () => {
  const storage = memStorage(), asked = []
  const fetch = async ({ follows }) => { asked.push(follows); return new Map(follows.map(f => [f, [`wss://out-${f.slice(-1)}.example.com`]])) }
  const t0 = 1_000_000_000_000
  const p1 = await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: [], storage, now: t0, fetch })
  assert.deepEqual([...p1.keys()].sort(), ["wss://out-1.example.com", "wss://out-2.example.com"])
  await followingPlan({ me: "me", follows: [pk(1), pk(2), pk(3)], relays: [], storage, now: t0 + 1000, fetch })
  assert.deepEqual(asked, [[pk(1), pk(2)], [pk(3)]], "only the new follow is asked")
  assert.equal(keptOutboxes("me", { storage, now: t0 + OUTBOX_LISTS_KEEP_MS - 1 }).size, 3)
  assert.equal(keptOutboxes("me", { storage, now: t0 + OUTBOX_LISTS_KEEP_MS }), null, "the 24 h run from the first ask")
  const down = await followingPlan({ me: "other", follows: [pk(1)], relays: [], storage, now: t0, fetch: async () => { throw new Error("down") } })
  assert.equal(down.size, 0)
  keepOutboxes("x", new Map([[pk(1), ["wss://a.example.com", "ws://192.168.1.2", "wss://b.example.com", "wss://c.example.com", "wss://d.example.com", "wss://e.example.com"]]]), { storage, now: t0 })
  assert.deepEqual(keptOutboxes("x", { storage, now: t0 }).get(pk(1)), ["wss://a.example.com", "wss://b.example.com", "wss://c.example.com", "wss://d.example.com"])
})

test("planFor: a group of follows asks each extra relay only for its own picks in that group", () => {
  const plan = new Map([["wss://a.example.com", [pk(1), pk(300)]], ["wss://b.example.com", [pk(301)]]])
  assert.deepEqual(planFor(plan, [pk(1), pk(2)]), [["wss://a.example.com", [pk(1)]]])
  assert.deepEqual(planFor(null, [pk(1)]), [])
})

test("syncFeed asks your relays for everyone and each extra relay for its picks; an extra failing fails nothing", async () => {
  const asks = []
  const note = (id, author) => ({ id: id.padStart(64, "0"), pubkey: author, kind: 1, created_at: 1000, tags: [], content: "", sig: "" })
  const query = async ([url], filter) => {
    asks.push({ url, authors: filter.authors })
    if (url === "wss://broken.example.com") throw new Error("down")
    // The outbox answers after your relay: the sync still waits for it, so its note counts.
    if (url === "wss://out.example.com") { await new Promise(r => setTimeout(r, 30)); return [note("a1", pk(2))] }
    return [note("b1", pk(1))]
  }
  const stored = []
  const vault = { feed: { query: async () => [], event: async ev => { stored.push(ev.id); return { ok: true, message: "" } } } }
  const outboxes = Promise.resolve(new Map([["wss://out.example.com", [pk(2)]], ["wss://broken.example.com", [pk(3)]]]))
  const n = await syncFeed(vault, [pk(1), pk(2), pk(3)], ["wss://mine.example.com"], { query, reach: async () => {}, outboxes })
  assert.equal(n, 2)
  assert.deepEqual(asks.find(a => a.url === "wss://mine.example.com").authors, [pk(1), pk(2), pk(3)])
  assert.deepEqual(asks.find(a => a.url === "wss://out.example.com").authors, [pk(2)])
  assert.deepEqual(asks.find(a => a.url === "wss://broken.example.com").authors, [pk(3)])
})

test("the live Following watch keeps each extra relay open for its picks, and closes them all", async () => {
  const subs = []
  const subscribe = (urls, filter) => { const s = { urls, filter, closed: false, close() { s.closed = true } }; subs.push(s); return s }
  const close = watchFollowing({ vault: { feed: {} }, follows: [pk(1), pk(2)], relays: ["wss://mine.example.com"], onNotes: () => {}, subscribe,
    outboxes: Promise.resolve(new Map([["wss://out.example.com", [pk(2)]]])) })
  await new Promise(r => setTimeout(r, 5))
  assert.deepEqual(subs.map(s => [s.urls, s.filter.authors]), [[["wss://mine.example.com"], [pk(1), pk(2)]], [["wss://out.example.com"], [pk(2)]]])
  close()
  assert.ok(subs.every(s => s.closed))
})

test("syncFeed stores only the follows asked about and the feed's kinds, from an extra relay and from yours (#2773)", async () => {
  const ev = (id, author, kind = 1) => ({ id: id.padStart(64, "0"), pubkey: author, kind, created_at: 1000, tags: [], content: "", sig: "" })
  const stranger = "f".repeat(64)
  const query = async ([url]) => url === "wss://out.example.com"
    ? [ev("a1", pk(2)), ev("a2", stranger), ev("a3", pk(1)), ev("a4", pk(2), 3)] // pk(1) wasn't asked of this relay
    : [ev("b1", pk(1)), ev("b2", stranger), ev("b3", pk(1), 0)]
  const stored = []
  const vault = { feed: { query: async () => [], event: async e => { stored.push(e.id); return { ok: true, message: "" } } } }
  await syncFeed(vault, [pk(1), pk(2)], ["wss://mine.example.com"], { query, reach: async () => {},
    outboxes: new Map([["wss://out.example.com", [pk(2)]]]) })
  assert.deepEqual(stored.sort(), ["a1", "b1"].map(id => id.padStart(64, "0")))
})

test("a failed list ask isn't kept as 'no list': the next load asks again (#2773)", async () => {
  const storage = memStorage(), asked = []
  const t0 = 1_000_000_000_000
  // Offline: every ask comes back empty and nobody is heard.
  const offline = async ({ follows }) => { asked.push(follows); return new Map() }
  await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: [], storage, now: t0, fetch: offline })
  await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: [], storage, now: t0 + 1000, fetch: offline })
  assert.deepEqual(asked, [[pk(1), pk(2)], [pk(1), pk(2)]])
  assert.equal(keptOutboxes("me", { storage, now: t0 + 1000 }), null, "nothing was kept")
})

test("a follow heard to have no list is kept an hour, not the whole 24 h (#2773)", async () => {
  const storage = memStorage(), asked = []
  const t0 = 1_000_000_000_000
  const fetch = async ({ follows, heard }) => {
    asked.push(follows); follows.forEach(f => heard.add(f))
    return new Map(follows.filter(f => f === pk(1)).map(f => [f, ["wss://out-1.example.com"]]))
  }
  await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: [], storage, now: t0, fetch })
  assert.deepEqual(keptOutboxes("me", { storage, now: t0 + 1000 }).get(pk(2)), [])
  await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: [], storage, now: t0 + OUTBOX_NONE_KEEP_MS - 1, fetch })
  await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: [], storage, now: t0 + OUTBOX_NONE_KEEP_MS, fetch })
  assert.deepEqual(asked, [[pk(1), pk(2)], [pk(2)]], "pk(2) asked again once the hour is up; pk(1)'s list kept")
  assert.deepEqual(keptOutboxes("me", { storage, now: t0 + OUTBOX_NONE_KEEP_MS }).get(pk(1)), ["wss://out-1.example.com"])
  // A store written before #2773's fix (an empty list in `lists`) reads as none since its date.
  storage.setItem("nv-follow-outboxes:old", JSON.stringify({ at: t0, lists: { [pk(3)]: [] } }))
  assert.deepEqual(keptOutboxes("old", { storage, now: t0 + 1 }).get(pk(3)), [])
  assert.equal(keptOutboxes("old", { storage, now: t0 + OUTBOX_NONE_KEEP_MS }).has(pk(3)), false)
})

test("followOutboxes hears only the follows in an ask that brought back a list (#2773)", async () => {
  const list = author => ({ kind: 10002, pubkey: author, created_at: 1, tags: [["r", "wss://w.example.com", "write"]] })
  const follows = Array.from({ length: 250 }, (_, i) => pk(i))
  const query = async (_r, f) => f.authors.includes(pk(0)) ? [list(pk(0))] : [] // the second chunk of 50 failed
  const heard = new Set()
  await followOutboxes({ vault: null, follows, relays: [], heard, query })
  assert.equal(heard.size, 200)
  assert.ok(heard.has(pk(199)) && !heard.has(pk(200)))
})

test("the shared plan is worked out again for a different follow set of the same size and ends, and each hour (#2773)", async () => {
  forgetSharedPlan()
  let runs = 0
  const fetch = async () => { runs++; return new Map() }
  const t0 = 1_000_000_000_000, storage = memStorage()
  const base = { me: "me", relays: [], storage, fetch }
  await sharedFollowingPlan({ ...base, follows: [pk(1), pk(2), pk(9)], now: t0 })
  await sharedFollowingPlan({ ...base, follows: [pk(1), pk(2), pk(9)], now: t0 + 1 })
  assert.equal(runs, 1)
  await sharedFollowingPlan({ ...base, follows: [pk(1), pk(3), pk(9)], now: t0 + 2 })
  assert.equal(runs, 2, "a follow swapped in the middle plans again")
  await sharedFollowingPlan({ ...base, follows: [pk(1), pk(3), pk(9)], now: t0 + 2 + OUTBOX_NONE_KEEP_MS })
  assert.equal(runs, 3, "a tab left open plans again")
  forgetSharedPlan()
})

test("a stranger's 10002 doesn't make the follows of an ask 'heard' (#2773)", async () => {
  const heard = new Set()
  const query = async () => [{ kind: 10002, pubkey: "f".repeat(64), created_at: 1, tags: [] }]
  await followOutboxes({ vault: null, follows: [pk(1), pk(2)], relays: [], heard, query })
  assert.equal(heard.size, 0)
})

test("a relay sending full pages of nothing asked for is paged once, not to FEED_MAX_PAGES (#2773)", async () => {
  let pages = 0
  const query = async ([url], filter) => {
    if (url !== "wss://out.example.com") return []
    pages++
    return Array.from({ length: filter.limit }, (_, i) => ({ id: `${pages}-${i}`.padStart(64, "0"), pubkey: "f".repeat(64), kind: 1, created_at: Math.floor(Date.now() / 1000) - pages * 600 - i, tags: [], content: "", sig: "" }))
  }
  const vault = { feed: { query: async () => [], event: async () => ({ ok: true, message: "" }) } }
  await syncFeed(vault, [pk(1), pk(2)], ["wss://mine.example.com"], { query, reach: async () => {}, outboxes: new Map([["wss://out.example.com", [pk(2)]]]) })
  assert.equal(pages, 1)
})
