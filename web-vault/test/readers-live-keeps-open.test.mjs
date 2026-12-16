// Livestream + background audio review 2026-12-02 (S1, L1, L2, L3): the stream window stays open while you follow the
// host, a dead stream in Safari's own player shows the link out, and an open sheet is never closed or re-opened by
// a list redrawing under it.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("S1: only a new scope closes the stream; follows and blocks only reload the grid", () => {
  const live = src("readers/LiveScreen.jsx")
  assert.match(live, /useEffect\(\(\) => \{ setOpen\(null\) \}, \[scope\]\)/)
  assert.match(live, /useEffect\(\(\) => \{ setStreams\(null\); load\(\) \}, \[scope, follows\.length, blocked\.size\]\)/)
  assert.equal(live.match(/setOpen\(null\)/g).length, 2, "the scope effect and Back are the only closers")
})

test("L1: Safari's own player failing shows the link out", () => {
  assert.match(src("readers/live-video.js"), /if \(mode === "native"\) \{\n\s*video\.addEventListener\?\.\("error", fail\)/)
  assert.match(src("readers/LiveScreen.jsx"), /h\.onFail = \(\) => setMode\("none"\)/)
})

test("L2: an embed's open sheet doesn't re-check the clock at every draw", () => {
  assert.doesNotMatch(src("readers/LiveEmbed.jsx"), /playing && live/)
})

test("L3: a ringed avatar's open stream is held by the app shell (LiveRingHost), not the avatar: closing it is the only way it goes", () => {
  const s = src("components/LiveRingHost.jsx")
  assert.match(s, /return playing && Sheet \? <Sheet ctx=\{ctx\} stream=\{playing\} onClose=\{\(\) => setPlaying\(null\)\} \/> : null/)
  assert.equal(s.match(/setPlaying\(null\)/g).length, 1, "onClose is the only closer")
  assert.doesNotMatch(src("components/Avatar.jsx"), /LiveSheet/, "the avatar only asks")
})
