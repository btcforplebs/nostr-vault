// The spot Back returns to (src/components/feed-tap.js useFeedSpot), saved by the tap that opens the thread: a click with
// no touch before the move ends left the spot from before the first tap, and Back was 528 px off (Tron, 2026-12-23).
import test from "node:test"
import assert from "node:assert/strict"
import { h, render } from "preact"
import { act } from "preact/test-utils"
import { SIZES } from "../src/components/feed-morph.js"
import { forgetFeedTap, savedFeedSpot, useFeedSpot } from "../src/components/feed-tap.js"
import { move, moving, stopMove } from "../src/components/motion.js"

const row = (id, top) => ({ dataset: { noteId: id }, top, getBoundingClientRect() { return { top: this.top, bottom: this.top + 100, height: 100 } } })
const node = () => ({ nodeType: 1, childNodes: [], firstChild: null, insertBefore() {}, appendChild() {}, removeChild() {} })

test("a click stops the move and saves the spot at once, before the address changes; leaving takes the listeners away", async () => {
  const on = {}, rows = [row("a", -300), row("b", 400)]
  let frames = []
  Object.assign(globalThis, {
    addEventListener: (k, f) => { (on[k] ??= new Set()).add(f) }, removeEventListener: (k, f) => on[k]?.delete(f), matchMedia: () => ({ matches: false }),
    requestAnimationFrame: f => frames.push(f), cancelAnimationFrame: () => {}, location: { hash: "#/feed" }, scrollY: 1000, scrollTo() {},
    document: { createElement: node, createTextNode: node, querySelector: () => null, querySelectorAll: () => rows },
  })
  const root = node(), Feed = () => (useFeedSpot("k", true), null)
  await act(() => render(h(Feed), root))
  move(globalThis, left => { rows[1].top = 72 + 328 * left }, { finger: true })
  for (const f of on.scroll) f()
  frames.splice(0).forEach(f => f()) // the save on scroll waits for the end of the move
  assert.equal(savedFeedSpot("k"), null)
  rows[1].top = 250
  for (const f of [...on.click]) f({})
  assert.equal(moving(globalThis), false)
  assert.deepEqual(savedFeedSpot("k"), { id: "b", top: 250 })

  rows[1].top = 180 // stopped by a finger just now, its scroll not yet saved
  for (const f of [...on.click]) f({})
  assert.deepEqual(savedFeedSpot("k"), { id: "b", top: 180 })

  await act(() => render(null, root))
  assert.equal(on.click.size, 0)
  assert.equal(on.scroll.size, 0)
  stopMove(SIZES); forgetFeedTap()
  for (const k of ["addEventListener", "removeEventListener", "matchMedia", "requestAnimationFrame", "cancelAnimationFrame", "location", "scrollY", "scrollTo", "document"]) delete globalThis[k]
})
