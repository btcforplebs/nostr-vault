// The motion engine (src/components/motion.js) and what runs on it: one move per object, the reader's finger stops a
// scroll, Reduce Motion travels nowhere, the CSS speeds are the script's, and the Feed's and the thread's tap rules
// (Logen 2026-12-22: the Feed's tapped reply to the top, the thread's to the centre).
import test, { beforeEach, afterEach } from "node:test"
import assert from "node:assert/strict"
import { readFileSync, readdirSync } from "node:fs"
import { MOVE, POP, move, moving, scrollMove, scrollToTop, springLeft, springTime, stopMove } from "../src/components/motion.js"
import { partAt, partGap } from "../src/components/feed-morph.js"
import { centreLine, inShownThread, threadKey, threadShown } from "../src/components/thread-tap.js"
import { holdSpot } from "../src/components/feed-stay.js"

const read = p => readFileSync(new URL(`../${p}`, import.meta.url), "utf8")
const realNow = performance.now
let clock, queue, listeners, still
beforeEach(() => {
  clock = 0; queue = new Map(); listeners = new Map(); still = false
  let n = 0
  performance.now = () => clock
  globalThis.requestAnimationFrame = f => { queue.set(++n, f); return n }
  globalThis.cancelAnimationFrame = id => queue.delete(id)
  globalThis.addEventListener = (k, f) => listeners.set(k, f)
  globalThis.removeEventListener = (k, f) => { if (listeners.get(k) === f) listeners.delete(k) }
  globalThis.matchMedia = () => ({ matches: still })
})
afterEach(() => {
  frames() // a move left running would keep its frame, and the next test's would wait for it
  performance.now = realNow
  for (const k of ["requestAnimationFrame", "cancelAnimationFrame", "addEventListener", "removeEventListener", "matchMedia"]) delete globalThis[k]
})
/** Runs `n` frames, 16 ms apart; all of them when `n` is left out. */
const frames = (n = 200) => { for (; n > 0 && queue.size; n--) { clock += 16; const now = [...queue.values()]; queue.clear(); now.forEach(f => f()) } }
/** A pane `y` px down, scrolling as an element does: never past either end. */
const pane = (y, max = 10000) => ({ scrollTop: y, calls: [], scrollBy({ top, behavior }) { this.calls.push(behavior); this.scrollTop = Math.min(max, Math.max(0, this.scrollTop + top)) } })

test("Move is the feed tap's spring, .36/.92: home in under half a second, with no overshoot to see", () => {
  assert.deepEqual(MOVE, { response: 0.36, damping: 0.92 })
  const seen = []
  let done = null
  move({}, left => seen.push(left), { onEnd: f => { done = f } })
  assert.deepEqual(seen, [1], "the first frame is drawn at once, before the browser paints")
  frames()
  assert.equal(seen.at(-1), 0, "it ends exactly there")
  assert.ok(Math.min(...seen) > -0.002)
  assert.ok(clock < 500, `${clock} ms`)
  assert.equal(done, true)
})

test("a new move on the same object replaces the old one; another object's goes on", () => {
  const a = {}, b = {}, log = []
  move(a, () => log.push("a1"), { onEnd: f => log.push(`a1 ${f}`) })
  move(b, () => log.push("b"))
  frames(2)
  move(a, () => log.push("a2"))
  log.length = 0
  frames(3)
  assert.ok(!log.includes("a1"), "never two moves on one object")
  assert.ok(log.includes("a2") && log.includes("b"))
  assert.equal(moving(a), true)
  frames()
  assert.equal(moving(a), false)
})

test("the replaced move is told it was stopped, once", () => {
  const a = {}, ends = []
  move(a, () => {}, { onEnd: f => ends.push(f) })
  move(a, () => {})
  stopMove(a); stopMove(a)
  assert.deepEqual(ends, [false])
})

for (const touch of ["touchstart", "wheel", "keydown", "mousedown", "hashchange"]) test(`${touch} stops a scroll where it is, and nothing starts it again`, () => {
  const p = pane(3000)
  scrollToTop(p)
  frames(6)
  const y = p.scrollTop
  assert.ok(y > 0 && y < 3000)
  listeners.get(touch)()
  frames()
  assert.equal(p.scrollTop, y)
  assert.equal(moving(p), false)
  assert.equal(listeners.size, 0, "its listeners go with it")
})

test("the bars and a post's sizes aren't a scroll: a finger on the page doesn't freeze them halfway", () => {
  let last
  move({}, left => { last = left })
  assert.equal(listeners.size, 0)
  frames()
  assert.equal(last, 0)
})

test("Reduce Motion: a jump to the top is one step, no frames", () => {
  still = true
  const p = pane(3000)
  scrollToTop(p)
  assert.equal(p.scrollTop, 0)
  assert.equal(p.calls.length, 1)
  assert.equal(queue.size, 0)
})

