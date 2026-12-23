// The phone's scroll-linked fold (src/components/chrome-fold.js), against the iPhone's rules (ChromeCollapse.swift,
// ScrollChromeModifier.swift): 1:1 with the finger over 60px, never past offset/60, settles to the nearer end, a fast
// fling commits, a jump to the top shows the bars; and the desktop layout is left alone (styles/chrome-fold.css).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { foldTracker, startChromeFold, unfold, DISTANCE } from "../src/components/chrome-fold.js"

const track = () => {
  const calls = []
  const t = foldTracker((p, animated) => calls.push({ p, animated }))
  return { t, calls }
}
// A drag from `from` to `to` in `steps` scroll events `ms` apart, finger down the whole time.
function drag(t, from, to, { steps = 10, ms = 50, t0 = 0, release = true } = {}) {
  t.onTouch(true)
  for (let i = 0; i <= steps; i++) t.onScroll(from + (to - from) * i / steps, t0 + i * ms)
  if (release) t.onTouch(false)
  return t0 + steps * ms
}

const near = (a, b) => assert.ok(Math.abs(a - b) < 1e-9, `${a} != ${b}`)

test("the fold follows the finger 1:1 over one bar height, and back", () => {
  const { t } = track()
  t.onScroll(200, 0)
  drag(t, 200, 230, { release: false })
  near(t.progress, 30 / DISTANCE)
  drag(t, 230, 215, { t0: 1000, release: false })
  near(t.progress, 15 / DISTANCE)
})

test("near the top the bars can only fold partway, and settle back open", () => {
  const { t, calls } = track()
  t.onScroll(0, 0)
  drag(t, 0, 40, { ms: 200 }) // slow: no fling
  assert.ok(t.progress <= 40 / DISTANCE + 1e-9)
  t.idle()
  assert.equal(t.progress, 0)
  assert.equal(calls.at(-1).animated, true)
})

test("released past halfway it settles folded; short of halfway, open", () => {
  const a = track()
  a.t.onScroll(300, 0)
  drag(a.t, 300, 340, { ms: 200 })
  a.t.idle()
  assert.equal(a.t.progress, 1)
  const b = track()
  b.t.onScroll(300, 0)
  drag(b.t, 300, 320, { ms: 200 })
  b.t.idle()
  assert.equal(b.t.progress, 0)
})

test("a fast fling commits to its direction at once, and its deceleration no longer moves the bars", () => {
  const { t, calls } = track()
  t.onScroll(500, 0)
  const end = drag(t, 500, 510, { steps: 2, ms: 10 }) // 1000 px/s down
  assert.equal(t.progress, 1)
  assert.equal(calls.at(-1).animated, true)
  t.onScroll(505, end + 16) // the fling's own movement, even backwards, does nothing
  assert.equal(t.progress, 1)
  const up = drag(t, 505, 495, { steps: 2, ms: 10, t0: end + 500 })
  assert.equal(t.progress, 0)
  t.onScroll(520, up + 16)
  assert.equal(t.progress, 0)
})

test("a scroll nobody's finger made (back to the top, a jump) shows the bars as the top comes near", () => {
  const { t } = track()
  t.onScroll(400, 0)
  drag(t, 400, 500, { ms: 200 }); t.idle()
  assert.equal(t.progress, 1)
  t.onScroll(400, 5000)
  assert.equal(t.progress, 1) // far from the top, a programmatic scroll leaves them
  t.onScroll(30, 5016)
  assert.ok(Math.abs(t.progress - 0.5) < 1e-9)
  t.onScroll(0, 5032)
  assert.equal(t.progress, 0)
})

test("reset opens the bars, animated", () => {
  const { t, calls } = track()
  t.onScroll(400, 0)
  drag(t, 400, 500, { ms: 200 }); t.idle()
  t.reset()
  assert.equal(t.progress, 0)
  assert.deepEqual(calls.at(-1), { p: 0, animated: true })
})

test("a tap on a post brings the bars back, and the scroll it starts doesn't fold them", () => {
  const { t } = track()
  t.onScroll(400, 0)
  drag(t, 400, 500, { ms: 200 }); t.idle()
  t.onTouch(true); t.onTouch(false) // the tap
  t.reset()
  for (let y = 500; y <= 900; y += 40) t.onScroll(y, 10000 + y)
  assert.equal(t.progress, 0)
})

test("a finger on bars still springing takes them from where they are drawn, not from where they were going", () => {
  const { t } = track()
  t.onScroll(400, 0)
  drag(t, 400, 500, { ms: 200 }); t.idle()
  t.reset() // on their way back from folded
  t.grab(0.6)
  t.onTouch(true)
  t.onScroll(494, 9000)
  near(t.progress, 0.6 - 6 / DISTANCE)
})

