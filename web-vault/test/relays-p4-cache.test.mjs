// Settings › Relays re-read its three lists and re-probed every relay on each open (Relays web P4, bug+perf board
// 12-05). Both are now kept 5 minutes across opens (net/relays-open-cache.js): a second open within them asks no
// relay; a relay added by hand is probed at once; Check now and Save replace what is kept.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import { cachedList, keepList, cachedProbe, forgetProbe, clearRelaysCache, RELAYS_CACHE_MS } from "../src/net/relays-open-cache.js"

const src = f => fs.readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const ctx = pk => ({ session: { pubkey: pk } })

/** One open of the page: its three list reads and a probe of each relay drawn. -> what reached the network */
function opener() {
  const net = { lists: 0, probes: [] }
  let t = 1_000_000
  const now = () => t
  const load = async (_c, kind) => { net.lists++; return { event: { kind, id: `${kind}-${net.lists}` }, checked: true } }
  const probe = async url => { net.probes.push(url); return { ms: 100 } }
  const open = async (urls, who = "a") => {
    for (const kind of [10002, 10050, 10006]) await cachedList(ctx(who), kind, {}, { load, now })
    await Promise.all(urls.map(u => cachedProbe(u, { probe, now })))
  }
  return { net, open, later: ms => { t += ms }, now, load, probe }
}

test("a second open within 5 minutes reads no list and probes no relay; after 5 minutes it asks again", async () => {
  clearRelaysCache()
  const o = opener(), urls = ["wss://a.example", "wss://b.example", "wss://c.example"]
  await o.open(urls)
  assert.deepEqual([o.net.lists, o.net.probes.length], [3, 3], "first open")
  o.later(RELAYS_CACHE_MS - 1000)
  await o.open(urls)
  assert.deepEqual([o.net.lists, o.net.probes.length], [3, 3], "second open within 5 min: 0 reads, 0 probes")
  o.later(2000)
  await o.open(urls)
  assert.deepEqual([o.net.lists, o.net.probes.length], [6, 6], "after 5 min")
})

test("a relay added by hand is probed at once; Check now asks again; another account reads its own lists", async () => {
  clearRelaysCache()
  const o = opener()
  await o.open(["wss://a.example"])
  await cachedProbe("wss://new.example", { probe: o.probe, now: o.now })
  assert.deepEqual(o.net.probes, ["wss://a.example", "wss://new.example"])
  forgetProbe("wss://a.example")
  await cachedProbe("wss://a.example", { probe: o.probe, now: o.now })
  assert.equal(o.net.probes.length, 3)
  await o.open([], "b")
  assert.equal(o.net.lists, 6)
})

test("an unchecked read isn't kept; a saved list is what the next open draws", async () => {
  clearRelaysCache()
  let reads = 0
  const unchecked = async () => { reads++; return { event: undefined, checked: false } }
  await cachedList(ctx("a"), 10002, {}, { load: unchecked })
  await cachedList(ctx("a"), 10002, {}, { load: unchecked })
  assert.equal(reads, 2)
  const saved = { kind: 10002, id: "saved" }
  keepList(ctx("a"), 10002, saved)
  assert.equal((await cachedList(ctx("a"), 10002, {}, { load: unchecked })).event, saved)
  assert.equal(reads, 2)
})

test("the Relays page and its lists read and probe through the cache", () => {
  const page = src("screens/RelaysPage.jsx"), list = src("screens/RelayUrlList.jsx")
  assert.match(page, /cachedList\(ctx, 10002, \{ on: early \}\)/)
  assert.match(list, /cachedList\(ctx, kind, \{ on: /)
  assert.ok(!/\blatestList\(|\bprobeRelay\(/.test(page + list), "no uncached read or probe left")
  assert.match(page, /forgetProbe\(url\)\n    cachedProbe\(url\)/, "Check now asks again")
  assert.match(page, /keepList\(ctx, 10002, event\)/)
  assert.match(list, /keepList\(ctx, kind, event\)/)
})