test("a long jump ends at the top, with no snap at the end", () => {
  const p = pane(90000, 90000), ys = []
  scrollToTop(p)
  while (queue.size) { frames(1); ys.push(p.scrollTop) }
  assert.equal(ys.at(-1), 0)
  assert.ok(ys.at(-2) < 2, `${ys.at(-2)} px left for the last frame`)
  assert.ok(p.calls.every(b => b === "instant"), "never the browser's own smooth scroll under ours")
})

test("a post growing above on the way doesn't move where the scroll ends, or make it turn back", () => {
  const p = pane(1000)
  let at = 1600 // the target's place in the list
  const tops = []
  scrollMove(p, () => at - p.scrollTop - 70)
  for (let i = 0; queue.size; i++) { if (i === 5) at += 400; frames(1); tops.push(at - p.scrollTop) }
  assert.ok(Math.abs(tops.at(-1) - 70) < 0.2, `${tops.at(-1)}`)
  for (let i = 1; i < tops.length; i++) assert.ok(tops[i] <= tops[i - 1] + 0.2, `turned back at frame ${i}`)
})

test("`from`: after the redraw the post is first put where it was tapped, then travels", () => {
  const p = pane(1000)
  scrollMove(p, () => 1200 - p.scrollTop - 70, { from: 430 }) // redrawn at 200, tapped at 500, the line at 70
  assert.equal(1200 - p.scrollTop, 500)
  frames()
  assert.ok(Math.abs(1200 - p.scrollTop - 70) < 0.2)
})

test("one frame for everything: a scroll never ends before sizes that started first, even with one late frame", () => {
  const p = pane(1000), log = []
  let grown = 0
  move({}, left => { grown = 300 * (1 - left); log.push("sizes") })
  scrollMove(p, () => { log.push("scroll"); return 1500 + grown - p.scrollTop - 70 })
  frames(3)
  assert.equal(queue.size, 1, "one frame callback, however many moves")
  clock += 5000 // the browser gave no frames for a while
  log.length = 0
  frames()
  assert.deepEqual(log, ["sizes", "scroll"])
  assert.ok(Math.abs(1800 - p.scrollTop - 70) < 0.2, `${1800 - p.scrollTop}`)
})

test("a move that throws ends, and the others go on", () => {
  const bad = {}
  let last
  move(bad, left => { if (left < 1) throw new Error("x") })
  move({}, left => { last = left })
  assert.throws(() => frames(1), /x/)
  assert.equal(moving(bad), false)
  frames()
  assert.equal(last, 0)
})

test("the target gone mid-move: the scroll stops", () => {
  const p = pane(1000)
  let gone = false
  scrollMove(p, () => (gone ? null : 500))
  frames(2); gone = true; frames(1)
  assert.equal(moving(p), false)
})

test("new posts landing during a move don't pin the list against it", () => {
  const p = pane(1000), card = { isConnected: true, getBoundingClientRect: () => ({ top: 300, bottom: 400 }) }
  scrollToTop(p)
  const n = p.calls.length
  holdSpot({ querySelector: () => card }, p, { id: "a", top: 0 })()
  assert.equal(p.calls.length, n)
})

test("the CSS speeds are the engine's: --move and --pop are its springs", () => {
  const css = read("src/styles/tokens.css")
  for (const [name, spring] of [["move", MOVE], ["pop", POP]]) {
    const [, ms, list] = css.match(new RegExp(`--${name}: (\\d+)ms linear\\(([^)]*)\\)`))
    const at = list.split(",").map(Number)
    assert.ok(Math.abs(ms / 1000 - springTime(spring)) < 0.01, `--${name} ${ms}ms`)
    at.slice(0, -1).forEach((v, i) => assert.ok(Math.abs(v - (1 - springLeft(i / (at.length - 1) * ms / 1000, spring))) < 0.002, `--${name} point ${i}`))
    assert.equal(at.at(-1), 1)
  }
  for (const t of ["press", "fade", "loop"]) assert.match(css, new RegExp(`--${t}: \\d+ms ease-in-out;`))
})

