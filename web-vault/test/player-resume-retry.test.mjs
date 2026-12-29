// The player on a bad connection: an episode's place is kept until it really plays, and Play tries a failed file again.
import test from "node:test"
import assert from "node:assert/strict"
import { element, pause, playList, playerState, resetPlayer, stop } from "../src/readers/player.js"

const store = new Map()
globalThis.localStorage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, String(v)), removeItem: k => store.delete(k) }
/** An element that opens nothing until `open()`. */
function offline() {
  const on = {}, a = { paused: true, currentTime: 0, duration: NaN, loads: 0,
    set src(u) { a.loads++; a.currentTime = 0 }, addEventListener: (k, f) => { (on[k] ??= []).push(f) }, removeAttribute() {},
    play() { a.paused = false; on.play?.forEach(f => f()); return Promise.resolve() }, pause() { a.paused = true; a.fire("pause") },
    fire: k => on[k]?.forEach(f => f()), open() { a.duration = 6000; a.fire("loadedmetadata") } }
  return a
}
const episode = { id: "ep1", title: "Ep", source: { kind: "episode", id: "ep1" }, mediaUrl: "https://c/1.mp3" }
const song = { id: "s1", title: "Song", artist: "A", mediaUrl: "https://c/s1.mp3" }
const places = () => JSON.parse(store.get("nv-audio-resume") ?? "{}")
const halfHeard = () => store.set("nv-audio-resume", JSON.stringify({ ep1: { seconds: 2400, savedAt: 1 } }))

test("a half-heard episode opened offline and closed keeps its place", () => {
  resetPlayer(); halfHeard()
  const a = element(offline)
  playList([episode]); a.fire("error"); pause(); stop()
  assert.equal(places().ep1?.seconds, 2400)
})

test("once it opens, its place moves as before", () => {
  resetPlayer(); halfHeard()
  const a = element(offline)
  playList([episode]); a.open()
  assert.equal(a.currentTime, 2400)
  a.currentTime = 2500; stop()
  assert.equal(places().ep1.seconds, 2500)
})

test("a song that failed loads again when it's tapped, from where it stopped", () => {
  resetPlayer()
  const a = element(offline)
  playList([song]); a.fire("error")
  assert.match(playerState().error, /didn't load/)
  playList([song])
  assert.equal(a.loads, 2, "asked for again")
  assert.equal(playerState().error, "")
  a.open(); a.currentTime = 90; a.fire("timeupdate"); a.fire("error")
  playList([song]); a.open()
  assert.equal(a.loads, 3); assert.equal(a.currentTime, 90)
  playList([song])
  assert.equal(a.loads, 3, "playing: the tap pauses"); assert.equal(a.paused, true)
})
