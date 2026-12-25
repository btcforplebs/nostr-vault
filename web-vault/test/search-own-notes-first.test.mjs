// The WoT search on an account that posts a lot (search audit 2026-12-25, findings 1, 8 and 13): your own notes are
// left out before the list is cut, they are offered as "N in your Vault", a relay's reason reads as words, a search
// with nothing yet says so after two seconds, and people found by their bio alone come after the notes.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
import { startSearch, shapeResults, forgetAnswers, HAVEN_NOTE_LIMIT, MAX_NOTES, QUIET_MS } from "../src/net/search.js"
import { namedBy } from "../src/net/people-rank.js"
import { inYourVault, openVaultSearch, takeVaultSearch, vaultSearchWaiting } from "../src/net/vault-search-open.js"

const ME = "a".repeat(64), OTHER = "b".repeat(64), FRIEND = "c".repeat(64)
let seq = 0
const note = (pubkey, created_at, content = "the garden") => ({ id: (++seq).toString(16).padStart(64, "0"), kind: 1, pubkey, created_at, content, tags: [] })
const tick = () => new Promise(r => setTimeout(r, 0))

/** A store that answers search filters as Haven does: newest first, `until` inclusive, cut to the limit. */
const store = evs => ({ asked: [], async query(fs) {
  return [fs].flat().flatMap(f => {
    this.asked.push(f)
    return evs.filter(e => f.kinds.includes(e.kind) && (!f.authors || f.authors.includes(e.pubkey)) && (f.until == null || e.created_at <= f.until))
      .sort((a, b) => b.created_at - a.created_at).slice(0, f.limit)
  })
} })
function rig({ feed = [], outbox = [], own = [ME], relays = [] } = {}) {
  forgetAnswers()
  const updates = [], timers = new Map(), reqs = []
  let n = 0
  const vault = { feed: store(feed), outbox: store(outbox) }
  startSearch("garden", { vault, me: ME, own, relays, online: true, onUpdate: u => updates.push(u),
    subscribe: (urls, filter, params) => { reqs.push({ filter, params }); return { close() {} } },
    setTimer: (fn, ms) => { timers.set(++n, { fn, ms }); return n }, clearTimer: id => timers.delete(id) })
  const fire = ms => { for (const [id, t] of [...timers]) if (t.ms === ms) { timers.delete(id); t.fn() } }
  return { vault, updates, reqs, fire, timers, last: () => updates.at(-1) }
}

test("hundreds of newer matching posts of your own never push other people's notes out", async () => {
  const mine = Array.from({ length: 700 }, (_, i) => note(ME, 100_000 - i)), theirs = Array.from({ length: 40 }, (_, i) => note(FRIEND, 5000 - i))
  const r = rig({ feed: [...mine, ...theirs], outbox: mine })
  await tick(); await tick()
  assert.equal(r.last().finished, true)
  assert.equal(r.last().notes.length, 40, "all of them, though the feed store's first pages are all yours")
  assert.ok(r.last().notes.every(n => n.pubkey === FRIEND))
  assert.equal(r.last().sources[0].count, 40, "the chip counts what is shown")
})

test("a page with few of your own is not read on, and the reading on stops", async () => {
  const theirs = Array.from({ length: 2000 }, (_, i) => note(FRIEND, 9000 - i))
  const r = rig({ feed: theirs })
  await tick(); await tick()
  assert.equal(r.vault.feed.asked.filter(f => f.kinds[0] === 1).length, 1)
  assert.equal(r.last().notes.length, MAX_NOTES)
  const all = rig({ feed: Array.from({ length: HAVEN_NOTE_LIMIT * 10 }, (_, i) => note(ME, 90_000 - i)) })
  await tick(); await tick()
  assert.equal(all.vault.feed.asked.filter(f => f.kinds[0] === 1).length, 4)
})

test("only your own notes match: they are counted for the Vault, not as hits; your other account's are neither", async () => {
  const mine = [note(ME, 10), note(ME, 11), note(ME, 12, "nothing alike")]
  const r = rig({ feed: [...mine, note(OTHER, 13)], outbox: mine, own: [ME, OTHER], relays: ["wss://a.example"] })
  await tick(); await tick()
  r.reqs[0].params.onevent(note(ME, 14)) // on a relay only: the Vault's search wouldn't find it
  r.fire(100)
  assert.deepEqual(r.last().notes, [])
  assert.deepEqual(r.last().mine, { count: 2, more: false })
  assert.equal(r.last().sources[0].count, 0)
  assert.equal(inYourVault(r.last().mine), "2 in your Vault")
  assert.equal(inYourVault({ count: 100, more: true }), "100+ in your Vault")
})

