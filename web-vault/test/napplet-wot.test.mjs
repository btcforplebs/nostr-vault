// Plan P6: the WoT globe napplet. The shell computes the web (decision 6) and sends a scene (WotPane.jsx sceneOf); the
// napplet draws it with the app's own maths, injected at build (wot-inject.js). These run the napplet's script as it
// ships (maths + its pure block) and check it places people exactly as the classic WoT tab does.
import test from "node:test"
import assert from "node:assert/strict"
import fs from "node:fs"
import vm from "node:vm"
import crypto from "node:crypto"
import { sceneOf } from "../src/napplet/wot-scene.js"
import { injectWot, asScript, MARKER } from "../src/napplet/wot-inject.js"
import { buildWeb, filterWeb, shownByKey, trustPathText, EXTENDED_CAP, FURTHER_CAP } from "../src/net/wot.js"
import { layout, layerFaceCandidates, pictured, LAYER_FACES, RING_FACES } from "../src/net/wot-globe.js"

const read = p => fs.readFileSync(new URL(`../${p}`, import.meta.url), "utf8")
const html = injectWot(read("napplets/wot/index.html"), [read("src/net/wot-pure.js"), read("src/net/wot-globe.js"), read("src/net/people-rank.js")])
const script = html.slice(html.indexOf("<script>") + 8, html.indexOf("// ---- end pure ----"))
const box = {}
vm.runInNewContext(`${script}\n;Object.assign(box, { webOf, litOf, nodesOf, findPeople, findContext, trustPathText, layout })`, { box, TextEncoder, Map, Set })
const plain = x => JSON.parse(JSON.stringify(x))
const H = c => c.repeat(64)

// A web with ~3 layers: me, 12 follows, people they follow (some by many: vouched, most by few: further out).
const hex = i => crypto.createHash("sha256").update(String(i)).digest("hex")
const ME = "a".repeat(64), F = Array.from({ length: 12 }, (_, i) => hex(1000 + i)), O = Array.from({ length: 60 }, (_, i) => hex(5000 + i * 7919))
const lists = new Map(F.map((f, i) => [f, { pubkey: f, created_at: 1, tags: [...O.filter((_, j) => j % (i + 2) === 0), ...(i % 3 === 0 ? [ME] : []), F[(i + 1) % F.length]].map(p => ["p", p]) }]))
const pictures = new Set([...F.slice(0, 7), ...O.slice(0, 30)])
const profile = pk => (pictures.has(pk) ? { name: `P${pk.slice(-4)}`, picture: `https://pics.example/${pk.slice(-6)}.png` } : { name: `N${pk.slice(-4)}` })


