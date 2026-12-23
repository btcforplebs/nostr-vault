// The Feed's tap (src/components/feed-morph.js), as Logen asked on his iPhone 2026-12-23: the words are in place at
// once, the card opens downward, the picture fades in at its own place, and the page scrolls once, never on the way.
import test, { beforeEach, afterEach } from "node:test"
import assert from "node:assert/strict"
import { feedLook, feedMove } from "../src/components/feed-morph.js"

const realNow = performance.now
let clock, queue, listeners
beforeEach(() => {
  clock = 0; queue = []; listeners = new Map()
  performance.now = () => clock
  Object.assign(globalThis, {
    innerHeight: 800, requestAnimationFrame: f => queue.push(f), cancelAnimationFrame: () => { queue = [] }, matchMedia: () => ({ matches: false }),
    addEventListener: (k, f) => listeners.set(k, f), removeEventListener: k => listeners.delete(k), getComputedStyle: () => ({ borderBottomLeftRadius: "18px" }),
  })
})
afterEach(() => { performance.now = realNow; for (const k of ["innerHeight", "requestAnimationFrame", "cancelAnimationFrame", "matchMedia", "addEventListener", "removeEventListener", "getComputedStyle"]) delete globalThis[k] })
const frame = () => { clock += 16; const now = queue; queue = []; now.forEach(f => f()) }

/** A list 1000 px down the page: card A (100 px), card B holding the post and a reply under it, card C. */
function list() {
  const pane = { scrollTop: 1000, calls: 0, scrollTo({ top }) { this.calls++; this.scrollTop = top } }
  const el = (cls, top, height, children = []) => {
    const e = { cls, top, height, children, style: {}, isConnected: true, classList: { contains: c => c === cls }, matches: () => false, querySelector: () => null }
    e.contains = x => x === e || children.some(c => c.contains(x))
    e.closest = () => main
    e.shift = () => Number(/, (-?[\d.]+)px/.exec(e.style.transform ?? "")?.[1] ?? 0) + (e.parent?.shift() ?? 0)
    e.getBoundingClientRect = () => ({ top: e.top - pane.scrollTop + e.shift(), height: e.height })
    children.forEach(c => { c.parent = e; c.parentElement = e })
    return e
  }
  const post = el("post", 1500, 60), reply = el("reply", 1560, 60), a = el("thread-card", 1388, 100), b = el("thread-card", 1500, 120, [post, reply]), c = el("thread-card", 1632, 100)
  const main = el("main", 1000, 5000, [a, b, c])
  const picture = { style: {} }
  /** The post opens: 300 px taller, with a picture. */
  const redraw = () => { post.height += 300; b.height += 300; reply.top += 300; c.top += 300; post.querySelector = () => picture }
  return { pane, post, reply, a, b, c, picture, redraw, all: [post, reply, a, b, c, picture] }
}
const cut = e => Number(/inset\(0 0 ([\d.]+)px/.exec(e.style.clipPath ?? "")?.[1] ?? 0)
const top = e => e.getBoundingClientRect().top

test("the post goes from where it was tapped to its spot: one scroll, never past it, everything else around it", () => {
  const l = list(), look = feedLook(l.post)
  l.redraw()
  feedMove(look, { el: l.post, pane: l.pane, to: 72 })
  assert.equal(l.pane.calls, 1)
  assert.equal(top(l.post), 500, "drawn where it was before the browser paints")
  let was = 500, seen = 0
  while (queue.length) {
    assert.ok(top(l.post) <= was + 0.02 && top(l.post) >= 72, `${top(l.post)}`)
    was = top(l.post); seen++
    const end = l.post.height - cut(l.post) + top(l.post)
    assert.ok(Math.abs(end - top(l.reply)) < 0.05, "the post ends where the reply starts: its buttons never lie over it")
    assert.ok(Math.abs(top(l.c) - (top(l.b) + l.b.height - cut(l.b)) - 12) < 0.05, "and the next card keeps its distance")
    assert.ok(Math.abs(top(l.b) - (top(l.a) + 100) - 12) < 0.05)
    assert.equal(l.picture.style.transform, undefined, "the picture doesn't travel")
    frame()
  }
  assert.ok(seen > 15 && seen < 32, `${seen} frames`)
  assert.equal(top(l.post), 72)
  assert.equal(l.pane.calls, 1, "no scroll on the way")
  for (const e of l.all) for (const v of Object.values(e.style)) assert.equal(v, "", "nothing left over")
})

test("the picture starts unseen and fades in", () => {
  const l = list(), look = feedLook(l.post), seen = []
  l.redraw()
  feedMove(look, { el: l.post, pane: l.pane, to: 72 })
  while (queue.length) { seen.push(Number(l.picture.style.opacity)); frame() }
  assert.equal(seen[0], 0)
  assert.ok(seen.at(-1) > 0.98)
  seen.forEach((v, i) => assert.ok(!i || v >= seen[i - 1]))
})

test("a finger holds the post where it is, and the sizes finish around it", () => {
  const l = list(), look = feedLook(l.post)
  l.redraw()
  feedMove(look, { el: l.post, pane: l.pane, to: 72 })
  for (let i = 0; i < 6; i++) frame()
  const at = top(l.post)
  assert.ok(at > 80 && at < 490)
  listeners.get("touchstart")()
  assert.ok(Math.abs(top(l.post) - at) < 0.05, `${top(l.post)} was ${at}`)
  while (queue.length) { frame(); assert.ok(Math.abs(top(l.post) - at) < 0.05, `${top(l.post)} was ${at}`) }
  assert.equal(l.pane.calls, 2)
  assert.equal(cut(l.post), 0)
})
