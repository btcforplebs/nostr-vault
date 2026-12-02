// Perf review 2026-12-02 #6: the position's 4 Hz ticks reach only what draws the position, never a hidden page or a
// live stream; every other change still reaches everyone.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { element, onPlayer, playList, playLive, resetPlayer, stop } from "../src/readers/player.js"

function fakeAudio() {
  const on = {}
  return { paused: true, currentTime: 0, duration: NaN, src: "", addEventListener: (k, f) => { on[k] = f }, removeAttribute(k) { if (k === "src") this.src = "" },
    canPlayType: () => "maybe", load() {},
    play() { this.paused = false; on.play?.(); return Promise.resolve() }, pause() { if (!this.paused) { this.paused = true; on.pause?.() } }, fire: k => on[k]?.() }
}
function fakeDoc() {
  const on = {}
  return { visibilityState: "visible", addEventListener: (k, f) => { (on[k] ??= []).push(f) }, removeEventListener() {},
    set(v) { this.visibilityState = v; for (const f of on.visibilitychange ?? []) f() } }
}
const song = { id: "s", title: "s", artist: "A", mediaUrl: "https://c/s.mp3", duration: 100 }

test("ticks reach only time listeners; other changes reach everyone", () => {
  resetPlayer()
  const a = element(fakeAudio)
  let lists = 0, bar = 0
  const off1 = onPlayer(() => lists++), off2 = onPlayer(() => bar++, { time: true })
  try {
    playList([song])
    const [l0, b0] = [lists, bar]
    assert.ok(l0 > 0 && b0 > 0, "starting a song reaches both")
    for (let i = 1; i <= 8; i++) { a.currentTime = i / 4; a.fire("timeupdate") }
    assert.equal(lists, l0, "a list of songs doesn't redraw for the position")
    assert.equal(bar - b0, 8, "the bar sees every move")
    a.pause()
    assert.equal(lists, l0 + 1, "pause reaches everyone")
  } finally { off1(); off2(); stop() }
})

test("a hidden page hears no ticks; showing it catches the bar up once", () => {
  const doc = fakeDoc(), saved = globalThis.document
  globalThis.document = doc
  try {
    resetPlayer()
    const a = element(fakeAudio)
    let bar = 0, last = null
    const off = onPlayer(s => { bar++; last = s.time }, { time: true })
    playList([song])
    doc.set("hidden")
    const b0 = bar
    for (let i = 1; i <= 8; i++) { a.currentTime = i; a.fire("timeupdate") }
    assert.equal(bar, b0)
    doc.set("visible")
    assert.equal(bar, b0 + 1)
    assert.equal(last, 8, "with where it really is")
    off(); stop()
  } finally { globalThis.document = saved; resetPlayer() }
})

test("a live stream's ticks reach nobody", () => {
  resetPlayer()
  const a = element(fakeAudio)
  let bar = 0
  const off = onPlayer(() => bar++, { time: true })
  playLive({ address: "30311:h:a", title: "a", streaming: "https://z/a.m3u8" }, "Host")
  const b0 = bar
  for (let i = 1; i <= 8; i++) { a.currentTime = i; a.fire("timeupdate") }
  assert.equal(bar, b0)
  off(); stop()
})

test("only the bar (and Now Playing through it) asks for ticks", () => {
  const files = ["readers/PlayerBar.jsx", "readers/MusicScreen.jsx", "readers/podcasts/PodcastRows.jsx", "readers/podcasts/PodcastEpisodePage.jsx"]
  const asks = files.filter(f => /onPlayer\([^)]*\{ time: true \}\)/.test(readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")))
  assert.deepEqual(asks, ["readers/PlayerBar.jsx"])
})
