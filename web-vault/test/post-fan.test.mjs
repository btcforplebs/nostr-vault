// The Post button's fan (components/PostFan.jsx, Logen 12-04): hold or slide up from Post and New Post's kinds open on a
// quarter circle, Note straight up; the slide's direction marks one and letting go opens Compose set to it. A tap is
// still Compose as a note.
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
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { fanKinds, fanSpots, fanIndexAt, fanItemAt, FAN_RADIUS, FAN_DEAD_PX, FAN_CLOSE_MS } = await import("../src/components/PostFan.jsx")
const { holdHandlers, HOLD_MS, TAP_GRACE_MS } = await import("../src/components/AccountSwitch.jsx")
const { COMPOSE_TYPES, composeType } = await import("../src/screens/compose/ComposeKinds.jsx")

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")
const near = (a, b) => Math.abs(a - b) < 0.11

test("the fan offers New Post's own kinds in the apps' order, Note first (nearest the thumb)", () => {
  const kinds = fanKinds()
  assert.deepEqual(kinds.map(k => k.title), ["Note", "Poll", "Article", "Recipe", "Highlight", "Song", "Episode"], "as the Apple fan (#3172)")
  assert.deepEqual(kinds.filter(k => !["song", "episode"].includes(k.id)).map(k => k.id).sort(), COMPOSE_TYPES.map(([id]) => id).sort(), "the same kinds the composer switches between, then Song and Episode")
  assert.deepEqual(kinds.map(k => k.href), ["#/compose", "#/compose?type=poll", "#/compose?type=article", "#/compose?type=recipe", "#/compose?type=highlight", "#/song", "#/episode"])
  for (const k of kinds.filter(k => !["song", "episode"].includes(k.id))) assert.equal(composeType(k.href), k.id, `${k.href} opens Compose as ${k.id}`)
  assert.ok(kinds.every(k => typeof k.icon === "string" && k.icon.length), "every kind has an icon")
  assert.equal(new Set(kinds.map(k => k.icon)).size, kinds.length, "and no two share one")
  assert.deepEqual(fanKinds([["highlight", "Highlight"], ["zap", "Zap"], ["note", "Note"]]).map(k => k.id), ["note", "highlight", "zap"], "a kind the fan doesn't name goes last")
})

test("a quarter circle: the first straight up, the last straight left, evenly apart, all on the radius", () => {
  const s = fanSpots(fanKinds().length)
  assert.ok(near(s[0].x, 0) && near(s[0].y, -FAN_RADIUS), JSON.stringify(s[0]))
  assert.ok(near(s.at(-1).x, -FAN_RADIUS) && near(s.at(-1).y, 0), JSON.stringify(s.at(-1)))
  for (const p of s) assert.ok(Math.abs(Math.hypot(p.x, p.y) - FAN_RADIUS) < 0.2)
  const gaps = s.slice(1).map((p, i) => Math.hypot(p.x - s[i].x, p.y - s[i].y))
  assert.ok(gaps.every(g => Math.abs(g - gaps[0]) < 0.3), `even: ${gaps}`)
  assert.ok(gaps[0] >= 56, `room for a 50 px bubble and its name: ${gaps[0]}`)
  assert.ok(s.every(p => p.x <= 0 && p.y <= 0), "never right of or below the button (the screen edge and the tab bar)")
  assert.deepEqual(fanSpots(1), [{ x: 0, y: -FAN_RADIUS }])
})

test("the slide's direction picks: up is Note, left is Highlight, between is between", () => {
  assert.deepEqual([0, 1, 2, 3, 4, 5, 6].map(i => fanKinds()[i].id), ["note", "poll", "article", "recipe", "highlight", "song", "episode"])
  const at = deg => fanIndexAt(-Math.sin(deg * Math.PI / 180) * 100, -Math.cos(deg * Math.PI / 180) * 100, 5)
  assert.deepEqual([0, 22.5, 45, 67.5, 90].map(at), [0, 1, 2, 3, 4])
  assert.equal(at(10), 0); assert.equal(at(12), 1); assert.equal(at(80), 4)
  assert.equal(at(-15), 0, "a little right of straight up is still Note")
  assert.equal(at(100), 4, "a little below level is still Highlight")
  assert.equal(at(-40), -1, "well to the right: nothing")
  assert.equal(at(160), -1, "down: nothing")
})

