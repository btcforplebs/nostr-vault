// Followers past 500 and the first visit's download (bug-day V-W1 + V-W1b, Vault tab review 11-27): a whole ask pages
// back with `until` so a relay's 1,200 lists all come in, and whole asks go to one relay at a time, so a relay holding
// the same lists as the one before it is asked one small page, not its 500 newest again (~9 MB each).
import test from "node:test"
import assert from "node:assert/strict"
import { fetchFollowerLists, FULL_LISTS_LIMIT, LIST_PROBE, MAX_LIST_PAGES } from "../src/net/vault-lists.js"

const ME = "a".repeat(64)
const now = Math.floor(Date.now() / 1000)
const hex = i => i.toString(16).padStart(64, "0")
/** `n` lists naming ME, one author each, one a minute apart, ids and authors from `from`. */
const lists = (n, from = 0) => Array.from({ length: n }, (_, k) => ({ id: hex(from + k + 1), pubkey: hex(0x100000 + from + k), kind: 3, created_at: now - 60 * (from + k), tags: [["p", ME]], content: "" }))
const mem = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

/** Fake relays answering a REQ as a relay does: newest first, `until`/`since` inclusive, `limit`. Records each ask. */
function relays(stores) {
  const asked = [], open = { now: 0, most: 0 }
  const query = async ([url], f) => {
    open.now++; open.most = Math.max(open.most, open.now)
    asked.push({ url, ...f })
    await new Promise(r => setTimeout(r, 1))
    open.now--
    return stores[url].filter(e => (!f.until || e.created_at <= f.until) && (!f.since || e.created_at >= f.since))
      .sort((a, b) => b.created_at - a.created_at).slice(0, f.limit)
  }
  return { asked, open, query }
}

test("a relay holding 1,200 lists gives all 1,200: the whole ask pages back with until (V-W1b)", async () => {
  const r = relays({ "wss://a": lists(1200) })
  const got = new Set()
  await fetchFollowerLists(ME, ["wss://a"], { storage: mem(), query: r.query, on: l => l.forEach(x => got.add(x.pubkey)) })
  assert.equal(got.size, 1200)
  assert.deepEqual(r.asked.map(a => a.limit), [FULL_LISTS_LIMIT, FULL_LISTS_LIMIT, FULL_LISTS_LIMIT])
  assert.equal(r.asked[0].until, undefined)
  assert.ok(r.asked[1].until && r.asked[2].until < r.asked[1].until, "each page starts at the oldest of the one before")
})

test("five relays holding the same lists: the first is read whole, the rest one small page each (V-W1)", async () => {
  const same = lists(1200)
  const urls = ["wss://a", "wss://b", "wss://c", "wss://d", "wss://e"]
  const r = relays(Object.fromEntries(urls.map(u => [u, same])))
  const got = new Set()
  await fetchFollowerLists(ME, urls, { storage: mem(), query: r.query, on: l => l.forEach(x => got.add(x.pubkey)) })
  assert.equal(got.size, 1200)
  // 1,200 once, the 2 lists on the page cursors read again, and a probe page from each of the other 4
  const sent = r.asked.reduce((n, a) => n + Math.min(a.limit, same.filter(e => !a.until || e.created_at <= a.until).length), 0)
  assert.ok(sent <= 1200 + 2 + 4 * LIST_PROBE, `${sent} lists downloaded (master: 2,500)`)
  for (const u of urls.slice(1)) assert.deepEqual(r.asked.filter(a => a.url === u).map(a => a.limit), [LIST_PROBE], u)
  assert.equal(r.open.most, 1, "whole asks go one relay at a time")
})

test("a later relay that still brings new followers is read to its end", async () => {
  const r = relays({ "wss://a": lists(300), "wss://b": lists(900, 300) })
  const got = new Set()
  await fetchFollowerLists(ME, ["wss://a", "wss://b"], { storage: mem(), query: r.query, on: l => l.forEach(x => got.add(x.pubkey)) })
  assert.equal(got.size, 1200)
  assert.deepEqual(r.asked.filter(a => a.url === "wss://b").map(a => a.limit), [LIST_PROBE, FULL_LISTS_LIMIT, FULL_LISTS_LIMIT])
})

test("a relay that keeps sending the same page, or more than MAX_LIST_PAGES pages, stops", async () => {
  const stuck = lists(FULL_LISTS_LIMIT).map(e => ({ ...e, created_at: now - 5 })) // a full page, all one second
  const r = relays({ "wss://a": stuck })
  await fetchFollowerLists(ME, ["wss://a"], { storage: mem(), query: r.query })
  assert.equal(r.asked.length, 2, "the second page brought nothing new")
  const big = relays({ "wss://a": lists(FULL_LISTS_LIMIT * (MAX_LIST_PAGES + 2)) })
  await fetchFollowerLists(ME, ["wss://a"], { storage: mem(), query: big.query })
  assert.equal(big.asked.length, MAX_LIST_PAGES)
})
