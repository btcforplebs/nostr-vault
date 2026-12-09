// Video speed, ∓10 s and swipe-to-seek (components/video-controls.js, VideoExtras.jsx): Logen's calls of 2026-12-05
// (10 s jumps, the iPhone's speed list, rule 1 swipe / rule 2 hold-then-slide, Live gets a LIVE badge only) and where
// they are drawn: the lightbox, the Vault viewer and Reels, never the feed tile.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { CONTROLS_STRIP, HOLD_MS, JUMP, LOCK, SEEK_SPAN, SPEEDS, clock, holdTouch, inControlsStrip, isLiveVideo, jumpTarget,
  keyAction, moveTouch, nextSpeed, seekOffset, signedClock, speedLabel, startTouch, touchTarget } from "../src/components/video-controls.js"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("10 s jumps that stop at the start and at a known end", () => {
  assert.equal(JUMP, 10)
  assert.equal(jumpTarget(30, -JUMP, 100), 20)
  assert.equal(jumpTarget(4, -JUMP, 100), 0)
  assert.equal(jumpTarget(95, JUMP, 100), 100)
  assert.equal(jumpTarget(95, JUMP, NaN), 105, "an unknown length doesn't cap")
})

test("the iPhone's speed list, stepping round; labels", () => {
  assert.deepEqual(SPEEDS, [0.5, 1, 1.25, 1.5, 2])
  assert.deepEqual([0.5, 1, 1.25, 1.5, 2].map(nextSpeed), [1, 1.25, 1.5, 2, 0.5])
  assert.equal(nextSpeed(1.75), 2, "a speed off the list (the browser's own menu) goes to the next one above")
  assert.equal(nextSpeed(3), 0.5)
  assert.deepEqual(SPEEDS.map(speedLabel), ["0.5×", "1×", "1.25×", "1.5×", "2×"])
})

test("live is a video without an end", () => {
  assert.equal(isLiveVideo({ duration: Infinity }), true)
  assert.equal(isLiveVideo({ duration: 63 }), false)
  assert.equal(isLiveVideo({ duration: NaN }), false)
  assert.equal(isLiveVideo(null), false)
})

test("a slide across the whole video is 90 s; clocks", () => {
  assert.equal(SEEK_SPAN, 90)
  assert.equal(seekOffset(400, 400), 90)
  assert.equal(seekOffset(-100, 400), -22)
  assert.equal(seekOffset(10, 0), 0)
  assert.equal(clock(63), "1:03"); assert.equal(clock(3723), "1:02:03"); assert.equal(clock(NaN), "0:00")
  assert.equal(signedClock(12), "+0:12"); assert.equal(signedClock(-5), "−0:05")
})

test("rule 1: a plain sideways swipe seeks; up and down is left to the page", () => {
  let s = startTouch("swipe", 100, 100, 0, 30)
  s = moveTouch(s, 100 + LOCK - 1, 100, 10)
  assert.equal(s.phase, "wait", "not decided inside the axis lock")
  s = moveTouch(s, 140, 105, 20)
  assert.equal(s.phase, "seek")
  s = moveTouch(s, 200, 160, 30)
  assert.equal(s.phase, "seek", "decided once; a wobble later doesn't undo it")
  assert.deepEqual(touchTarget(s, 400, 60), { to: 53, offset: 23 })
  assert.deepEqual(touchTarget(moveTouch(s, -500, 100, 40), 400, 60), { to: 0, offset: -30 }, "capped to the clip")
  const v = moveTouch(startTouch("swipe", 100, 100, 0), 103, 140, 10)
  assert.equal(v.phase, "off")
  assert.equal(touchTarget(v, 400, 60), null)
  assert.equal(moveTouch(v, 300, 140, 20).phase, "off", "a scroll stays a scroll")
})

