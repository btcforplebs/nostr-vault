// Live people on the globe: always a face, always seated, a still ring (globe-live-faces.js, wot-globe.js seats,
// globe-hop-sphere.js), and the Live button's fit (WotLiveButton.jsx). Made-up keys.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { drawLiveRing, liveFace, LIVE_COLOUR } from "../src/screens/globe-live-faces.js"
import { HopSpheres, MAX_FACES } from "../src/screens/globe-hop-sphere.js"
import { newCamera, seats } from "../src/net/wot-globe.js"
import { levelFor } from "../src/net/globe-ring-zoom.js"

test("a ring: red for a stream, purple for a room, a fifth of the face wide and never under 2", () => {
  for (const [kind, r, width] of [["stream", 20, 4], ["room", 6, 2]]) {
    const g = { beginPath() {}, arc(...a) { this.at = a }, stroke() { this.n = (this.n ?? 0) + 1 } }
    drawLiveRing(g, { kind }, 5, 6, r)
    assert.deepEqual([g.strokeStyle, g.lineWidth, g.at.slice(0, 3), g.n], [LIVE_COLOUR[kind], width, [5, 6, r], 1])
  }
})

test("a live star is a face, but not while a path is traced or a filter puts them back", () => {
  const live = new Map([["a", {}]])
  assert.equal(liveFace(live, "a", { traced: null, shade: 1 }), true)
  assert.equal(liveFace(live, "b", { traced: null, shade: 1 }), false)
  assert.equal(liveFace(live, "a", { traced: new Set(), shade: 1 }), false)
  assert.equal(liveFace(live, "a", { traced: null, shade: 0.08 }), false)
  assert.equal(liveFace(null, "a", { traced: null, shade: 1 }), false)
})

test("a live person is always seated, before you and your follows; not round the back", () => {
  const at = (pk, o) => ({ pk, x: 0, y: 0, depth: 0.5, r: 10, ...o })
  assert.deepEqual([...seats([at("me", { depth: Infinity, lead: true }), at("live", { always: true }), at("follow", { lead: true }), at("live2", { always: true })])].sort(), ["live", "live2"])
  assert.deepEqual([...seats([at("live", { always: true, depth: -0.9 })])], [])
})

const recorder = () => new Proxy({}, { get: (t, k) => k in t ? t[k] : k === "createRadialGradient" ? () => ({ addColorStop() {} }) : () => {}, set: (t, k, v) => { t[k] = v; return true } })
const hex = i => i.toString(16).padStart(64, "0"), list = (n, from) => Array.from({ length: n }, (_, i) => hex(from + i))
const outer = { source: "ranked", rings: [{ hop: 3, top: list(300, 3000), via: new Map(), haze: list(700, 90000) }] }
function sphere(live, picture = () => true) {
  const s = new HopSpheres(), faces = []
  s.draw(recorder(), outer, { cam: newCamera(), w: 430, h: 860, level: levelFor(3), picture, live, face: pk => faces.push(pk) > 0 })
  return { s, faces }
}

test("a hop's sphere: someone live in the haze gets a face and a tap, with or without a picture", () => {
  const before = sphere(null)
  // The haze person nearest the front that is clear of the nested globe.
  const pk = outer.rings[0].haze.map(k => ({ k, p: before.s.screenPoint(k) })).filter(({ p }) => !before.s.inHole(p.x, p.y) && Math.hypot(p.x - before.s.hole.x, p.y - before.s.hole.y) > before.s.hole.r + 30).sort((a, b) => b.p.front - a.p.front)[0].k
  assert.ok(!before.faces.includes(pk)); assert.equal(before.s.direction(pk), null)
  const { s, faces } = sphere(new Map([[pk, { kind: "room" }]]), () => false)
  assert.deepEqual(faces, [pk], "nobody else has a picture")
  const at = s.screenPoint(pk); assert.equal(s.hit(at.x, at.y), pk); assert.ok(s.direction(pk))
})

test("a hop's sphere: live people come first within the face limit, and never over the nested globe", () => {
  const live = new Map(outer.rings[0].haze.map(k => [k, { kind: "stream" }])), { s, faces } = sphere(live)
  assert.equal(faces.length, MAX_FACES); assert.ok(faces.every(f => live.has(f)))
  for (const f of faces) { const p = s.screenPoint(f); assert.equal(s.inHole(p.x, p.y), false) }
})

test("the colours are the same in the styles, and nothing there moves", () => {
  const css = readFileSync(new URL("../src/styles/wot-live.css", import.meta.url), "utf8")
  for (const c of Object.values(LIVE_COLOUR)) assert.ok(css.includes(`--live-rgb: ${c.slice(4, -1)};`), c)
  assert.doesNotMatch(css, /animation|@keyframes|transition/)
})
