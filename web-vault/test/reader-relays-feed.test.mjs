// The Relays feed in the desktop layout's Reader (twin of the phone layout's, #3304): read from exactly the picked
// relays, web-of-trust gated, and a post from it sent only to them.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { relaysState, relaysPage, relaysIntents, onFeedRoute, composeRelaysFor, RELAYS_PAGE, RELAYS_TOPIC } from "../src/napplet/reader-relays.js"
import { fetchStrangerFeed } from "../src/net/feeds.js"
import { composeHrefFor, composeRelays, saveRelaysFeed, MAX_RELAYS } from "../src/net/relays-feed.js"
import { READER_DTAG } from "../src/napplet/first-party-list.js"

const hex = c => c.repeat(64)
const ME = hex("a"), ANN = hex("b"), STRANGER = hex("c"), BLOCKED = hex("d")
const A = "wss://relay.one.example", B = "wss://relay.two.example/inbox"
const note = (id, pubkey, at, extra = {}) => ({ id: hex(id), pubkey, kind: 1, created_at: at, tags: [], content: "hi", sig: "s", ...extra })
const web = new Set([ME, ANN, BLOCKED])

test("the picked set as the Reader names it", () => {
  assert.deepEqual(relaysState([]), { relays: [], label: "", max: MAX_RELAYS })
  assert.deepEqual(relaysState([A]), { relays: [{ url: A, name: "relay.one.example" }], label: "relay.one.example", max: MAX_RELAYS })
  const two = relaysState([A, B, A, "junk", "https://not-a-relay.example"])
  assert.deepEqual(two.relays.map(r => r.name), ["relay.one.example", "relay.two.example/inbox"]); assert.equal(two.label, "2 relays")
  assert.equal(relaysState(Array.from({ length: 30 }, (_, i) => `wss://r${i}.example`)).relays.length, MAX_RELAYS)
})

test("a page asks exactly the picked relays, through the classic feed's own gate", async () => {
  const asked = []
  const query = async (relays, filter) => { asked.push({ relays, filter }); return [note("1", ANN, 30), note("2", STRANGER, 20), note("3", BLOCKED, 10), note("1", ANN, 30)] }
  const fetch = (choice, relays, opts) => fetchStrangerFeed(choice, relays, { ...opts, query })
  const got = await relaysPage({ selected: [A, B], until: 99, trust: async () => web, blocked: () => new Set([BLOCKED]), fetch })
  assert.equal(got.why, "")
  assert.deepEqual(got.events.map(e => e.pubkey), [ANN], "a stranger's note and a blocked person's stay out; once each")
  assert.ok(asked.length >= 1)
  for (const a of asked) { assert.deepEqual(a.relays, [A, B], "no read relays, no defaults, no fallback"); assert.equal(a.filter.until, 99); assert.equal(a.filter.limit, RELAYS_PAGE) }
})

test("nothing picked, or no web yet: no relay is asked at all", async () => {
  let calls = 0
  const fetch = async () => { calls++; return [note("1", ANN, 1)] }
  assert.deepEqual(await relaysPage({ selected: [], trust: async () => web, blocked: () => new Set(), fetch }), { events: [], why: "none-picked" })
  assert.deepEqual(await relaysPage({ selected: ["junk"], trust: async () => web, blocked: () => new Set(), fetch }), { events: [], why: "none-picked" })
  assert.deepEqual(await relaysPage({ selected: [A], trust: async () => new Set(), blocked: () => new Set(), fetch }), { events: [], why: "no-web" })
  assert.deepEqual(await relaysPage({ selected: [A], trust: async () => { throw new Error("x") }, blocked: () => new Set(), fetch }), { events: [], why: "no-web" })
  assert.equal(calls, 0)
  // A bad `until` from the napplet is dropped, not passed on.
  let opts = null
  await relaysPage({ selected: [A], until: "1; drop", trust: async () => web, blocked: () => new Set(), fetch: async (c, r, o) => { opts = o; return [] } })
  assert.equal("until" in opts, false)
})

function fakeBus() {
  const regs = new Map()
  return { register: r => { regs.set(r.actions[0], r); return () => regs.delete(r.actions[0]) }, call: (action, p, from = { dTag: READER_DTAG }) => regs.get(action).deliver(p, from), size: () => regs.size }
}