test("rule 2: a quick swipe pages; hold still, then slide, seeks", () => {
  const quick = moveTouch(startTouch("hold", 100, 100, 0, 30), 160, 100, 120)
  assert.equal(quick.phase, "off", "moved before the hold: the pager has it")
  assert.equal(touchTarget(quick, 400, 60), null)
  let s = startTouch("hold", 100, 100, 0, 30)
  assert.equal(holdTouch(s, HOLD_MS - 1).phase, "wait")
  s = holdTouch(s, HOLD_MS)
  assert.equal(s.phase, "armed")
  assert.deepEqual(touchTarget(s, 400, 60), { to: 30, offset: 0 }, "armed shows the pill at +0:00")
  s = moveTouch(s, 100, 140, HOLD_MS + 50)
  assert.equal(s.phase, "seek", "once armed any slide seeks")
  s = moveTouch(s, 60, 140, HOLD_MS + 90)
  assert.deepEqual(touchTarget(s, 400, 60), { to: 21, offset: -9 })
  // No timer (a slow event loop): a still finger that moves after the hold time is armed by the move itself.
  const late = moveTouch(startTouch("hold", 100, 100, 0), 102, 100, HOLD_MS + 5)
  assert.equal(late.phase, "armed")
  assert.equal(holdTouch(startTouch("swipe", 0, 0, 0), HOLD_MS).phase, "wait", "rule 1 has no hold")
})

test("a touch in the browser's controls strip is the browser's", () => {
  const v = { controls: true, getBoundingClientRect: () => ({ bottom: 500 }) }
  assert.equal(inControlsStrip(v, 500 - CONTROLS_STRIP + 1), true)
  assert.equal(inControlsStrip(v, 400), false)
  assert.equal(inControlsStrip({ ...v, controls: false }, 499), false, "Reels has no controls")
})

test("keys: J / L jump, K and space play; never in a field, never with a modifier; arrows stay on paging", () => {
  const k = (key, target = { tagName: "DIV" }, mods = {}) => keyAction({ key, target, ...mods })
  assert.equal(k("j"), "back"); assert.equal(k("L"), "forward"); assert.equal(k("k"), "toggle"); assert.equal(k(" "), "toggle")
  assert.equal(k(" ", { tagName: "BUTTON" }), null, "space on a button presses the button")
  assert.equal(k("j", { tagName: "INPUT" }), null)
  assert.equal(k("j", { tagName: "DIV", isContentEditable: true }), null)
  assert.equal(k("l", undefined, { metaKey: true }), null)
  assert.equal(k("ArrowLeft"), null); assert.equal(k("ArrowRight"), null)
})

test("drawn in the lightbox, the Vault viewer and Reels; not the feed tile; Live gets the badge only", () => {
  const lightbox = src("components/MediaLightbox.jsx")
  assert.match(lightbox, /extras=\{\{ mode: n > 1 \? "hold" : "swipe", active: i === at \}\}/)
  assert.match(src("components/MediaParts.jsx"), /\{extras && <VideoExtras key=\{src\} video=\{ref\} mode=\{extras\.mode\} active=\{extras\.active\} \/>\}/)
  assert.doesNotMatch(src("components/NoteMedia.jsx"), /extras=|VideoExtras/, "the feed tile stays plain")
  const vault = src("screens/BlossomGallery.jsx")
  assert.match(vault, /<VideoExtras key=\{blob\.url\} video=\{ref\} mode=\{pages \? "hold" : "swipe"\} \/>/)
  assert.match(vault, /<Thumb blob=\{blob\} big pages=\{!!\(prev \|\| next\)\} \/>/)
  assert.match(src("readers/ReelPage.jsx"), /\{near && !broken && <VideoExtras key=\{reel\.video\} video=\{video\} mode="swipe" active=\{active\} \/>\}/)
  assert.match(src("readers/LiveScreen.jsx"), /<VideoExtras video=\{ref\} live \/>/)
  const extras = src("components/VideoExtras.jsx")
  assert.match(extras, /if \(isLive\) return <span class="vx-live"/)
  assert.match(src("styles/boot-sheets.js"), /import "\.\/video-extras\.css"/)
  assert.match(src("styles/video-extras.css"), /\.reel-video\.vx-video \{ touch-action: pan-y; \}/)
})
