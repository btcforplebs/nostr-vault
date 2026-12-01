// Audio plan B1 (web): Music shows as Audio with Music / Podcasts tabs; a saved "music" feed still loads.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { AUDIO_TABS, savedAudioTab, saveAudioTab } from "../src/readers/audio-tabs.js"

const store = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) } }

test("the tabs are Music then Podcasts", () => {
  assert.deepEqual(AUDIO_TABS.map(t => t.label), ["Music", "Podcasts"])
})

test("the tab is remembered, and anything unknown opens Music", () => {
  const s = store()
  assert.equal(savedAudioTab(s), "music")
  saveAudioTab("podcasts", s)
  assert.equal(savedAudioTab(s), "podcasts")
  s.setItem("nv-audio-tab", "radio")
  assert.equal(savedAudioTab(s), "music")
  assert.equal(savedAudioTab(null), "music")
  assert.equal(savedAudioTab({ getItem() { throw new Error("blocked") } }), "music")
})

test("the reader keeps the id music and shows as Audio", () => {
  const src = readFileSync(new URL("../src/readers/index.js", import.meta.url), "utf8")
  assert.match(src, /\{ id: "music", label: "Audio", Screen: AudioScreen \}/)
  assert.match(readFileSync(new URL("../src/net/feeds.js", import.meta.url), "utf8"), /"music"\]/, "FEED_ORDER still names music")
})
