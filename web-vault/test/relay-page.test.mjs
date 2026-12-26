// A group relay's page: which services and feeds it lists (only what answered yes), the groups it shows, how it asks
// (no cookies, no redirects, no sign-in), what is kept for a day, and "Open" on a feed. The rules are the iPhone's
// (MediaLogicTests RelayPageTests).
import test from "node:test"
import assert from "node:assert/strict"
import {
  confirmedFeed, feedAddress, feedCandidates, groupBook, groupRelays, joinedLine, lastFilters, listedServices, menuLinks, otherGroups, ownGroup, readersOf, relayHttp, relayInfo, relayPageHash,
} from "../src/net/relay-page.js"
import { askInfo, askServices, mayAsk, openSocket } from "../src/net/relay-page-checks.js"
import { keepAnswer, keepInfo, keptAnswer, keptInfo, KEPT_MS, MAX_KEPT } from "../src/net/relay-page-store.js"
import { readRelayPage } from "../src/net/relay-page-reader.js"
import { endFeedVisit, feedVisit, openFeedVisit, takeFreshVisit } from "../src/net/relay-feed-visit.js"
import { loadRelaysFeed, saveRelaysFeed } from "../src/net/relays-feed.js"
import { placeOfKey } from "../src/net/group-page.js"
import { deskRedirect, parseHash, phoneRedirect } from "../src/desktop/routes.js"

const KEY = "a".repeat(64), OTHER = "b".repeat(64), R = "wss://relay.example.com"
const memory = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const DOC = { name: "Trailhead", description: "Hikers", icon: "https://relay.example.com/i.png", self: KEY, pubkey: OTHER, supported_nips: [1, 29, 50, 63], supported_grasps: ["GRASP-01"], software: "https://github.com/fiatjaf/pyramid" }
const FRONT = `<nav class="x"><a class="a" href="/paywall/">paywall</a><a href="/linkpreview/">previews</a>
  <a href='/lux/'><b>lux</b>&nbsp;(popular)</a><a href="/inbox">inbox</a><a href="/wot/">wot</a><a href="https://evil.example/moderated">moderated</a></nav><a href="/favorites">favorites</a>`

test("the address: a group's with no group in it, on a phone and beside Messages", () => {
  const phone = relayPageHash(R)
  assert.deepEqual(placeOfKey(`${R}'`), { ref: { relay: R, id: "" }, about: false })
  const desk = deskRedirect(phone)
  assert.equal(parseHash(desk).params.get("group"), `${R}'`)
  assert.equal(phoneRedirect(desk), phone)
})

test("the info page: self signs before pubkey, and only a public https picture counts", () => {
  const info = relayInfo(DOC)
  assert.deepEqual([info.name, info.key, info.self, info.hostsCode, info.isPyramid], ["Trailhead", KEY, KEY, true, true])
  assert.equal(relayInfo({ pubkey: OTHER }).key, OTHER)
  assert.deepEqual(["http://x.com/a", "https://192.168.1.4/a", "https://npub1x.fips/a", "javascript:1"].map(icon => relayInfo({ icon }).icon), ["", "", "", ""])
  assert.deepEqual([null, [], "x"].map(relayInfo), [null, null, null])
  assert.deepEqual([relayHttp(R), relayHttp(`${R}/inbox`), relayHttp("ws://relay.example.com")], ["https://relay.example.com", null, null])
})

test("the menu gives paid posts, link previews and the feeds' paths; nothing outside <nav>", () => {
  const menu = menuLinks(FRONT)
  assert.deepEqual(menu.map(l => l.path), ["/paywall", "/linkpreview", "/lux", "/inbox", "/wot"])
  assert.deepEqual(listedServices(relayInfo(DOC), menu), ["code", "search", "paidPosts", "linkPreviews"])
  assert.deepEqual(listedServices(relayInfo({ ...DOC, supported_nips: [1], supported_grasps: [] }), []), [])
  assert.deepEqual(feedCandidates(menu), [{ kind: "inbox", path: "/inbox" }, { kind: "popular", path: "/lux" }, { kind: "internal", path: "/internal" }, { kind: "personal", path: "/personal" }])
})