test("nothing is marked right by the button; past it the direction picks from any distance (Logen 2026-12-08)", () => {
  assert.equal(fanIndexAt(0, -(FAN_DEAD_PX - 1), 5), -1, "still on the button")
  assert.equal(fanIndexAt(0, -(FAN_DEAD_PX + 1), 5), 0)
  assert.equal(fanIndexAt(0, -(FAN_RADIUS * 4), 5), 0, "a flick far past the circle still picks")
  assert.equal(fanIndexAt(-FAN_RADIUS * 4, 0, 5), 4)
  assert.equal(fanIndexAt(0, 120, 5), -1, "sliding back down")
  assert.equal(fanIndexAt(0, -100, 0), -1, "no kinds")
})

test("fanItemAt hands holdHandlers the item element, or null", () => {
  const items = ["n", "p", "a", "r", "h"]
  const c = { x: 300, y: 700 }
  assert.equal(fanItemAt(300, 550, c, items), "n")
  assert.equal(fanItemAt(150, 700, c, items), "h")
  assert.equal(fanItemAt(300, 690, c, items), null)
  assert.equal(fanItemAt(300, 550, null, items), null, "button gone")
})

// The gesture end to end through the dock's holdHandlers, with fanItemAt as its hit test.
const fakeTimers = () => {
  let next = 1, pending = new Map()
  return {
    setTimeout: (fn, ms) => { pending.set(next, { fn, ms }); return next++ },
    clearTimeout: id => pending.delete(id),
    run: () => { const all = [...pending.values()]; pending.clear(); all.forEach(t => t.fn()); return all.map(t => t.ms) },
  }
}
const ev = (o = {}) => ({ button: 0, clientX: 300, clientY: 700, prevented: false, stopped: false, preventDefault() { this.prevented = true }, stopPropagation() { this.stopped = true }, ...o })
const fakeItem = id => {
  const classes = new Set()
  return { id, clicks: 0, click() { this.clicks++ }, classList: { add: c => classes.add(c), remove: c => classes.delete(c) }, marked: () => classes.has("held-over") }
}
const gesture = () => {
  const timers = fakeTimers(), clock = { t: 0 }
  const items = fanKinds().map(k => fakeItem(k.id))
  const state = { open: 0, dismissed: 0 }
  const h = holdHandlers(() => state.open++, { onDismiss: () => state.dismissed++, timers, now: () => clock.t, findRow: (x, y) => fanItemAt(x, y, { x: 300, y: 700 }, items) })
  return { h, timers, clock, items, state }
}

test("swipe up from Post and let go: Note's composer, marked on the way", () => {
  const { h, items, state } = gesture()
  h.onPointerDown(ev())
  h.onPointerMove(ev({ clientY: 690 }))
  assert.equal(state.open, 1, "a slide opens the fan at once")
  h.onPointerMove(ev({ clientY: 560 }))
  assert.ok(items[0].marked())
  h.onPointerUp(ev({ clientY: 560 }))
  assert.equal(items[0].clicks, 1)
  assert.ok(!items[0].marked(), "mark cleared")
  assert.deepEqual(items.slice(1).map(i => i.clicks), [0, 0, 0, 0, 0, 0])
})

test("hold, slide round to Recipe, let go: Recipe", () => {
  const { h, timers, clock, items, state } = gesture()
  h.onPointerDown(ev())
  assert.deepEqual(timers.run(), [HOLD_MS])
  assert.equal(state.open, 1)
  h.onPointerMove(ev({ clientX: 300 - 106, clientY: 700 - 106 })) // 45 degrees round (fourth of seven)
  assert.ok(items[3].marked() && !items[0].marked())
  clock.t = 900
  h.onPointerUp(ev({ clientX: 300 - 106, clientY: 700 - 106 }))
  assert.equal(items[3].id, "recipe")
  assert.equal(items[3].clicks, 1)
})