test("the intents are the Reader's only; pick opens the shell's picker, shown is told to the shell", async () => {
  const bus = fakeBus(), log = []
  const off = relaysIntents({ bus, selected: () => [A], trust: async () => web, blocked: () => new Set(), fetch: async () => [note("1", ANN, 5)], openPicker: () => log.push("pick"), setShown: on => log.push(on) })
  for (const a of ["state", "page", "pick", "shown"]) assert.deepEqual(await bus.call(a, {}, { dTag: "nv-media" }), { ok: false, error: "the Reader's only" })
  assert.deepEqual(log, [])
  assert.equal((await bus.call("state", {})).data.label, "relay.one.example")
  assert.equal((await bus.call("page", {})).data.events.length, 1)
  await bus.call("pick", {}); await bus.call("shown", { on: true }); await bus.call("shown", { on: "yes" }); await bus.call("shown", undefined)
  assert.deepEqual(log, ["pick", true, false, false])
  off(); assert.equal(bus.size(), 0)
  assert.equal(RELAYS_TOPIC, "nv.relays.changed")
})

test("a new post goes only to the picked relays while the Reader shows the Relays feed on the Feed page", () => {
  for (const h of ["", "#/", "#/feed", "#feed", "#/feed?note=" + hex("1")]) assert.equal(onFeedRoute(h), true, h)
  for (const h of ["#/vault/activity", "#/messages", "#/profile", "#/compose", "#/feedback", "#/wot"]) assert.equal(onFeedRoute(h), false, h)
  assert.deepEqual(composeRelaysFor({ shown: true, hash: "#/feed", selected: [A, B] }), [A, B])
  assert.equal(composeRelaysFor({ shown: false, hash: "#/feed", selected: [A] }), null)
  assert.equal(composeRelaysFor({ shown: true, hash: "#/messages", selected: [A] }), null, "the Reader is hidden behind another page")
  assert.equal(composeRelaysFor({ shown: true, hash: "#/feed", selected: [] }), null)
  // The address Compose is opened with carries them, and Compose reads them back (net/publish-only.js sends).
  // Compose only sends to the ones this account picked (the same stored set the Reader reads, ReaderPane.jsx).
  const m = new Map(), store = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) }
  saveRelaysFeed(ME, { selected: [A, B] }, store)
  assert.deepEqual(composeRelays(composeHrefFor("note", composeRelaysFor({ shown: true, hash: "#/feed", selected: [A, B] })), ME, store), [A, B])
  assert.equal(composeHrefFor("note", composeRelaysFor({ shown: false, hash: "#/feed", selected: [A] })), "#/compose")
})

test("the wiring: Reader, shell pane, and every desktop way into Compose", () => {
  const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
  const html = read("napplets/reader/index.html")
  assert.match(html, /\["media", "Media"\], \["relays", "Relays"\], \["articles", "Articles"\]/, "where the phone layout has it: after Media")
  assert.match(html, /if \(mode === "relays"\) \{ const got = await rask\("page", until \? \{ until \} : \{\}\)/, "its pages come from the shell, not the outbox")
  assert.match(html, /rask\("shown", \{ on: ron \}\)/)
  assert.match(html, /n\.inc\?\.on\?\.\("nv\.relays\.changed", \(\) => \{ feeds\.delete\("relays"\)/)
  const pane = read("src/napplet/ReaderPane.jsx")
  assert.match(pane, /relaysIntents\(\{\s*bus, fetch: fetchStrangerFeed, selected: \(\) => loadRelaysFeed\(liveCtx\.session\.pubkey\)\.selected,/)
  assert.match(pane, /trust: \(\) => globalTrust\(liveCtx\.session\.pubkey, /)
  assert.match(pane, /location\.hash = composeHrefFor\("note", composeRelaysNow\(\)\)/, "the Reader's own Post")
  assert.match(pane, /removeEventListener\("hashchange", syncRelays\); setComposeRelays\(null\)/)
  assert.match(read("src/desktop/Sidebar.jsx"), /const composeHref = composeHrefFor\("note", useComposeRelays\(\)\)/)
  assert.match(read("src/desktop/Sidebar.jsx"), /class="side-row side-post" href=\{composeHref\}/)
  assert.match(read("src/desktop/DesktopShell.jsx"), /case "compose": if \(s\.ctx\.signer\?\.readOnly\) return false; location\.hash = composeHrefFor\("note", composeRelaysNow\(\)\)/)
})