test("a feed counts only with the relay's own self; its own name shows when it isn't the usual one", () => {
  const relay = relayInfo(DOC), feed = { kind: "popular", path: "/lux" }
  assert.equal(confirmedFeed(feed, relayInfo({ software: "x" }), relay), null)
  assert.equal(confirmedFeed(feed, relayInfo({ self: OTHER }), relay), null)
  assert.equal(confirmedFeed(feed, relayInfo({ self: "" }), relayInfo({})), null)
  assert.deepEqual(["Lux", "popular", ""].map(name => confirmedFeed(feed, relayInfo({ self: KEY, name }), relay).name), [undefined, undefined, undefined])
  assert.equal(confirmedFeed(feed, relayInfo({ self: KEY, name: "Best of" }), relay).name, "Best of")
  assert.deepEqual([null, "auth-required: x", "restricted: x", "error: x"].map(readersOf), ["anyone", "members", "members", null])
  assert.deepEqual([feedAddress(feed, R), feedAddress({ kind: "bookmarks", path: "/saved" }, R)], [`${R}/lux`, `${R}/saved/all`])
})

const reply = (status, body = "", type = "text/html") => new Response(status === 204 ? null : body, { status, headers: { "content-type": type } })
function relayFetch({ voice = 204, files = 401, off = false } = {}) {
  const calls = []
  const fetch = async (url, init) => {
    calls.push({ url, init })
    const u = new URL(url)
    if (u.pathname.endsWith("/livekit")) { if (voice === "blocked") throw new TypeError("Failed to fetch"); return reply(voice) }
    if (u.pathname === "/upload") { if (files === "blocked") throw new TypeError("Failed to fetch"); return reply(files) }
    if (init.headers?.Accept === "text/html") return reply(200, FRONT)
    if (u.pathname === "/lux") return reply(200, JSON.stringify({ self: off ? OTHER : KEY, name: "Lux" }))
    if (u.pathname === "/internal") return reply(200, JSON.stringify({ self: KEY, name: "internal" }))
    return reply(200, JSON.stringify({ software: "x" }))
  }
  return { fetch, calls }
}

test("the checks: every yes is listed, plain requests only, and a check nobody answered is asked again", async () => {
  const { fetch, calls } = relayFetch(), asked = []
  const readers = async a => { asked.push(a); return a.endsWith("/internal") ? "members" : "anyone" }
  const { answer, complete } = await askServices(R, relayInfo(DOC), { fetch, readers })
  assert.deepEqual(answer.services, ["voice", "files", "code", "search", "paidPosts", "linkPreviews"])
  assert.deepEqual(answer.feeds, [{ kind: "popular", path: "/lux", readers: "anyone" }, { kind: "internal", path: "/internal", readers: "members" }])
  assert.equal(complete, true)
  assert.deepEqual(asked, [`${R}/lux`, `${R}/internal`])
  for (const { url, init } of calls) assert.deepEqual([init.credentials, init.redirect, init.referrerPolicy, init.method, init.headers?.Authorization], ["omit", "error", "no-referrer", url.endsWith("/upload") ? "HEAD" : undefined, undefined])
  // Never asked: the rows whose checks a browser can't read.
  assert.ok(!calls.some(c => /nsite|m3u8/.test(c.url)))

  assert.deepEqual((await askServices(R, relayInfo(DOC), { ...relayFetch({ voice: 200, off: true }), readers })).answer.services.includes("voice"), false)
  const blocked = await askServices(R, relayInfo(DOC), { ...relayFetch({ voice: "blocked" }), readers })
  assert.deepEqual([blocked.complete, blocked.answer.services.includes("voice")], [false, false])
})

test("file storage: a 401 on Pyramid only; off, an error or no answer is no row", async () => {
  const run = async (files, doc = DOC) => { const f = relayFetch({ files }), r = await askServices(R, relayInfo(doc), { fetch: f.fetch, readers: async () => null }); return [r.answer.services.includes("files"), r.complete, f.calls.some(c => c.url.endsWith("/upload"))] }
  assert.deepEqual(await run(401), [true, true, true])
  for (const status of [404, 200, 403, 500]) assert.deepEqual(await run(status), [false, true, true])
  assert.deepEqual(await run("blocked"), [false, false, true])
  assert.deepEqual(await run(401, { ...DOC, software: "https://example.com" }), [false, true, false])
})

test("a relay that isn't Pyramid is asked for its voice check only", async () => {
  const { fetch, calls } = relayFetch({ voice: 404 })
  const { answer } = await askServices(R, relayInfo({ ...DOC, software: "https://example.com" }), { fetch })
  assert.deepEqual(answer, { services: ["code", "search"], feeds: [] })
  assert.equal(calls.length, 1)
  assert.deepEqual(await askInfo(R, { fetch: async () => reply(404) }), { info: null, answered: true })
  assert.deepEqual(await askInfo(R, { fetch: async () => { throw new TypeError() } }), { info: null, answered: false })
  assert.deepEqual([R, "wss://192.168.1.2", "wss://npub1x.fips", "ws://relay.example.com", "wss://127.0.0.1"].map(mayAsk), [true, false, false, false, false])
})