test("a quick tap is still Compose: the fan never opens and the click goes through", () => {
  const { h, clock, items, state } = gesture()
  h.onPointerDown(ev())
  clock.t = 60
  h.onPointerUp(ev())
  assert.equal(state.open, 0)
  const click = ev()
  h.onClickCapture(click)
  assert.equal(click.prevented, false, "the link's click goes on to #/compose")
  assert.ok(items.every(i => i.clicks === 0))
})

test("slide out and let go off the fan: it closes, nothing picked", () => {
  const { h, items, state } = gesture()
  h.onPointerDown(ev())
  h.onPointerMove(ev({ clientY: 560 }))
  h.onPointerMove(ev({ clientX: 360, clientY: 760 })) // down and right, off the arc
  h.onPointerUp(ev({ clientX: 360, clientY: 760 }))
  assert.equal(state.dismissed, 1)
  assert.ok(items.every(i => i.clicks === 0 && !i.marked()))
})

test("a still hold let go on the button leaves the fan up, and its click doesn't open Compose", () => {
  const { h, timers, clock, state } = gesture()
  h.onPointerDown(ev())
  timers.run()
  clock.t = TAP_GRACE_MS + 100
  h.onPointerUp(ev())
  assert.equal(state.dismissed, 0)
  const click = ev()
  h.onClickCapture(click)
  assert.ok(click.prevented && click.stopped)
})

test("the Post button wears the gesture: a menu button that doesn't drag, its fan on <body>", () => {
  const bar = src("components/TabBar.jsx"), fan = src("components/PostFan.jsx"), css = readFileSync(new URL("../src/styles/post-fan.css", import.meta.url), "utf8")
  assert.match(bar, /<a class=\{open \? "post-button fan-open" : "post-button"\} href=\{href\} \{\.\.\.holdProps\}>/)
  assert.match(bar, /const href = composeHrefFor\("note", useComposeRelays\(\)\)/)
  assert.match(fan, /draggable: false, "aria-haspopup": "menu"/)
  assert.match(fan, /createPortal\(list, document\.body\)/)
  assert.match(fan, /role="menu" aria-label="New post"/)
  assert.match(css, /a\.post-button \{[^}]*touch-action: none/, "a slide up doesn't scroll the page")
  assert.match(css, /prefers-reduced-motion/)
})

test("open and close are gentle: scrim fades both ways, kinds bloom out staggered and fold back in reverse", () => {
  const fan = src("components/PostFan.jsx"), css = readFileSync(new URL("../src/styles/post-fan.css", import.meta.url), "utf8")
  assert.match(css, /\.post-fan-scrim \{[^}]*animation: post-fan-fade \.22s ease-in-out/)
  assert.match(css, /\.post-fan-scrim\.closing \{[^}]*opacity: 0;[^}]*animation: post-fan-unfade \.22s/)
  assert.match(css, /animation-delay: calc\(var\(--i\) \* 30ms\)/, "out one after another, Note first")
  assert.match(css, /animation-delay: calc\(\(var\(--n\) - 1 - var\(--i\)\) \* 20ms\)/, "back in reverse")
  assert.match(css, /held-over \.post-fan-bubble \{[^}]*translate: 0 -6px/, "the marked kind lifts")
  assert.match(css, /fan-open \.post-fan-glyph-open \{ opacity: 1; rotate: 45deg; \}/, "+ turns to x")
  assert.doesNotMatch(css.replace(/\/\*[\s\S]*?\*\//g, ""), /transform:\s*(?!\s|none)/, "translate/scale/rotate only, never transform (app.css button:active)")
  // The fold fits in the time the fan stays drawn after it closes: 160 ms + 5 × 20 ms of stagger, and the 220 ms scrim.
  assert.ok(FAN_CLOSE_MS >= 160 + 5 * 20 && FAN_CLOSE_MS >= 220 && FAN_CLOSE_MS <= 320)
  assert.match(fan, /closing=\{!at\}/)
  // A cancelled pointer (scroll, system gesture) shuts the fan, so it can't stay up with the page dimmed.
  assert.match(fan, /onPointerCancel: e => \{ h\.onPointerCancel\(e\); setAt\(null\) \}/)
})
