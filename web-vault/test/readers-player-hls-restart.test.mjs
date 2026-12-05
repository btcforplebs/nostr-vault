// A minimized stream (player.js playLive) whose hls.js gave up for good: the bar's Play starts it over with a new
// hls.js instead of playing an element with nothing in it (bug-day L4).
import test from "node:test"
import assert from "node:assert/strict"
import { element, playLive, playerState, play, toggle, resetPlayer, setHlsLoader } from "../src/readers/player.js"

const tick = () => new Promise(r => setTimeout(r, 0))
/** Waits (up to 2 s) for `ok()`: sound only first asks the stream for its audio rendition, which fails offline here. */
const until = async ok => { for (let i = 0; i < 200 && !ok(); i++) await new Promise(r => setTimeout(r, 10)) }

/** A fake hls.js whose instances all fail at once with a fatal error hls.js can't recover from. */
function deadHls() {
  const made = []
  class Hls {
    static isSupported() { return true }
    static Events = { ERROR: "e", FRAG_LOADED: "f", MANIFEST_PARSED: "m" }
    static ErrorTypes = { MEDIA_ERROR: "mediaError", NETWORK_ERROR: "networkError" }
    constructor() { made.push(this); this.on = (ev, fn) => { if (ev === "e") this.fail = () => fn(ev, { fatal: true, type: "otherError" }) } }
    loadSource() {}
    attachMedia() { queueMicrotask(() => this.fail()) }
    destroy() {}
  }
  return { made, load: async () => ({ default: Hls }) }
}

function fakeAudio() {
  return { paused: true, canPlayType: () => "", addEventListener() {}, removeAttribute() {}, load() {}, pause() { this.paused = true },
    plays: 0, play() { this.plays++; return Promise.resolve() } }
}

const stream = { address: "30311:pk:d", streaming: "http://127.0.0.1:9/live.m3u8", title: "Live" }

for (const [name, press] of [["play()", play], ["toggle() (the bar's button)", toggle]]) {
  test(`after hls.js gives up, ${name} builds a new one`, async () => {
    const saved = globalThis.MediaSource
    globalThis.MediaSource = { isTypeSupported: () => true }
    try {
      resetPlayer()
      const a = element(fakeAudio)
      const h = deadHls()
      setHlsLoader(h.load)
      playLive(stream, "Host")
      await until(() => playerState().error)
      assert.equal(h.made.length, 1)
      assert.equal(playerState().error, "The stream didn't load.")
      const before = a.plays
      press()
      await until(() => h.made.length === 2)
      assert.equal(h.made.length, 2, "Play started the stream over")
      assert.equal(a.plays, before, "not a play() on an empty element")
    } finally {
      setHlsLoader(undefined); resetPlayer()
      globalThis.MediaSource = saved
    }
  })
}
