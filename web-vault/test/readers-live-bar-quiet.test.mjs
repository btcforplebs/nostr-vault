// Livestream + background audio review 2026-12-02 (S2, S3, L5): a live window and the bar never play together, and
// the lock screen / media keys only ever drive what is really playing.
import test from "node:test"
import assert from "node:assert/strict"
import { element, playList, playLive, playerState, current, stop, makeWayForLive, releaseSession, resetPlayer } from "../src/readers/player.js"

function fakeAudio() {
  const on = {}
  return { paused: true, currentTime: 0, duration: NaN, src: "", loads: 0, addEventListener: (k, f) => { on[k] = f }, removeAttribute(k) { if (k === "src") this.src = "" },
    canPlayType: () => "maybe", load() { this.loads++ },
    play() { this.paused = false; on.play?.(); return Promise.resolve() }, pause() { if (!this.paused) { this.paused = true; on.pause?.() } } }
}
function fakeSession() {
  const ms = { metadata: null, playbackState: "none", handlers: {} }
  ms.setActionHandler = (a, f) => { if (f) ms.handlers[a] = f; else delete ms.handlers[a] }
  return ms
}
let ms
test.beforeEach(() => {
  ms = fakeSession()
  globalThis.MediaMetadata = class { constructor(m) { Object.assign(this, m) } }
  Object.defineProperty(globalThis.navigator, "mediaSession", { value: ms, configurable: true })
  resetPlayer()
})
const song = id => ({ id, title: id, artist: "A", mediaUrl: `https://c/${id}.mp3`, duration: 100 })
const stream = a => ({ address: a, title: a, streaming: `https://z/${a}.m3u8` })

test("S2: opening a live window pauses a playing song; it stays in the bar", () => {
  const a = element(fakeAudio)
  playList([song("s1")])
  assert.equal(a.paused, false)
  makeWayForLive()
  assert.equal(a.paused, true)
  assert.equal(current().id, "s1", "the song stays, paused, to come back to")
  assert.equal(playerState().playing, false)
})

test("S2: opening a window stops a minimized stream, this one or another", () => {
  const a = element(fakeAudio)
  playLive(stream("30311:h:a"), "Host")
  makeWayForLive()
  assert.equal(current(), null)
  assert.equal(a.src, "")
})

test("S2: nothing playing, nothing changes", () => {
  element(fakeAudio)
  makeWayForLive()
  assert.equal(current(), null)
})

test("S3: Play plays and Pause pauses (no toggle that starts a paused song)", () => {
  const a = element(fakeAudio)
  playList([song("s1")])
  ms.handlers.play()
  assert.equal(a.paused, false, "Play on a playing song keeps it playing")
  ms.handlers.pause()
  assert.equal(a.paused, true)
  ms.handlers.pause()
  assert.equal(a.paused, true, "Pause on a paused song keeps it paused")
  ms.handlers.play()
  assert.equal(a.paused, false)
  assert.equal(ms.playbackState, "playing")
})

test("S3: Stop clears the lock screen and every media key", () => {
  element(fakeAudio)
  playList([song("s1")])
  assert.equal(ms.metadata.title, "s1")
  assert.ok(ms.handlers.play && ms.handlers.nexttrack)
  stop()
  assert.equal(ms.metadata, null)
  assert.deepEqual(Object.keys(ms.handlers), [])
  assert.equal(ms.playbackState, "none")
})

test("S3: a live window takes the keys from a paused song, so Play can't start it over the stream; playing it takes them back", () => {
  const a = element(fakeAudio)
  playList([song("s1")])
  makeWayForLive()
  assert.equal(ms.metadata, null)
  assert.equal(ms.handlers.play, undefined)
  a.play() // the bar's own ▶
  assert.equal(ms.metadata.title, "s1")
  assert.ok(ms.handlers.play)
})

test("L5: minimizing a stream silences the song before hls.js has anything to play", () => {
  const a = element(() => ({ ...fakeAudio(), canPlayType: () => "" }))
  const saved = globalThis.MediaSource
  globalThis.MediaSource = { isTypeSupported: () => true }
  try {
    playList([song("s1")])
    assert.equal(a.paused, false)
    playLive(stream("30311:h:a"), "Host")
    assert.equal(a.paused, true)
    assert.equal(a.src, "")
    assert.equal(a.loads, 1)
  } finally { stop(); globalThis.MediaSource = saved }
})

test("releaseSession without a Media Session does nothing", () => {
  assert.doesNotThrow(() => releaseSession(undefined))
})