// The sheets' rules with the reduced-motion blocks they sit in. A loop is fine inside `no-preference`, or turned off by
// a `reduce` rule naming the same selector.
const blocks = (css, want) => {
  const out = []
  for (const m of css.matchAll(new RegExp(`@media \\(prefers-reduced-motion: ${want}\\) \\{`, "g"))) {
    let i = m.index + m[0].length, depth = 1
    const from = i
    for (; depth; i++) depth += css[i] === "{" ? 1 : css[i] === "}" ? -1 : 0
    out.push([m.index, i, css.slice(from, i - 1)])
  }
  return out
}
const loops = src => {
  let css = src.replace(/\/\*[\s\S]*?\*\//g, "")
  for (const [a, b] of blocks(css, "no-preference").reverse()) css = css.slice(0, a) + css.slice(b)
  const off = blocks(css, "reduce").map(b => b[2]).join("\n")
  const stopped = [...off.matchAll(/([^{}]+)\{[^}]*animation: none/g)].flatMap(m => m[1].split(",").map(s => s.trim()))
  return [...css.matchAll(/([^{}]+)\{[^}]*animation:[^;}]*infinite/g)].map(m => m[1].trim().split("\n").at(-1).trim()).filter(sel => !stopped.includes(sel))
}
test("Reduce Motion: no endless loop in any sheet goes on", () => {
  assert.deepEqual(loops(".a { animation: spin 1s infinite; }"), [".a"], "the check sees a bare loop")
  assert.deepEqual(loops(".a { animation: spin 1s infinite; } @media (prefers-reduced-motion: reduce) { .a { animation: none; } }"), [])
  for (const f of readdirSync(new URL("../src/styles/", import.meta.url)).filter(f => f.endsWith(".css"))) assert.deepEqual(loops(read(`src/styles/${f}`)), [], f)
  assert.deepEqual(loops(read("napplets/dashboard/index.html")), [])
})

test("every scripted scroll of the page goes through the engine: nothing asks the browser for a smooth one", () => {
  const files = readdirSync(new URL("../src/", import.meta.url), { recursive: true }).filter(f => /\.jsx?$/.test(f) && !f.includes("vendor"))
  const own = files.filter(f => /behavior:[^}\n]*"smooth"/.test(read(`src/${f}`)))
  assert.deepEqual(own, ["components/pager.js"], "the photo pager only: it snaps to pages, and checks Reduce Motion itself")
})

test("a part opens from exactly where and how big it was, and ends with no transform", () => {
  const old = { x: 300, y: 6, w: 50, h: 50, font: 13 }, now = { x: 50, y: 190, w: 200, h: 200, font: 17 }
  const gap = partGap("media", old, now)
  assert.equal(partAt(gap, 1), `translate(250px, -184px) scale(0.25)`)
  assert.equal(partAt(gap, 0), "")
  assert.equal(partGap("text", old, now).scale, 13 / 17, "text by its size, not its width")
  assert.equal(partGap("face", now, now), null)
  assert.equal(partGap("media", old, { ...now, h: 0 }), null, "a photo with no height yet has nothing to grow into")
})

test("a photo inside the moving text goes its own way: the text's move is taken back out", () => {
  const text = { dx: 10, dy: -20, scale: 0.75 }, photo = { dx: 250, dy: -184, scale: 0.2 }, inside = { gap: text, x: 4, y: 120 }
  for (const left of [1, 0.6, 0.1]) {
    const [x, y, k] = partAt(photo, left, inside).match(/-?[\d.]+(e-?\d+)?/g).map(Number)
    const s = 1 + (text.scale - 1) * left
    // On screen: the text's move, then its scale over the photo's place in it.
    assert.ok(Math.abs(text.dx * left + s * (inside.x + x) - (inside.x + photo.dx * left)) < 1e-6)
    assert.ok(Math.abs(text.dy * left + s * (inside.y + y) - (inside.y + photo.dy * left)) < 1e-6)
    assert.ok(Math.abs(s * k - (1 + (photo.scale - 1) * left)) < 1e-6)
  }
})

test("the thread's tapped reply goes to the centre; one too tall for that has its top on the tap line", () => {
  assert.equal(centreLine(200, 70, 770), 320)
  assert.equal(centreLine(700, 70, 770), 70)
  assert.equal(centreLine(2000, 70, 770), 70)
})

test("the screen stays for a tap inside one thread, and is a new one for any other post, or once it was left", () => {
  assert.equal(threadKey("root"), "root")
  threadShown(["root", "r1", "r2"])
  assert.equal(threadKey("r1"), "root")
  assert.equal(threadKey("r2"), "root")
  assert.equal(threadKey("root"), "root", "and Back")
  assert.equal(inShownThread("r2"), true)
  assert.equal(inShownThread("other"), false)
  assert.equal(threadKey("other"), "other")
  threadShown([])
  assert.equal(threadKey("r1"), "r1")
})

test("every place that draws the thread keeps it for a tap inside it: the phone, the desktop pane, a guest", () => {
  assert.match(read("main.jsx"), /<ThreadScreen key=\{threadKey\(arg\)\}/)
  assert.match(read("src/guest/GuestApp.jsx"), /<ThreadScreen key=\{threadKey\(id\)\}/)
  const desk = read("src/desktop/DesktopShell.jsx")
  assert.match(desk, /<ThreadPane key=\{napplets \? "reader" : threadKey\(note\)\}/)
  assert.match(desk, /<ComposeScreen key=\{id\}/, "the reply box starts over for each post: a draft is for the post it was written to")
})
