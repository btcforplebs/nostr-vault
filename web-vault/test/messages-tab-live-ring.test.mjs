// Logen 12-02, the tab swap: Messages takes Search's place, Search is gone (its "/" key and old #/search links open
// the WoT page's global search), and Live now is gone with the red live ring on avatars as live's only home
// (net/live-ring.js, the iPhone's LiveStatusService / LiveAvatarRing). Throwaway hex keys, fake relay query.
import test from "node:test"
import assert from "node:assert/strict"
import { existsSync, readFileSync } from "node:fs"
import { createBook, ringFilters, configureLiveRing, watchLive, liveStreamOf, onLiveRing, flushLiveRing, RECHECK_MS, MAX_PER_FILTER } from "../src/net/live-ring.js"
import { asService, person, signAs } from "./live-people.mjs"
import { asksFind, spendFind } from "../src/screens/wot-find.js"
import { searchRedirect, WOT_FIND_HASH, sideOf, SPLIT } from "../src/desktop/routes.js"
import { GO, keyCommand } from "../src/desktop/keys.js"

const people = new Map(), H = c => people.get(c) ?? people.set(c, person(c)).get(c)
asService(H("5"))
const src = p => readFileSync(new URL(`../${p}`, import.meta.url), "utf8")
const now = () => Math.floor(Date.now() / 1000)
const stream = (author, { d = "s", at = now(), status = "live", host, url = "https://hls.example/live.m3u8" } = {}) => signAs(author, { at,
  tags: [["d", d], ["status", status], ["streaming", url], ...(host ? [["p", host, "", "host"]] : [])],
})

test("book: a key is asked once per RECHECK_MS; the newest copy of an address wins", () => {
  const b = createBook()
  assert.deepEqual(b.takeDue([H("a"), H("b")], 1000), [H("a"), H("b")])
  assert.deepEqual(b.takeDue([H("a"), H("c")], 1000 + RECHECK_MS - 1), [H("c")])
  assert.deepEqual(b.takeDue([H("a")], 1000 + RECHECK_MS), [H("a")])
  const t = now()
  assert.equal(b.ingest(stream(H("a"), { at: t - 10 })), true)
  assert.equal(b.ingest(stream(H("a"), { at: t - 20 })), false, "an older copy of the same address")
  assert.equal(b.ingest({ kind: 1, pubkey: H("a"), tags: [] }), false)
  assert.equal(b.live(t).get(H("a")).createdAt, t - 10)
})

test("book: only playable, on-air streams ring; the Host, not the publishing service, wears the ring; blocks drop it", () => {
  const b = createBook(), t = now()
  b.ingest(stream(H("a"), { d: "ended", status: "ended" }))
  b.ingest(stream(H("b"), { d: "page", url: "https://zap.stream/x" }))
  b.ingest(stream(H("c"), { d: "old", at: t - 2 * 60 * 60 }))
  b.ingest(stream(H("5"), { d: "svc", host: H("d") }))  // a service key publishing for the host
  const live = b.live(t)
  assert.deepEqual([...live.keys()], [H("d")])
  assert.equal(b.live(t, new Set([H("d")])).size, 0, "a blocked host")
  assert.equal(b.live(t, new Set([H("5")])).size, 0, "a blocked author")
})

test("filters: by author and by p, chunked so a relay takes them", () => {
  const keys = Array.from({ length: MAX_PER_FILTER + 1 }, (_, i) => i.toString(16).padStart(64, "0"))
  const f = ringFilters(keys)
  assert.equal(f.length, 4)
  assert.equal(f[0].authors.length, MAX_PER_FILTER)
  assert.equal(f[1]["#p"].length, MAX_PER_FILTER)
  assert.deepEqual(f[2].authors, keys.slice(MAX_PER_FILTER))
  assert.ok(f.every(x => x.kinds[0] === 30311))
})

test("store: avatars drawn before sign-in wait for it; one batched ask; a ringed host is told; a new account forgets", async () => {
  const asked = []
  const query = async (relays, f) => { asked.push(f); return f.authors?.includes(H("a")) ? [stream(H("a"))] : [] }
  configureLiveRing({ account: null, query })
  watchLive(H("a")); watchLive(H("b")); watchLive("not hex")
  await flushLiveRing()
  assert.equal(asked.length, 0, "no account yet: nothing asked, nothing marked asked")
  let told = 0
  const off = onLiveRing(() => told++)
  configureLiveRing({ account: H("1"), readRelays: ["wss://r.example"], query })
  await flushLiveRing()
  assert.equal(asked.length, 2, "one ask by author, one by p, for both keys")
  assert.deepEqual(asked[0].authors, [H("a"), H("b")])
  assert.equal(liveStreamOf(H("a"))?.host, H("a"))
  assert.equal(liveStreamOf(H("b")), null)
  assert.equal(told, 1)
  watchLive(H("a")); await flushLiveRing()
  assert.equal(asked.length, 2, "asked a moment ago: not again")
  configureLiveRing({ account: H("1"), readRelays: [], blocked: new Set([H("a")]), query })
  assert.equal(liveStreamOf(H("a")), null, "blocking the host takes the ring off at once")
  configureLiveRing({ account: H("2"), query })
  assert.equal(liveStreamOf(H("a")), null)
  off()
})

