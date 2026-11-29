// W-O1 (outbox model): the Following feed also reads each follow's own write relays, chosen greedily as the apps and
// the engine choose them (FeedOutboxPlan / feedOutboxPlan). Stubbed relays and storage: nothing is reached.
import test from "node:test"
import assert from "node:assert/strict"
import { syncFeed } from "../src/net/sync.js"
import { watchFollowing } from "../src/net/feed-live.js"
import {
  OUTBOX_EXTRA_RELAYS, OUTBOX_LISTS_KEEP_MS, followingPlan, keepOutboxes, keptOutboxes, outboxKey, outboxPlan, planFor,
} from "../src/net/feed-outbox-plan.js"

const pk = n => String(n).padStart(64, "0")
const memStorage = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), m } }

test("a relay key: public wss by hostname only, one spelling, dead hosts out", () => {
  assert.equal(outboxKey("wss://Relay.Example.com/"), "wss://relay.example.com")
  assert.equal(outboxKey("wss://relay.example.com:444/inbox/"), "wss://relay.example.com:444/inbox")
  for (const bad of ["ws://relay.example.com", "wss://127.0.0.1", "wss://127.1", "wss://0x7f.1", "wss://[::1]", "wss://10.0.0.2:4848",
    "wss://localhost", "wss://box.local", "wss://abc.onion", "wss://dotless", "wss://nos.lol", "nonsense", null])
    assert.equal(outboxKey(bad), null, String(bad))
})

test("the plan: follows your relays reach add nothing; the rest covered greedily, each under its first pick", () => {
  const w = new Map([
    [pk(1), ["wss://mine.example.com", "wss://big.example.com"]], // reached by yours
    [pk(2), ["wss://big.example.com"]], [pk(3), ["wss://BIG.example.com/", "wss://small.example.com"]], [pk(4), ["wss://big.example.com"]],
    [pk(5), ["wss://small.example.com"]], [pk(6), ["ws://127.0.0.1:4869"]], // nothing usable: yours alone
  ])
  const plan = outboxPlan([pk(1), pk(2), pk(3), pk(4), pk(5), pk(6), pk(7)], w, ["wss://mine.example.com/"])
  assert.deepEqual([...plan], [["wss://big.example.com", [pk(2), pk(3), pk(4)]], ["wss://small.example.com", [pk(5)]]])
})

test("at most 8 extra relays; ties go by address", () => {
  const w = new Map(Array.from({ length: 20 }, (_, i) => [pk(i), [`wss://r${String(i).padStart(2, "0")}.example.com`]]))
  const plan = outboxPlan([...w.keys()], w, [])
  assert.equal(plan.size, OUTBOX_EXTRA_RELAYS)
  assert.deepEqual([...plan.keys()].slice(0, 2), ["wss://r00.example.com", "wss://r01.example.com"])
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