test("inject: the napplet carries the maths once, as plain script", () => {
  assert.equal(html.includes(MARKER), false)
  assert.doesNotMatch(script, /^\s*(import|export)\s/m)
  assert.match(script, /function layout\(web, further/)
  assert.throws(() => asScript("export { a } from './x.js'"), /re-exports/)
  assert.throws(() => injectWot("no marker", []), /exactly one/)
})

test("the napplet places everyone exactly as the classic tab (same nodes, same faces) for every layer and the filter", async () => {
  const built = buildWeb(ME, F, (() => { const m = new Map(); for (const [k, v] of lists) m.set(k, v); return m })(), { extendedMin: 3 })
  const web = filterWeb(built, lists, new Set([O[5]]))
  const scene = plain(sceneOf(web, { profile }))
  // Not a vacuous web: every layer, follow-backs, and faces past the follows.
  assert.ok(web.extended.length >= 3 && web.further.length >= 10 && web.followsMe.size >= 2, `web ${web.extended.length}/${web.further.length}/${web.followsMe.size}`)
  const napWeb = box.webOf(scene)
  const names = scene.profiles
  for (const layer of ["everyone", "following", "close"]) for (const back of [false, true]) {
    // Classic: WotScreen.jsx's memos for your own globe.
    const lit = back ? web.followsMe : null
    const shown = { extended: shownByKey(web.extended, EXTENDED_CAP), further: shownByKey(web.further, FURTHER_CAP) }
    const gw = { ...web, extended: shown.extended }
    const cand = layerFaceCandidates({ ...web, ...shown }, layer).filter(pk => !lit || lit.has(pk))
    const faces = pictured(cand, pk => pictures.has(pk), LAYER_FACES[layer])
    const n = pk => web.linkers.get(pk)?.length ?? 0
    const ring = [...web.follows].filter(pk => !lit || lit.has(pk)).sort((a, b) => n(b) - n(a))
    const classic = layout(gw, shown.further, faces, new Set(pictured(ring, pk => pictures.has(pk), RING_FACES)))
    const mine = box.nodesOf(napWeb, layer, box.litOf(napWeb, back), pk => !!names[pk]?.[1])
    assert.deepEqual(plain(mine), plain(classic), `${layer} back=${back}`)
    if (layer === "everyone" && !back) assert.ok(classic.filter(x => x.face && x.layer !== "follow" && x.layer !== "me").length >= 5, "outer faces drawn")
  }
  for (const pk of [F[0], O[0], O[59], "b".repeat(64)]) assert.equal(box.trustPathText(napWeb, pk, x => x.slice(0, 4)), trustPathText(web, pk, x => x.slice(0, 4)))
})

test("scene: links as indices into follows, https pictures only, the open card only for a real key", async () => {
  const web = buildWeb(ME, F, lists, { extendedMin: 3 })
  const s = sceneOf(web, { profile: pk => (pk === F[0] ? { name: "Ann", picture: "http://x.example/a.png" } : profile(pk)), open: "zz" })
  assert.equal(s.open, null)
  assert.deepEqual(s.profiles[F[0]], ["Ann", ""])
  const some = Object.entries(s.linkers)[0]
  assert.ok(some[1].every(i => Number.isInteger(i) && F[i]))
  assert.deepEqual(s.counts, { everyone: web.follows.length + web.extended.length + web.further.length, following: web.follows.length, close: web.extended.length, furtherOut: web.further.length })
  assert.equal(sceneOf(web, { profile, open: O[0] }).open, O[0])
})

test("find: by name word or key start, follows first", () => {
  const web = box.webOf({ me: ME, follows: F, extended: [], further: O, linkers: {}, followsMe: [] })
  const names = { [F[2]]: ["Ann Lee"], [O[1]]: ["Lee Ann"] }
  assert.deepEqual(plain(box.findPeople(web, names, "ann")), [F[2], O[1]])
  assert.deepEqual(plain(box.findPeople(web, names, O[3].slice(0, 10))), [O[3]])
  assert.deepEqual(plain(box.findPeople(web, names, "  ")), [])
  assert.deepEqual(plain(box.findPeople(web, names, "Lee An")), [O[1]]) // a whole name with its space
})

test("find: the shell's shared ranker (search plan W3): follows first, exact name over prefix, same order as the app", async () => {
  const { rankPeople } = await import("../src/net/people-rank.js")
  const web = box.webOf({ me: ME, follows: F, extended: [], further: O, linkers: {}, followsMe: [] })
  const names = { [F[4]]: ["Robertson"], [O[2]]: ["Jarob"], [O[6]]: ["Mr Rob"], [O[9]]: ["Robby"], [O[11]]: ["rob"] }
  const got = plain(box.findPeople(web, names, "Rob"))
  assert.deepEqual(got, [F[4], O[11], O[9], O[6], O[2]], "follow, then exact, starts with, a word starts with, contains")
  const app = rankPeople([...F, ...O], "rob", { me: ME, follows: new Set(F), web: new Set(O), profileOf: pk => (names[pk] ? { name: names[pk][0] } : null) })
  assert.deepEqual(got, app, "the napplet and the app give the same people in the same order")
  assert.match(script, /function rankPeople\(pubkeys, query/, "the ranker is injected, not copied")
})

test("the WoT tab is the WoT napplet on the desktop (plan step 11), See their web included; the phone keeps its screen; no network domain", () => {
  const main = read("main.jsx"), desk = read("src/desktop/DesktopShell.jsx")
  assert.match(desk, /\{view\.route === "wot" \? <div class="desk-full">\{napplets \? <WotPane ctx=\{ctx\} (?:nuke=\{[^\n]*?\} )?open=\{[^\n]*root=\{\/\^#\\\/wot\\\/\[0-9a-f\]\{64\}\\\/web\/\.test\(location\.hash\) \? view\.arg : null\} \/> : <WotScreen ctx=\{ctx\} [^\n]*\/>\}<\/div>/, "the WoT napplet, or with the napplets off (Linux build) the phone's WotScreen")
  assert.match(main, /\{route === "wot" && <WotScreen ctx=\{ctx\}/)
  assert.match(read("src/napplet/first-party-list.js"), /dTag: WOT_DTAG, [^\n]*domains: \["resource", "intent", "theme"\]/)
})

test("their web: the scene says whose it is and which of its people you follow; the card speaks about their web", () => {
  const web = buildWeb(ME, F, lists, { extendedMin: 3 })
  const mine = new Set([F[0], O[0]])
  const s = sceneOf(web, { profile, whose: "Ann", myFollows: mine })
  assert.equal(s.whose, "Ann")
  assert.deepEqual(new Set(s.iFollow), new Set([F[0], O[0]].filter(pk => pk === F[0] || web.layerOf(pk))))
  const box2 = {}
  vm.runInNewContext(`${script}\n;Object.assign(box2, { webOf, cardLine })`, { box2, TextEncoder, Map, Set })
  const w = box2.webOf(JSON.parse(JSON.stringify(s)))
  const nm = x => x.slice(0, 4)
  assert.equal(box2.cardLine(w, F[1], nm, "Ann"), "Ann follows them")
  assert.equal(box2.cardLine(w, ME, nm, "Ann"), "This is Ann.")
  assert.equal(box2.cardLine(w, H("9"), nm, "Ann"), "Not in Ann's web")
  assert.equal(box2.cardLine(w, F[1], nm, null), trustPathText(web, F[1], nm), "on your own globe: the trust path, as before")
})

test("WotPane: Follow goes through the classic setFollow (never a napplet-signed kind 3); See their web is an address", () => {
  const pane = read("src/napplet/WotPane.jsx")
  assert.match(pane, /actions: \["follow"\][\s\S]*await setFollow\(\{[^}]*ownRelays: account\.relays\.listed/)
  assert.match(pane, /if \(signer\?\.readOnly\) return \{ ok: false/)
  assert.match(pane, /location\.hash = p\.pubkey === ctxRef\.current\.session\.pubkey \? "#\/wot" : `#\/wot\/\$\{p\.pubkey\}\/web`/)
  const html = read("napplets/wot/index.html")
  assert.match(html, /napplet:wot\/follow/)
  assert.doesNotMatch(html, /kind: 3\b|outbox\.publish/)
})

test("every delivery the bus sends passes the shim's own check, the shell's own asks included (no convention given)", async () => {
  const { createBus } = await import("../src/napplet/bus.js")
  const shim = fs.readFileSync(new URL("../node_modules/@napplet/shim/dist/prelude.global.js", import.meta.url), "utf8")
  const start = shim.indexOf("function isIntentDelivery(")
  const src = shim.slice(start, shim.indexOf("\n  }\n", start) + 4)
  const isIntentDelivery = vm.runInNewContext(`(${src})`)
  const sent = []
  const target = { dTag: "nv-wot", send: m => sent.push(m) }
  const bus = createBus()
  bus.register({ id: "nv-wot", title: "WoT", archetype: "wot", actions: ["show"], conventions: [], open: async () => target })
  bus.register({ id: "nv-reader", title: "Reader", archetype: "note", actions: ["open"], conventions: [], open: async () => target })
  const shell = { dTag: "shell", send: () => {} }
  await bus.invoke(shell, { archetype: "wot", action: "show", payload: { me: ME } })
  await bus.invoke(shell, { archetype: "note", action: "open", payload: { id: ME } })
  await bus.invoke(shell, { archetype: "note", action: "open", convention: "napplet:note/open", payload: { id: ME } })
  assert.equal(sent.length, 3)
  for (const m of sent) assert.equal(isIntentDelivery(m.delivery), true, JSON.stringify(m.delivery))
})

test("a napplet stays mounted through app re-renders: no pane keys its mount on the ctx object", () => {
  // App builds a new ctx every render; a mount on [ctx] reopened the napplet on any account reload (a Follow closed
  // the card it was tapped on). Mounts key on the person, vault and signer; shell deps read today's ctx live.
  for (const f of ["src/napplet/usePaneNapplet.js", "src/napplet/ReaderPane.jsx", "src/napplet/ComposeEmoji.jsx"]) {
    const src = read(f)
    assert.doesNotMatch(src, /\}, \[ctx(, grants)?\]\)/, f)
    assert.match(src, /\}, \[ctx\.session\.pubkey, ctx\.vault, ctx\.signer, grants\]\)/, f)
    assert.match(src, /shellDeps\(liveCtx, /, f)
  }
})

test("WotPane: a card asked for by address (#/wot/<hex>) is spent only on a scene that has the globe", () => {
  const pane = read("src/napplet/WotPane.jsx")
  assert.match(pane, /const built = theirRoot \? !!theirs : !!web\n\s*const first = built && open && opened\.current !== open \? open : null\n\s*if \(built\) opened\.current = open/)
})

test("step 12: the WoT napplet's page spans the main area like the classic screen, not the 640px column", () => {
  const css = fs.readFileSync(new URL("../src/napplet/napplet.css", import.meta.url), "utf8")
  assert.match(css, /\.wot-pane \{[^}]*max-width: none;[^}]*padding: 0;/)
})

test("the WoT napplet always draws Dark: the classic screen's daytime sky is kept but off; the theme says the page's mode", () => {
  const sky = read("src/styles/wot.css").match(/:root\[data-theme="light"\] \.wot-globe\.day-sky \{ background: ([^;]+);/)[1]
  const nap = read("napplets/wot/index.html")
  assert.ok(nap.includes(`:root[data-sky="light"].day-sky body { background: ${sky}; }`), "same gradient as styles/wot.css, behind day-sky")
  // Off: the injected maths (net/wot-globe.js) brings GLOBE_DAY_SKY = false; the napplet doesn't declare it again.
  assert.match(html, /const GLOBE_DAY_SKY = false/)
  assert.doesNotMatch(nap, /const GLOBE_DAY_SKY/)
  assert.match(nap, /const isDay = \(\) => GLOBE_DAY_SKY && /)
  assert.match(read("napplets/wot-mini/index.html"), /nvTheme\(n, \{ island: "dark" \}\)/, "the mini globe is a dark island too")
  assert.match(read("src/napplet/WotPane.jsx"), /useEffect\(\(\) => holdDark\(\), \[\]\)/, "the page around it draws dark")
  assert.match(nap, /STARS = day \? STAR_DAY : STAR/)
  assert.match(nap, /rims = day \? RIM_DAY : RIM/)
  assert.match(nap, /getPropertyValue\("--nv-mode"\)/)
  const client = read("src/napplet/theme-client.js")
  assert.match(client, /root\.dataset\.sky = nv && nv\.mode === "light" \? "light" : "dark"/)
})

// The whole script as it ships (maths injected) must compile: the napplet declared its own GLOBE_DAY_SKY after
// net/wot-globe.js started exporting one (2026-11-16), and the duplicate const threw before anything drew, leaving the
// desktop WoT on "Loading your web…". The tests above only load up to the pure block's end, so they didn't see it.
test("the WoT napplet's whole script compiles with the maths injected (no name declared twice)", () => {
  const all = [...html.matchAll(/<script>([\s\S]*?)<\/script>/g)].map(m => m[1])
  assert.ok(all.length >= 1)
  for (const s of all) assert.doesNotThrow(() => new vm.Script(s), "a script block that doesn't compile")
})

test("find: built once per scene, so a keystroke doesn't rebuild the web's Sets (Tron #2689 read)", () => {
  const web = box.webOf({ me: ME, follows: F, extended: [], further: O, linkers: {}, followsMe: [] })
  const names = { [F[2]]: ["Ann Lee"] }
  assert.equal(box.findContext(web, names), box.findContext(web, names))
  assert.notEqual(box.findContext(web, { ...names }), box.findContext(web, names), "a new scene's names, a new context")
  assert.deepEqual(plain(box.findPeople(web, names, "ann")), [F[2]])
})

// Dock dead code: the profiles fetched for the globe's faces are Everyone's mix and Hop 2's, never a further-out-only
// list no layer draws (it asked up to ~200 more strangers' profiles than any face shows).
test("the face prefetch asks only for layers a picker offers", async () => {
  const { readFileSync } = await import("node:fs")
  for (const f of ["napplet/wot-scene.js", "napplet/WotPane.jsx"]) {
    const s = readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
    assert.ok(!/"furtherOut"/.test(s), f)
    assert.match(s, /\["everyone", "close"\]\.flatMap\(l => layerFaceCandidates\(/)
  }
})