const meta = (id, tags = [], at = 1, pubkey = KEY) => ({ kind: 39000, pubkey, created_at: at, tags: [["d", id], ["name", id], ...tags] })
const chat = (id, at) => ({ kind: 9, pubkey: OTHER, created_at: at, content: "hi", tags: [["h", id]] })

test("the groups: signed by the relay, hidden ones left out, newest activity first and only for open ones", () => {
  const b = groupBook(R, KEY)
  for (const ev of [meta("quiet"), meta("busy"), meta("club", [["closed"]]), meta("secret", [["private"]]), meta("gone", [["hidden"]]), meta("fake", [], 9, OTHER), meta("no good!")]) b.add(ev)
  b.add({ kind: 39002, pubkey: KEY, created_at: 1, tags: [["d", "busy"], ["p", OTHER], ["p", KEY]] })
  b.add({ kind: 39002, pubkey: OTHER, created_at: 9, tags: [["d", "busy"]] })
  b.add({ kind: 39004, pubkey: KEY, created_at: 1, tags: [["d", "busy"], ["participant", OTHER]] })
  b.add(chat("busy", 50)); b.add(chat("club", 99)); b.add(chat("secret", 99)); b.add(chat("nowhere", 99))
  const groups = b.groups()
  assert.deepEqual(groups.map(g => [g.ref.id, g.members, g.voice, g.lastAt]), [["busy", 2, 1, 50], ["club", null, 0, null], ["quiet", null, 0, null], ["secret", null, 0, null]])
  assert.deepEqual(lastFilters(groups).flat().map(f => f["#h"][0]), ["busy", "quiet"])
  assert.equal(lastFilters(Array.from({ length: 21 }, () => groups[0])).length, 3)
  assert.deepEqual(otherGroups(groups, [{ relay: R, id: "busy" }]).map(g => g.ref.id), ["club", "quiet", "secret"])
  // A relay that names no key: the name of a group, nothing else.
  const plain = groupBook(R)
  plain.add(meta("x")); plain.add({ kind: 39002, pubkey: KEY, created_at: 1, tags: [["d", "x"], ["p", KEY]] })
  assert.deepEqual(plain.groups().map(g => [g.info.name, g.members]), [["x", null]])
  assert.equal(ownGroup({ relay: R, id: "x" }, { info: { isPrivate: true }, messages: [{ at: 5 }] }).lastAt, null)
})

test("your group relays, each once with how many of its groups you're in", () => {
  const list = groupRelays([{ relay: R, id: "a" }, { relay: "wss://two.example.com", id: "b" }, { relay: R, id: "c" }])
  assert.deepEqual(list.map(r => [r.url, joinedLine(r.joined)]), [[R, "You're in 2 of its groups"], ["wss://two.example.com", "You're in 1 of its groups"]])
})

test("the answer is kept a day, for at most 40 relays, the oldest going first", () => {
  const s = memory(), info = relayInfo(DOC), answer = { services: ["search"], feeds: [] }
  keepAnswer(R, answer, 1, s)
  assert.equal(keptAnswer(R, 1, s), null, "nothing without its info page")
  keepInfo(R, info, 1000, s); keepAnswer(R, answer, 1000, s)
  assert.deepEqual([keptAnswer(R, 1000 + KEPT_MS - 1, s), keptAnswer(R, 1000 + KEPT_MS, s), keptAnswer(R, 999, s)], [answer, null, null])
  assert.equal(keptInfo(R, s).name, "Trailhead")
  for (let i = 0; i < MAX_KEPT; i++) keepInfo(`wss://r${i}.example.com`, info, 2000 + i, s)
  assert.deepEqual([keptInfo(R, s), keptInfo("wss://r0.example.com", s)?.name, keptInfo("constructor", s)], [null, "Trailhead", null])
})

const tick = () => new Promise(r => setTimeout(r, 0))
function readerNet({ complete = true } = {}) {
  const log = [], socket = {}
  return { log, socket, net: {
    mayAsk: () => true, askInfo: async () => { log.push("info"); return { info: relayInfo(DOC), answered: true } },
    askServices: async () => { log.push("services"); return { answer: { services: ["search"], feeds: [] }, complete } },
    openSocket: (url, on) => { log.push("socket"); Object.assign(socket, on); return { ask: (sub, f) => log.push([sub, f.length]), close: () => log.push("closed") } },
  } }
}