test("start marks <html>, folds on a drag, and stop puts everything back", () => {
  const listeners = {}
  const props = {}
  const root = { dataset: {}, scrollHeight: 5000, style: { setProperty: (k, v) => { props[k] = v }, getPropertyValue: k => props[k] ?? "", removeProperty: k => { delete props[k] } } }
  const win = {
    document: { documentElement: root }, innerHeight: 800, scrollY: 1000,
    addEventListener: (k, f) => { listeners[k] = f }, removeEventListener: k => { delete listeners[k] },
    matchMedia: () => ({ matches: true }),
  }
  const stop = startChromeFold(win)
  assert.equal(root.dataset.fold, "open")
  assert.equal(props["--fold"], "0")
  listeners.touchstart({ touches: [{}] })
  win.scrollY = 1045; listeners.scroll()
  assert.equal(props["--fold"], "0.75")
  assert.equal(root.dataset.fold, "folded")
  // The spring back is told to the bars alone: on <html> it would restyle every post, each frame.
  const bar = {}, raf = globalThis.requestAnimationFrame
  let next = null
  globalThis.requestAnimationFrame = f => { next = f; return 1 }
  globalThis.cancelAnimationFrame ??= () => {}
  root.querySelectorAll = () => [{ style: { setProperty: (k, v) => { bar[k] = v }, removeProperty: k => { delete bar[k] } } }]
  unfold()
  assert.deepEqual([props["--fold"], bar["--fold"]], ["0.75", "0.75"], "starts from where it is drawn")
  const real = performance.now, t0 = real.call(performance)
  performance.now = () => t0 + 60
  next()
  assert.equal(props["--fold"], "0.75")
  assert.ok(bar["--fold"] > 0 && bar["--fold"] < 0.75, bar["--fold"])
  performance.now = () => t0 + 5000
  next(); next()
  performance.now = real; globalThis.requestAnimationFrame = raf
  assert.deepEqual([props["--fold"], bar["--fold"]], ["0", undefined], "then on <html>, for bars drawn later")
  stop()
  assert.equal(root.dataset.fold, undefined)
  assert.equal(props["--fold"], undefined)
  assert.deepEqual(Object.keys(listeners), [])
})

test("the desktop layout is untouched: every feed-bar rule needs html[data-fold], which only the phone layout sets", () => {
  const css = readFileSync(new URL("../src/styles/chrome-fold.css", import.meta.url), "utf8").replace(/\/\*[\s\S]*?\*\//g, "")
  for (const rule of css.split("}").map(r => r.trim()).filter(r => /feed-/.test(r))) assert.match(rule, /^html\[data-fold/, rule)
  // With no --fold every derived value is the unfolded one.
  assert.match(css, /var\(--fold, 0\)/)
  assert.doesNotMatch(css, /var\(--fold\)/)
  // The folded toolbar slides right by its own width; the header clips it so the page stays as wide as the screen.
  assert.match(css, /html\[data-fold\] \.feed-head \{ overflow-x: clip; \}/)
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /mode === "phone" && session \? startChromeFold\(\)/)
})

test("Collapse Menu on Scroll off: scrolling leaves the bars full size; turning it off unfolds them (parity N6)", async () => {
  const { setFoldOn, foldOn } = await import("../src/components/chrome-fold.js")
  // Turning it off springs the bars back: frames run at once here (reduced motion), a second apart.
  let clock = 0
  const realNow = performance.now
  performance.now = () => clock
  const raf = globalThis.requestAnimationFrame, caf = globalThis.cancelAnimationFrame
  globalThis.requestAnimationFrame = f => { clock += 1000; f(clock); return 1 }
  globalThis.cancelAnimationFrame = () => {}
  const m = new Map(), storage = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) }
  assert.equal(foldOn(storage), true, "on by default: today's behaviour")
  const listeners = {}, props = {}
  const root = { dataset: {}, scrollHeight: 5000, style: { setProperty: (k, v) => { props[k] = v }, getPropertyValue: k => props[k] ?? "", removeProperty: k => { delete props[k] } } }
  const win = { document: { documentElement: root }, innerHeight: 800, scrollY: 1000, localStorage: storage,
    addEventListener: (k, f) => { listeners[k] = f }, removeEventListener: k => { delete listeners[k] }, matchMedia: () => ({ matches: true }) }
  const stop = startChromeFold(win)
  listeners.touchstart({ touches: [{}] }); win.scrollY = 1045; listeners.scroll()
  assert.equal(root.dataset.fold, "folded")
  setFoldOn(false, storage)
  assert.equal(foldOn(storage), false)
  assert.equal(root.dataset.fold, "open", "turning it off shows the bars at once")
  listeners.touchstart({ touches: [{}] }); win.scrollY = 1200; listeners.scroll(); listeners.touchend({ touches: [] })
  assert.equal(root.dataset.fold, "open", "off: a scroll doesn't fold them")
  stop()
  setFoldOn(true, storage)
  const off = startChromeFold({ ...win, localStorage: { getItem: () => "off", setItem() {} } })
  listeners.touchstart({ touches: [{}] }); win.scrollY = 1300; listeners.scroll()
  assert.equal(root.dataset.fold, "open", "a page that starts with it off never folds")
  off()
  globalThis.requestAnimationFrame = raf; globalThis.cancelAnimationFrame = caf; performance.now = realNow
})

test("Settings › Appearance has the switch, under Tab Bar, with the iPhone's (i)", () => {
  const page = readFileSync(new URL("../src/screens/settings/AppearancePage.jsx", import.meta.url), "utf8")
  assert.match(page, /<Section label="Tab Bar"[^>]*><CollapseMenuSwitch \/><\/Section>/)
  const sw = readFileSync(new URL("../src/components/CollapseMenuSwitch.jsx", import.meta.url), "utf8")
  assert.match(sw, /Collapse Menu on Scroll<SettingInfo topic="display\.tabBarAnimation" \/>/)
})