test("a relay's reason is { url, reason } in this nostr-tools: an empty answer is 0 found, a failure says why in words", async () => {
  const r = rig({ relays: ["wss://a.example", "wss://b.example"] })
  await tick()
  const [a1, a0, b1, b0] = r.reqs
  for (const q of [a1, a0]) q.params.onclose([{ url: "wss://a.example", reason: "closed automatically on eose" }])
  for (const q of [b1, b0]) q.params.onclose([{ url: "wss://b.example", reason: "relay connection failed" }])
  const [, a, b] = r.last().sources
  assert.deepEqual([a.state, a.count], ["found", 0])
  assert.deepEqual([b.state, b.reason], ["failed", "can't connect"])
})

test("two seconds with nothing found is said, and only then", async () => {
  const r = rig({ relays: ["wss://a.example"] })
  await tick()
  assert.equal(r.last().slow, false)
  assert.equal(QUIET_MS, 2000)
  r.fire(QUIET_MS)
  assert.deepEqual([r.last().slow, r.last().finished], [true, false])
  for (const q of r.reqs) q.params.onclose([])
  assert.equal(r.last().finished, true)
  const done = rig()
  await tick(); await tick()
  assert.equal(done.last().finished, true)
  assert.equal([...done.timers.values()].some(t => t.ms === QUIET_MS), false, "no late notice after the search is over")
})

const people = new Map([[FRIEND, { name: "Rosa", about: "I keep a garden" }], [OTHER, { name: "Garden Club" }]])
test("people whose name matches come first; a bio alone goes to its own list, inside your web and out", () => {
  const profileOf = pk => people.get(pk), NOBODY = "d".repeat(64)
  const inside = shapeResults({ people: [FRIEND, OTHER, NOBODY], notes: [] }, "garden", { me: ME, follows: [FRIEND, OTHER, NOBODY], profileOf })
  assert.deepEqual([...inside.people].sort(), [OTHER, NOBODY], "someone whose profile isn't here yet stays with the names")
  assert.deepEqual(inside.bioPeople, [FRIEND])
  const out = shapeResults({ people: [FRIEND, OTHER], notes: [] }, "garden", { me: ME, follows: [], profileOf })
  assert.deepEqual([out.people, out.outsidePeople, out.outsideBioPeople], [[], [OTHER], [FRIEND]])
  const pasted = shapeResults({ people: [FRIEND], notes: [] }, "npub1x", { me: ME, follows: [], profileOf, fold: false })
  assert.deepEqual(pasted.people, [FRIEND], "a pasted npub names one person on purpose")
})
test("a name counts in any word order, without accents, and by name@site", () => {
  const alma = { name: "alma", display_name: "Alma Brookë", nip05: "brook@site.example", about: "tea" }
  for (const q of ["Alma", "brook alma", "brooke", "brook@site"]) assert.equal(namedBy(q)(alma), true, q)
  for (const q of ["tea", "alma tea"]) assert.equal(namedBy(q)(alma), false, q)
})

test("the words go to the Vault's search once, and never into the address", () => {
  const went = []
  let told = 0
  openVaultSearch("  garden ", { go: h => went.push(h), tell: () => told++ })
  assert.deepEqual([went, told, vaultSearchWaiting()], [["#/vault"], 1, true])
  assert.deepEqual([takeVaultSearch(), takeVaultSearch(), vaultSearchWaiting()], ["garden", "", false])
  openVaultSearch("  ", { go: h => went.push(h), tell: () => told++ })
  assert.equal(went.length, 1)
})

// The page itself: what is drawn, in which order.
const { SearchResults } = await import("../src/screens/SearchResults.jsx")
const flat = v => (v == null || typeof v === "boolean" ? [] : Array.isArray(v) ? v.flatMap(flat) : typeof v === "object" ? [v, ...flat(v.props?.children)] : [String(v)])
const EMPTY = { people: [], bioPeople: [], notes: [], outsidePeople: [], outsideBioPeople: [], outsideNotes: [], hashtags: [], links: [] }
const draw = p => flat(SearchResults({ text: "garden", sources: [], setFilter() {}, setTab() {}, tab: "all", finished: false, slow: false, mine: { count: 0 }, found: null, shown: { ...EMPTY }, ...p }))
const words = p => draw(p).filter(x => typeof x === "string").join("|")
test("the page: names, then notes, then bios; what it says while nothing is found", () => {
  const order = words({ shown: { ...EMPTY, people: [OTHER], bioPeople: [FRIEND], notes: [note(FRIEND, 1)] }, finished: true })
  assert.match(order, /Users.*Notes.*In their bio/)
  assert.doesNotMatch(words({}), /found/i)
  assert.match(words({ slow: true }), /Nothing found so far/)
  assert.match(words({ finished: true, slow: true }), /No results found/)
  assert.doesNotMatch(words({ finished: true, slow: true }), /so far/)
  assert.match(words({ mine: { count: 3, more: false } }), /3 in your Vault/)
  assert.doesNotMatch(words({ mine: { count: 3, more: false }, shown: { ...EMPTY, notes: [note(FRIEND, 1)] } }), /in your Vault/)
})