test("the reader: asks while the page is open, uses the day's answer the next time, and stops with the page", async () => {
  const store = memory(), one = readerNet()
  let page = null
  const stop = readRelayPage(R, p => { page = p }, { store, net: one.net })
  await tick()
  one.socket.onOpen(); one.socket.onEvent(meta("a")); one.socket.onEnd("rp-list", null)
  assert.deepEqual([page.listed, page.unreachable, page.groups.map(g => g.ref.id), page.answer.services], [true, false, ["a"], ["search"]])
  assert.deepEqual(one.log, ["info", "socket", "services", ["rp-list", 2], ["rp-voice", 1], ["rp-last-0", 1]])
  stop()
  const was = page
  one.socket.onEvent(meta("b")); one.socket.onGone(); await new Promise(r => setTimeout(r, 230))
  assert.equal(page, was, "nothing after the page closed")

  const two = readerNet()
  readRelayPage(R, () => {}, { store, net: two.net })(); await tick()
  assert.deepEqual(two.log.filter(x => x === "info" || x === "services"), [], "kept for a day")

  const fresh = memory(), three = readerNet({ complete: false })
  readRelayPage(R, () => {}, { store: fresh, net: three.net }); await tick()
  assert.equal(keptAnswer(R, Date.now(), fresh), null, "a check nobody answered isn't kept")
  three.socket.onGone()
})

test("a relay that can't be reached, or may not be asked, says so", async () => {
  let page = null
  const { net, socket } = readerNet()
  readRelayPage(R, p => { page = p }, { store: memory(), net }); await tick(); socket.onGone()
  assert.deepEqual([page.listed, page.unreachable], [true, true])
  const asked = readerNet()
  readRelayPage(R, p => { page = p }, { store: memory(), net: { ...asked.net, mayAsk: () => false } }); await tick()
  assert.deepEqual([page.unreachable, asked.log], [true, []])
})

test("the page's own connection never answers a sign-in request and drops unsigned events", () => {
  const sent = [], got = []
  let ws
  class WS { constructor() { ws = this } send(m) { sent.push(m) } close() {} }
  const s = openSocket(R, { onEvent: e => got.push(e.id), onEnd: (sub, why) => got.push([sub, why]) }, { WS, verify: e => e.ok })
  s.ask("x", [{ kinds: [1] }])
  for (const m of [["AUTH", "challenge"], ["EVENT", "x", { id: "bad" }], ["EVENT", "x", { id: "good", ok: true }], ["EOSE", "x"], ["CLOSED", "x", "auth-required: no"]]) ws.onmessage({ data: JSON.stringify(m) })
  ws.onmessage({ data: "{junk" })
  assert.deepEqual(sent, ['["REQ","x",{"kinds":[1]}]'])
  assert.deepEqual(got, ["good", ["x", null], ["x", "auth-required: no"]])
})

test("Open points the Relays feed at that feed and leads back to your own relays, from feed to feed too", () => {
  const s = memory(), me = KEY, mine = ["wss://one.example.com", "wss://two.example.com"], picked = () => loadRelaysFeed(me, s).selected
  saveRelaysFeed(me, { selected: mine, extra: ["wss://x.example.com"] }, s)
  assert.equal(openFeedVisit(me, `${R}/popular`, "Popular · Trailhead", s), true)
  assert.deepEqual(picked(), [`${R}/popular`])
  assert.deepEqual([takeFreshVisit(), takeFreshVisit()], [true, false])
  openFeedVisit(me, `${R}/inbox`, "Inbox · Trailhead", s)
  assert.deepEqual([feedVisit(me, picked(), s).title, feedVisit(OTHER, picked(), s), feedVisit(me, mine, s)], ["Inbox · Trailhead", null, null])
  endFeedVisit(me, s)
  assert.deepEqual(loadRelaysFeed(me, s), { selected: mine, extra: ["wss://x.example.com"] })
  // Relays picked by hand end the visit: they stay, and the next visit leads back to them.
  openFeedVisit(me, `${R}/popular`, "x", s); saveRelaysFeed(me, { selected: [mine[0]] }, s); endFeedVisit(me, s)
  assert.deepEqual(picked(), [mine[0]])
  assert.deepEqual([openFeedVisit(me, "wss://192.168.1.2/popular", "x", s), openFeedVisit("", `${R}/a`, "x", s), picked()], [false, false, [mine[0]]])
})