test("store: an answer that comes back after an account switch is dropped", async () => {
  const waiting = []
  const slow = () => new Promise(r => waiting.push(() => r([stream(H("e"))])))
  configureLiveRing({ account: H("3"), query: slow })
  watchLive(H("e"))
  const done = flushLiveRing()
  await new Promise(r => setTimeout(r, 0))
  configureLiveRing({ account: H("4"), query: slow })
  for (const go of waiting) go()
  await done
  assert.equal(liveStreamOf(H("e")), null)
})

test("avatars: a ringed one opens the stream from the app shell; the ring and the player stay apart from the Avatar's code", () => {
  const avatar = src("src/components/Avatar.jsx")
  assert.match(avatar, /useLiveRing\(/)
  assert.match(avatar, /live-ring/)
  assert.doesNotMatch(avatar, /LiveEmbed|LiveSheet/, "the player comes only on a click (LiveRingHost)")
  assert.match(src("main.jsx"), /<LiveRingHost ctx=\{ctx\} \/>/)
  assert.match(src("src/styles/app.css"), /\.avatar\.live-ring[^{]*\{[^}]*#ff3b30/)
})

test("Live now is gone everywhere: no panel, card, napplet, Search row or shell answer", () => {
  for (const f of ["src/desktop/space/LiveNow.jsx", "src/desktop/space/live-now.js", "napplets/live-now/index.html", "src/screens/SearchLiveNow.jsx", "src/styles/live-now.css"])
    assert.ok(!existsSync(new URL(`../${f}`, import.meta.url)), f)
  assert.doesNotMatch(src("src/desktop/space/panels.js"), /live-now/)
  assert.doesNotMatch(src("src/napplet/first-party-list.js"), /live-now/)
  assert.doesNotMatch(src("src/desktop/space/WidgetCard.jsx"), /livenow|live-now/)
})

test("Search is gone: #/search opens the WoT search, the \"/\" key too, and someone else's profile lights WoT", () => {
  assert.equal(searchRedirect("#/search"), WOT_FIND_HASH)
  assert.equal(searchRedirect("#/search?q=x"), WOT_FIND_HASH)
  assert.equal(searchRedirect("#/searching"), null)
  assert.equal(searchRedirect("#/wot"), null)
  assert.ok(!SPLIT.has("search"))
  assert.equal(sideOf("profile", true), "wot")
  assert.ok(!Object.values(GO).includes("search"), "no g s")
  assert.deepEqual(keyCommand({ key: "/" }), { cmd: "search" })
  assert.match(src("src/desktop/DesktopShell.jsx"), /location\.hash = WOT_FIND_HASH/)
  for (const f of ["src/screens/SearchScreen.jsx", "src/screens/SearchStart.jsx", "src/napplet/ReaderSearchSource.jsx", "src/napplet/reader-search.js"])
    assert.ok(!existsSync(new URL(`../${f}`, import.meta.url)), f)
  assert.doesNotMatch(src("main.jsx"), /SearchScreen|"search"/)
})

test("#/wot?find=1 opens the search once: the flag leaves the address, keeping the history entry", () => {
  assert.ok(asksFind("#/wot?find=1"))
  assert.ok(!asksFind("#/wot"))
  assert.ok(!asksFind("#/feed?find=1"))
  assert.ok(!asksFind("#/wot/" + H("a") + "?find=0"))
  const calls = []
  const hist = { state: { s: 1 }, replaceState: (...a) => calls.push(a) }
  assert.equal(spendFind({ hash: "#/wot?find=1" }, hist), true)
  assert.deepEqual(calls, [[{ s: 1 }, "", "#/wot"]])
  assert.equal(spendFind({ hash: "#/wot" }, hist), false)
  assert.equal(calls.length, 1)
})

test("both WoT pages take the flag; the desktop napplet's Find opens the shell's global search, its own panel only as a fallback", () => {
  const wot = src("src/screens/WotScreen.jsx")
  assert.match(wot, /if \(findAsked\.current === null\) findAsked\.current = spendFind\(\)/)
  // The screen's address-moved effect puts the search away on open: it keeps it when asked, and the re-ask runs after it.
  assert.match(wot, /setCrumbs\(\[me\]\)\n\s*setSearchOpen\(findAsked\.current\)/)
  assert.ok(wot.indexOf("setSearchOpen(findAsked.current)") < wot.indexOf("useEffect(() => { if (spendFind())"), "the re-ask effect runs after the reset")
  const pane = src("src/napplet/WotPane.jsx")
  assert.match(pane, /useState\(\(\) => spendFind\(\)\)/)
  assert.match(pane, /actions: \["find"\], conventions: \[\], deliver: \(\) => \{ setFinding\(true\); return \{ ok: true \} \}/)
  assert.match(pane, /<WotSearch ctx=\{ctx\} web=\{web\} me=\{me\} profilesIn=\{profilesIn\} onPick=\{pickFound\}/)
  const html = src("napplets/wot/index.html")
  assert.match(html, /\$\("find"\)\.onclick = async \(\) => \{ const r = await n\.intent\?\.invoke\("napplet:wot\/find", \{ payload: \{\} \}\)\.catch\(\(\) => null\); if \(!r\?\.ok\) toggleFind\(\) \}/)
})
