// The tap line (src/components/tap-line.js), as the iPhone's TapLandingLine: a tapped post's top lands 20 px under the
// top bar's buttons, in the Feed and on the thread screen, whatever its height, in the window or the desktop's
// pane; and the room under a list that lets the last posts reach it, no taller than they need (TapRoom.jsx).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { TAP_GAP, feedLine, fitTapRoom, landingScroll, tapLine, tapRoomHeight } from "../src/components/tap-line.js"
import { feedPostOpen } from "../src/components/feed-tap.js"

const rect = (top, bottom) => ({ top, bottom, height: bottom - top })
const bar = (top, buttons, stick = "0px") => ({
  getBoundingClientRect: () => rect(top, top + 62),
  querySelectorAll: () => buttons.map(([t, b]) => ({ getBoundingClientRect: () => rect(t, b) })),
  stick,
})
globalThis.getComputedStyle = el => ({ top: el.stick })

test("the line is 20 px under the lowest button, the iPhone's gap", () => {
  assert.equal(TAP_GAP, 20)
  assert.equal(tapLine(bar(0, [[9, 53], [9, 53]])), 73) // the Feed's pills
  assert.equal(tapLine(bar(0, [[10, 55], [13, 51]])), 75) // the thread's Done and reply capsule
})

test("the line is where the bar sticks, not where it sits before it has reached the top", () => {
  assert.equal(tapLine(bar(12, [[21, 65]])), 73)
  assert.equal(tapLine(bar(0, [[9, 53]], "8px")), 81)
})

test("hidden buttons don't count; no bar is the gap from the top", () => {
  assert.equal(tapLine(bar(0, [[9, 53], [0, 0]])), 73)
  assert.equal(tapLine(null), TAP_GAP)
})

test("a post lands on the line whatever its height: only its top counts", () => {
  assert.equal(landingScroll(1200, 400, 73), 1527) // tapped mid-screen: the list moves up
  assert.equal(landingScroll(1200, 40, 73), 1167) // under the bar: down
  assert.equal(landingScroll(1200, 73, 73), 1200) // on it: no move
  assert.equal(landingScroll(10, 30, 73), 0) // never above the page top
})

test("no post is open in the Feed before a tap", () => {
  assert.equal(feedPostOpen(), false)
})

test("the desktop's line is in the pane its list scrolls in, under that pane's own head", () => {
  const own = bar(40, [[50, 90]]), other = bar(0, [[9, 53]])
  globalThis.document = { querySelector: () => other }
  const pane = { getBoundingClientRect: () => rect(40, 900), querySelector: sel => (sel === ".feed-head" ? own : null) }
  assert.equal(feedLine(pane), 110) // 40 down the window, then the head's 50 and the gap
  assert.equal(feedLine(null), 73)
  delete globalThis.document
})

// The Feed's list: the open post's top at `post` (null: none open here), the list's end at `end`, 24 of padding under the
// room. On the desktop in a pane 860 tall from y 40 to 900 in a window of 920; on the phone in the window.
const list = ({ post, end, pane = null, hidden = false }) => {
  const room = { style: { height: "300px" }, offsetHeight: 300, closest: () => pane, getBoundingClientRect: () => rect(end, end + 300) }
  const open = post == null ? null : { getBoundingClientRect: () => rect(post, post + 200) }
  return { room, main: { offsetHeight: hidden ? 0 : 5000, getBoundingClientRect: () => rect(-4000, end + 324), querySelector: sel => (sel === ".tap-room" ? room : sel === "[data-tap-open]" ? open : null) } }
}
const paneOf = () => ({ clientHeight: 860, getBoundingClientRect: () => rect(40, 900), querySelector: () => bar(40, [[50, 90]]) })
const roomPx = d => Math.max(0, 920 - Number(d.room.style.height.match(/^calc\(100dvh - (\d+)px\)$/)[1]))

test("the room is only what the open post is short of, in the window and in the desktop's pane", () => {
  globalThis.innerHeight = 920
  globalThis.document = { querySelector: () => bar(0, [[9, 53]]) }
  const phone = list({ post: 600, end: 850 }), desk = list({ post: 600, end: 850, pane: paneOf() })
  fitTapRoom(phone.main); fitTapRoom(desk.main)
  assert.equal(roomPx(phone), 920 - 73 - 250 - 24) // the line at 73, 250 of list from the post down, the padding
  assert.equal(roomPx(desk), 900 - 110 - 250 - 24) // the line at 110, the pane's end at 900
})

test("no room under a post in the middle of the list", () => {
  for (const pane of [null, paneOf()]) {
    const d = list({ post: 600, end: 4000, pane })
    fitTapRoom(d.main)
    assert.equal(roomPx(d), 0)
  }
})

test("no room once the open post isn't in this list: trimmed away, or another feed picked", () => {
  for (const pane of [null, paneOf()]) {
    const d = list({ post: null, end: 850, pane })
    fitTapRoom(d.main)
    assert.equal(d.room.style.height, "")
  }
})

test("a hidden list keeps its room, so Back can put its scroll back", () => {
  const d = list({ post: 0, end: 0, pane: paneOf(), hidden: true })
  fitTapRoom(d.main)
  assert.equal(d.room.style.height, "300px")
  assert.doesNotThrow(() => fitTapRoom({ querySelector: () => null }))
  delete globalThis.document; delete globalThis.innerHeight
})

test("the room is the last thing in the Feed, below Older, and isn't counted as list left to read", () => {
  assert.equal(tapRoomHeight(list({ post: 0, end: 0 }).main), 300)
  assert.equal(tapRoomHeight({ querySelector: () => null }), 0)
  const src = readFileSync(new URL("../src/screens/FeedScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /<TapRoom \/>\s*<\/main>/)
  assert.match(src, /const gap = el\.scrollHeight - tapRoomHeight\(screen\.current\)/)
})
