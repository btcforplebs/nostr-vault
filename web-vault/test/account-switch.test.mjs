// Switch Account from the avatar (iPhone BottomTabBar accountSwitchButton): a 120 ms hold or a 6 px slide opens it, as
// on the phones, so does a right-click or the context-menu key; a quick tap or a secondary button doesn't; sliding onto
// a row and letting go picks it; the click ending a hold doesn't follow the link. The sidebar names the real sign-in kind, not "Owner key" for every signer.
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
const { holdHandlers, HOLD_MS, SLIDE_OPEN_PX, TAP_GRACE_MS } = await import("../src/components/AccountSwitch.jsx")

const fakeTimers = () => {
  let next = 1, pending = new Map()
  return {
    setTimeout: (fn, ms) => { pending.set(next, { fn, ms }); return next++ },
    clearTimeout: id => pending.delete(id),
    run: () => { const all = [...pending.values()]; pending.clear(); all.forEach(t => t.fn()); return all.map(t => t.ms) },
  }
}
const ev = (o = {}) => ({ button: 0, clientX: 10, clientY: 10, prevented: false, stopped: false, preventDefault() { this.prevented = true }, stopPropagation() { this.stopped = true }, ...o })

const clock = () => { const c = { t: 0, now: () => c.t }; return c }
const fakeRow = name => {
  const classes = new Set()
  return { name, clicks: 0, click() { this.clicks++ }, classList: { add: c => classes.add(c), remove: c => classes.delete(c) }, marked: () => classes.has("held-over") }
}

test("a still hold opens the menu after the phones' 120 ms, and its click doesn't follow the link", () => {
  const timers = fakeTimers(), c = clock()
  let opened = 0, dismissed = 0
  const h = holdHandlers(() => opened++, { onDismiss: () => dismissed++, timers, now: c.now, findRow: () => null })
  h.onPointerDown(ev())
  assert.deepEqual(timers.run(), [HOLD_MS])
  assert.equal(HOLD_MS, 120)
  assert.equal(opened, 1)
  c.t = TAP_GRACE_MS + 50
  h.onPointerUp(ev())
  assert.equal(dismissed, 0, "a long still hold leaves the menu up for a tap on a row")
  const click = ev()
  h.onClickCapture(click)
  assert.equal(click.prevented && click.stopped, true)
  const next = ev()
  h.onClickCapture(next)
  assert.equal(next.prevented, false, "only the click that ended the hold")
})

test("a slide of more than 6 px opens it at once, before the hold", () => {
  const timers = fakeTimers()
  let opened = 0
  const h = holdHandlers(() => opened++, { timers, findRow: () => null })
  h.onPointerDown(ev())
  h.onPointerMove(ev({ clientX: 10 + SLIDE_OPEN_PX }))
  assert.equal(opened, 0, "inside the slide threshold")
  h.onPointerMove(ev({ clientY: 10 - SLIDE_OPEN_PX - 1 }))
  assert.equal(opened, 1)
  assert.deepEqual(timers.run(), [], "the hold timer is gone, so it doesn't open twice")
  assert.equal(opened, 1)
})

test("press, slide onto a row, let go: that row is picked and marked on the way", () => {
  const timers = fakeTimers(), c = clock()
  const a = fakeRow("a"), b = fakeRow("b")
  const under = ({ y }) => (y < -100 ? b : y < -50 ? a : null)
  let dismissed = 0
  const h = holdHandlers(() => {}, { onDismiss: () => dismissed++, timers, now: c.now, findRow: (x, y) => under({ x, y }) })
  h.onPointerDown(ev())
  h.onPointerMove(ev({ clientY: 0 }))
  h.onPointerMove(ev({ clientY: -60 }))
  assert.equal(a.marked(), true)
  h.onPointerMove(ev({ clientY: -120 }))
  assert.equal(a.marked(), false)
  assert.equal(b.marked(), true)
  c.t = 80
  h.onPointerUp(ev({ clientY: -120 }))
  assert.equal(b.clicks, 1, "even a fast slide picks")
  assert.equal(a.clicks, 0)
  assert.equal(b.marked(), false, "the mark is cleared on release")
  assert.equal(dismissed, 0, "picking closes it, not the dismiss")
  const click = ev()
  h.onClickCapture(click)
  assert.equal(click.prevented, true, "the avatar's own click doesn't also follow the link")
})

test("a slide let go over no row closes the menu and picks nothing", () => {
  const timers = fakeTimers(), c = clock()
  const a = fakeRow("a")
  let dismissed = 0
  const h = holdHandlers(() => {}, { onDismiss: () => dismissed++, timers, now: c.now, findRow: (x, y) => (y < -50 ? a : null) })
  h.onPointerDown(ev())
  h.onPointerMove(ev({ clientY: -60 }))
  h.onPointerMove(ev({ clientX: 200, clientY: 0 }))
  c.t = 900
  h.onPointerUp(ev({ clientX: 200, clientY: 0 }))
  assert.equal(a.clicks, 0)
  assert.equal(dismissed, 1)
})

test("a quick tap opens nothing; a tap slower than the hold still taps; a secondary button opens nothing", () => {
  const timers = fakeTimers(), c = clock()
  let opened = 0, dismissed = 0
  const h = holdHandlers(() => opened++, { onDismiss: () => dismissed++, timers, now: c.now, findRow: () => null })
  h.onPointerDown(ev()); c.t = 60; h.onPointerUp(ev()); timers.run()
  assert.equal(opened, 0)
  const click = ev()
  h.onClickCapture(click)
  assert.equal(click.prevented, false)
  c.t = 0
  h.onPointerDown(ev()); timers.run(); c.t = 180; h.onPointerUp(ev())
  assert.equal(opened, 1)
  assert.equal(dismissed, 1, "the menu that opened under a slow tap closes again")
  const slowClick = ev()
  h.onClickCapture(slowClick)
  assert.equal(slowClick.prevented, false, "and the tap goes through")
  h.onPointerDown(ev({ button: 2 })); timers.run()
  assert.equal(opened, 1)
  h.onPointerDown(ev()); h.onPointerMove(ev({ clientX: 13, clientY: 13 })); timers.run()
  assert.equal(opened, 2, "a wobble inside the slide threshold is still a hold")
})

test("a right-click or the context-menu key opens it at once, without the browser's menu", () => {
  let opened = 0
  const h = holdHandlers(() => opened++, { timers: fakeTimers() })
  const e = ev()
  h.onContextMenu(e)
  assert.equal(opened, 1)
  assert.equal(e.prevented, true)
})

test("the sidebar names the sign-in kind; the tab bar's avatars carry the hold", () => {
  const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
  assert.doesNotMatch(src("desktop/Sidebar.jsx"), /Owner key/)
  assert.match(src("desktop/Sidebar.jsx"), /signer\?\.readOnly \? "Read-only" : methodLabel\(session\)/)
  const bar = src("components/TabBar.jsx")
  assert.match(bar, /id === "profile" \? \{ \.\.\.holdProps/)
  assert.match(bar, /class="fold-avatar tab-avatar-hold"[^>]*\{\.\.\.holdProps\}/)
  // The tab bar blurs what's behind it, so anything fixed inside it is placed and clipped by it: the menu leaves it.
  assert.match(src("styles/tabbar.css"), /\.tabbar \{[^}]*backdrop-filter[^}]*\}/s)
  assert.match(src("components/AccountSwitch.jsx"), /place === "above" && [^\n]*createPortal\(list, document\.body\)/)
})
