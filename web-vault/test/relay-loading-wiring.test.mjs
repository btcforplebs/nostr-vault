// Lane W-L wiring: the screens' list lookups go through the one relay directory, and lists heard by one screen serve
// the next (no second ask). Fake relays only.
import test from "node:test"
import assert from "node:assert/strict"
import { RelayDirectory, relayDirectory } from "../src/net/relay-directory.js"
import { dmRelaysFor } from "../src/net/dms.js"
import { relayListsFor, forgetInboxLists } from "../src/net/inbox-targets.js"
import { followingPlan } from "../src/net/feed-outbox-plan.js"
import { pool } from "../src/net/pool.js"

const pk = n => String(n).padStart(64, "0")
const list = (author, tags, created_at = 5) => ({ id: `id-${author}-${created_at}`, kind: 10002, pubkey: author, created_at, tags })
const dm = (author, urls) => ({ id: `dm-${author}`, kind: 10050, pubkey: author, created_at: 5, tags: urls.map(u => ["relay", u]) })

test("one ask for the Following plan serves the inbox lookup and someone else's DM relays", async t => {
  forgetInboxLists()
  const asked = []
  t.mock.method(pool, "querySync", async (relays, f) => {
    asked.push(f)
    return f.authors.flatMap(a => [list(a, [["r", `wss://w-${a.slice(-1)}.example.com`, "write"], ["r", `wss://r-${a.slice(-1)}.example.com`, "read"]]), dm(a, [`wss://dm-${a.slice(-1)}.example.com`])])
  })
  const plan = await followingPlan({ me: "me", follows: [pk(1), pk(2)], relays: ["wss://mine.example.com"], directory: relayDirectory, storage: null, avoid: new Set(), publicFallback: false })
  assert.deepEqual([...plan.keys()].sort(), ["wss://w-1.example.com", "wss://w-2.example.com"])
  assert.equal(asked.length, 1)
  assert.deepEqual(asked[0].kinds, [10002, 10050])
  const inbox = await relayListsFor([pk(1)])
  assert.deepEqual(inbox.get(pk(1)).inbox, ["wss://r-1.example.com"])
  const dms = await dmRelaysFor(pk(2), ["wss://mine.example.com"])
  assert.deepEqual([...dms], ["wss://dm-2.example.com"])
  assert.equal(asked.length, 1, "nobody was asked twice")
  relayDirectory.clear()
})

test("someone else's DM relays: 10050, else 10002 read, else the fallback (not kept as an answer)", async () => {
  const answers = { [pk(1)]: [list(pk(1), [["r", "wss://r.example.com", "read"]])], [pk(2)]: [] }
  const directory = new RelayDirectory({ query: async (_r, f) => f.authors.flatMap(a => answers[a] ?? []), storage: null })
  assert.deepEqual([...await dmRelaysFor(pk(1), [], { directory })], ["wss://r.example.com"])
  const none = await dmRelaysFor(pk(2), [], { directory, fallback: ["wss://f.example.com"] })
  assert.deepEqual([...none], ["wss://f.example.com"])
  assert.equal(none.unanswered, true, "an ask that brought nothing back isn't taken for 'no list'")
})
