// A photo, GIF or video in a post never changes its row's height while it is on screen (Logen 2026-12-22): the shape is
// decided on the first draw, and what this browser learns is kept for the next one, here only, until sign-out.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { SHAPES_KEY, isShape, mediaShapes, readShapes, shapeKey, shapeStore } = await import("../src/net/media-shapes.js")
const held = await import("../src/components/HeldMedia.jsx"), { heldShape } = held
const { forgetThisBrowser } = await import("../src/haven/vault.js")
const { removeAccount } = await import("../src/signer/accounts.js")
const { rememberAccount, saveSession } = await import("../src/session.js")

const ME = "a".repeat(64), OTHER = "b".repeat(64), URL1 = "https://a.example/1.jpg", URL2 = "https://a.example/2.jpg"
const disk = () => { const m = new Map(); return { m, get length() { return m.size }, key: i => [...m.keys()][i] ?? null, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const idb = { deleteDatabase() { const r = {}; setTimeout(() => r.onsuccess?.()); return r } }
const wait = ms => new Promise(r => setTimeout(r, ms))
const signedIn = (pk = ME) => { const s = disk(); saveSession({ method: "nip07", pubkey: pk }, s); return s }
const store = (s, saveMs = 5) => shapeStore({ storage: () => s, saveMs })

test("the box: this browser's own size first, then the post's, else 4:3; a photo is never drawn taller than it is", () => {
  const s = store(signedIn()), look = (said, o) => heldShape(URL1, said, { shapes: s, ...o })
  assert.deepEqual(look(null), { width: 4, height: 3, known: false })
  assert.deepEqual(look({ url: URL1 }), { width: 4, height: 3, known: false })
  assert.deepEqual(look({ width: 200, height: 100 }, { photo: true }), { width: 200, height: 100, known: true, tallest: 100 })
  assert.deepEqual(look({ width: 200, height: 100 }), { width: 200, height: 100, known: true })
  for (const [w, h] of [[1, 1], [24, 16], [160, 16], [150, 99]]) assert.equal(look({ width: w, height: h }, { photo: true }).known, false, `a post can't make its photo a speck (${w}x${h})`)
  assert.equal(look({ width: 160, height: 90 }).known, true, "a video fills the width, so its shape is enough")
  s.set(URL2, 60, 40); assert.deepEqual(heldShape(URL2, null, { photo: true, shapes: s }), { width: 60, height: 40, known: true, tallest: 40 }, "a photo that really is small")
  s.set(URL1, 1500, 2600)
  assert.deepEqual(look({ width: 3000, height: 2000 }, { photo: true }), { width: 1500, height: 2600, known: true, tallest: 2600 }, "the post's was wrong")
})

test("a shape no picture has counts as unknown, from a post, a file or the disk", () => {
  for (const [w, h] of [[100000, 1], [1, 100000], [0, 10], [10, 0], [NaN, 1], [Infinity, 1], [undefined, undefined], [-3, -2], [1001, 100], [49, 1000]]) {
    assert.equal(isShape(w, h), false, `${w}x${h}`)
    assert.equal(heldShape(URL1, { width: w, height: h }, { shapes: store(disk()) }).known, false)
  }
  for (const [w, h] of [[1000, 100], [50, 1000], [4, 3]]) assert.equal(isShape(w, h), true)
  const s = store(signedIn()); s.set(URL1, 100000, 1); assert.equal(s.get(URL1), null)
  assert.equal(readShapes(`a-b 100000x1\nc-d 4x3\nnonsense\ne-f 1x\n`).size, 1)
  assert.equal(readShapes(null).size, 0)
})

test("saved a moment after, once for a screenful, as a hash and not the link; read back by the next page", async () => {
  const s = signedIn(), a = store(s); let writes = 0
  const set = s.setItem; s.setItem = (k, v) => { if (k === SHAPES_KEY) writes++; set(k, v) }
  a.set(URL1, 300, 200); a.set(URL2, 20, 10)
  assert.equal(s.getItem(SHAPES_KEY), null)
  assert.deepEqual(a.get(URL1), { width: 300, height: 200 })
  await wait(20)
  assert.equal(writes, 1)
  assert.doesNotMatch(s.getItem(SHAPES_KEY), /example|http/)
  assert.deepEqual(store(s).get(URL1), { width: 300, height: 200 })
  assert.notEqual(shapeKey(URL1), shapeKey(URL2))
  const tab = store(s); tab.set("https://a.example/3.jpg", 5, 5); a.set("https://a.example/4.jpg", 6, 6); await wait(20)
  for (const n of [1, 2, 3, 4]) assert.ok(store(s).get(`https://a.example/${n}.jpg`), `two tabs keep each other's (${n})`)
})

test("the newest 5,000 are kept; a full or missing disk only means no memory", async () => {
  const s = signedIn(), a = store(s)
  for (let i = 0; i < 5010; i++) a.set(`https://a.example/${i}`, 4, 3)
  await wait(30)
  assert.equal(readShapes(s.getItem(SHAPES_KEY)).size, 5000)
  assert.equal(store(s).get("https://a.example/3"), null)
  assert.ok(store(s).get("https://a.example/5009"))
  assert.ok(s.getItem(SHAPES_KEY).length < 200_000)
  const bad = shapeStore({ storage: () => { throw new Error("no storage") }, saveMs: 1 })
  bad.set(URL1, 4, 3); assert.deepEqual(bad.get(URL1), { width: 4, height: 3 }); await wait(5); bad.clear({ from: null })
})

test("sign-out clears them for good: a save still waiting, or a picture landing after, brings none back", async () => {
  const s = signedIn(), a = store(s)
  a.set(URL1, 4, 3); await wait(20)
  a.set(URL2, 4, 3) // waiting
  a.clear({ stop: true })
  a.set("https://a.example/late.jpg", 4, 3)
  await wait(20)
  assert.equal(s.getItem(SHAPES_KEY), null)
  assert.equal(a.get(URL1), null)
})

test("another tab's sign-out, or another account, stops this tab's waiting save too; a guest's are never saved", async () => {
  const s = signedIn(), a = store(s)
  a.set(URL1, 4, 3); s.removeItem("nv-session"); await wait(20)
  assert.equal(s.getItem(SHAPES_KEY), null)
  const b = store(s); saveSession({ method: "nip07", pubkey: ME }, s); b.set(URL1, 4, 3); saveSession({ method: "nip07", pubkey: OTHER }, s); await wait(20)
  assert.equal(s.getItem(SHAPES_KEY), null)
  // Signed out there and in again here as the same person, before this tab was reloaded.
  const c = store(s); c.set(URL1, 4, 3); s.removeItem("nv-session"); c.changed({ key: "nv-session" }); saveSession({ method: "nip07", pubkey: OTHER }, s); c.set(URL2, 4, 3); await wait(20)
  assert.equal(s.getItem(SHAPES_KEY), null)
  const g = store(disk()); g.set(URL1, 4, 3); assert.ok(g.get(URL1))
})

test("Back to the Feed: a box that was on screen comes back as it was, once; the rest take their own shape", () => {
  const { keepLeft, fromLeft } = held
  const box = { width: 4, height: 3, known: false }, at = (top, feed = true) => ({ closest: () => ({ querySelector: () => feed ? {} : null }), getBoundingClientRect: () => ({ top, bottom: top + 200, height: 200 }) })
  globalThis.innerHeight = 800; globalThis.location = { hash: "#/feed" }
  keepLeft("closed", box, at(100)) // a post closing in the Feed itself
  location.hash = "#/thread/x"
  keepLeft("seen", box, at(100)); keepLeft("above", box, at(-300)); keepLeft("below", box, at(900)); keepLeft("not the Feed's", box, at(100, false)); keepLeft("gone", box, null)
  assert.equal(fromLeft("seen"), null, "the thread draws its own shape")
  location.hash = "#/feed"
  for (const u of ["closed", "above", "below", "not the Feed's", "gone"]) assert.equal(fromLeft(u), null, u)
  assert.equal(fromLeft("seen"), box)
  assert.equal(fromLeft("seen"), null)
  delete globalThis.innerHeight; delete globalThis.location
})

test("Sign out and Remove account clear the app's own store", async () => {
  const s = signedIn(); globalThis.localStorage = s
  rememberAccount({ method: "nip07", pubkey: OTHER }, s)
  mediaShapes.set(URL1, 4, 3); s.setItem(SHAPES_KEY, `${shapeKey(URL1)} 4x3`)
  await removeAccount({ account: { method: "nip07", pubkey: OTHER }, pool: null, storage: s, idb, session: disk() })
  assert.equal(s.getItem(SHAPES_KEY), null); assert.equal(mediaShapes.get(URL1), null)
  mediaShapes.set(URL1, 4, 3); assert.ok(mediaShapes.get(URL1), "the account still here goes on learning")
  await forgetThisBrowser({ vault: null, pubkey: ME, storage: s, idb, session: disk(), sw: {} })
  assert.equal(mediaShapes.get(URL1), null)
  mediaShapes.set(URL1, 4, 3); assert.equal(mediaShapes.get(URL1), null)
  await wait(2100); assert.equal(s.getItem(SHAPES_KEY), null)
  delete globalThis.localStorage
})

test("where a post draws one: under the text, in it, and in a reply's preview; chats and carousels are left alone", () => {
  const src = f => readFileSync(new URL(`../src/components/${f}`, import.meta.url), "utf8")
  assert.match(src("NoteMedia.jsx"), /items\.length === 1\s*\? <div class="media-one"><HeldMedia key=\{items\[0\]\.url\}/)
  assert.match(src("NoteText.jsx"), /<HtreeMedia [^>]*dm=\{dm\}/)
  assert.match(src("HtreeMedia.jsx"), /return dm \? drawn : <HeldMedia /)
  assert.match(src("BlossomMedia.jsx"), /if \(dm\) return drawn\(got, dm\)/)
  assert.match(src("ParentPreview.jsx"), /<HeldMedia key=\{media\[0\]\}/)
})

test("Tap to load photo: in the middle of its box, not stretched over it, and a tap on the words is the button's", () => {
  const css = readFileSync(new URL("../src/styles/held-media.css", import.meta.url), "utf8")
  const fills = css.split("\n").filter(l => /\.media-tap > span/.test(l) && /height: 100%/.test(l))
  assert.ok(fills.length > 0)
  for (const l of fills) assert.match(l, /:not\(\.media-lite-label\)/)
  assert.match(css, /\.media-box \.media-tap > \.media-lite-label \{ pointer-events: none; \}/)
})

test("the boxes kept for Back go with the shapes, none is kept after sign-out, and there is a limit", () => {
  const s = shapeStore({ storage: () => null }), box = { width: 4, height: 3, known: false }
  s.keepBox("a", box); s.clear(); assert.equal(s.takeBox("a"), null)
  for (let i = 0; i < 150; i++) s.keepBox("u" + i, box)
  assert.equal(s.takeBox("u0"), null); assert.equal(s.takeBox("u149"), box)
  s.clear({ stop: true }); s.keepBox("b", box); assert.equal(s.takeBox("b"), null)
})
