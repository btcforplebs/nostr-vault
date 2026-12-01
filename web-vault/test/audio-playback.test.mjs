// Audio plan B2 (web): speed, skip and resume for episodes and web pages; songs, live and videos unchanged.
// iPhone AudioPlaybackRulesTests, Android AudioPlaybackRulesTest: the same cases.
import { test } from "node:test"
import assert from "node:assert/strict"
import {
  RESUME_LIMIT, allowsSpeed, itemNoun, loadErrorText, clampedSpeed, nextSpeed, positionOf, recordPosition, remembersPosition, resumeStore,
  skipTarget, skipsBySeconds, speedLabel,
} from "../src/readers/audio-playback.js"
import { element, playList, playerState, skip, cycleSpeed, resetPlayer } from "../src/readers/player.js"

const ep = (id, extra = {}) => ({ id, title: id, artist: "Show", mediaUrl: `https://c/${id}.mp3`, duration: 3600, source: { kind: "episode", id }, ...extra })
const songT = id => ({ id, title: id, artist: "A", artistId: "ar", mediaUrl: `https://c/${id}.mp3`, duration: 100 })

test("only episodes and web pages skip by seconds; only episodes have speed and resume", () => {
  assert.ok(skipsBySeconds(ep("e")))
  assert.ok(skipsBySeconds({ source: { kind: "web" } }))
  assert.ok(!skipsBySeconds(songT("s")))
  assert.ok(!skipsBySeconds({ source: { kind: "nostrTrack" } }))
  assert.ok(allowsSpeed(ep("e")) && !allowsSpeed({ source: { kind: "web" } }))
  assert.ok(remembersPosition(ep("e")) && !remembersPosition(songT("s")))
})

test("speed steps wrap after 2× and off-list speeds play at 1×", () => {
  assert.equal(nextSpeed(1), 1.25)
  assert.equal(nextSpeed(1.75), 2)
  assert.equal(nextSpeed(2), 1)
  assert.equal(nextSpeed(1.1), 1.25)
  assert.equal(clampedSpeed(3), 1)
  assert.equal(speedLabel(1.25), "1.25×")
})

test("a skip stays inside the item", () => {
  assert.equal(skipTarget(10, -15, 100), 0)
  assert.equal(skipTarget(10, 30, 100), 40)
  assert.equal(skipTarget(90, 30, 100), 100)
  assert.equal(skipTarget(90, 30, 0), 120, "length not known yet")
})

test("resume keeps a place in the middle only, and the newest 300", () => {
  let p = recordPosition({}, "e", 600, 3600, 1)
  assert.equal(positionOf(p, "e"), 600)
  p = recordPosition(p, "e", 10, 3600)
  assert.equal(positionOf(p, "e"), null, "back at the start: start over")
  p = recordPosition(p, "e", 3580, 3600)
  assert.equal(positionOf(p, "e"), null, "within 30 s of the end counts as finished")
  p = recordPosition(p, "e", 3580, 0)
  assert.equal(positionOf(p, "e"), 3580, "length not known: keep it")
  let many = {}
  for (let n = 0; n <= RESUME_LIMIT; n++) many = recordPosition(many, `e${n}`, 100, null, 1_000 + n)
  assert.equal(Object.keys(many).length, RESUME_LIMIT)
  assert.equal(positionOf(many, "e0"), null, "the oldest goes first")
})

test("the store saves places for episodes only and survives a reload", () => {
  const m = new Map(), storage = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, v) }
  const a = resumeStore(storage)
  a.note(songT("s"), 600, 3600, true)
  a.note(ep("e"), 600, 3600, true)
  const b = resumeStore(storage)
  assert.equal(b.start(ep("e")), 600)
  assert.equal(b.start(songT("s")), null)
  assert.equal(b.start(ep("e", { resumeAt: 42 })), 42, "an item's own start comes first")
  b.finish(ep("e"))
  assert.equal(resumeStore(storage).start(ep("e")), null)
})

function fakeAudio() {
  const on = {}
  return { paused: true, currentTime: 0, duration: NaN, src: "", playbackRate: 1, defaultPlaybackRate: 1,
    addEventListener: (k, f) => { on[k] = f }, removeAttribute(k) { if (k === "src") this.src = "" },
    play() { this.paused = false; on.play?.(); return Promise.resolve() }, pause() { this.paused = true; on.pause?.() }, fire: k => on[k]?.() }
}

test("an episode in the player skips, changes speed and keeps it; a song stays at 1× and doesn't skip by seconds", () => {
  resetPlayer(); const a = element(fakeAudio)
  playList([ep("e1", { rate: 1.5 })], 0)
  assert.equal(playerState().rate, 1.5)
  assert.equal(a.playbackRate, 1.5)
  a.duration = 3600; a.currentTime = 100
  skip(30); assert.equal(a.currentTime, 130)
  skip(-200); assert.equal(a.currentTime, 0)
  cycleSpeed()
  assert.equal(playerState().rate, 1.75)
  assert.equal(playerState().queue[0].rate, 1.75)
  playList([songT("s1"), songT("s2")], 0)
  assert.equal(playerState().rate, 1)
  assert.equal(a.playbackRate, 1)
  cycleSpeed()
  assert.equal(playerState().rate, 1, "songs have no speed")
  resetPlayer()
})

test("a failed episode says episode, not song; songs, streams and videos keep their words", () => {
  assert.equal(loadErrorText(ep("e")), "This episode didn't load.")
  assert.equal(itemNoun(ep("e")), "episode")
  assert.equal(loadErrorText(songT("s")), "This song didn't load.")
  assert.equal(itemNoun(songT("s")), "song")
  assert.equal(loadErrorText({ live: true, source: { kind: "episode" } }), "The stream didn't load.")
  assert.equal(loadErrorText({ video: true }), "The video didn't load.")
})
