// Profile Music rows carry Zap + Share and a Preview badge, like Apple NostrTrackList and Android NostrTrackList.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { songItem } from "../src/readers/nostr-music.js"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("songItem keeps isPreview for the row badge", () => {
  const base = { address: "36787:aa:x", title: "T", pubkey: "aa", audioUrl: "https://x/a.mp3" }
  assert.equal(songItem({ ...base, isPreview: true }).isPreview, true)
  assert.equal(songItem(base).isPreview, false)
})

test("profile Music: both track lists get Zap + Share; Tracks draws the Preview badge", () => {
  const pm = src("screens/ProfileMusic.jsx")
  assert.match(pm, /<SongRowZap track=\{t\}/)
  assert.match(pm, /<SongShareMenu address=\{t\.source\.id\}/)
  assert.equal((pm.match(/extra=\{extra\}/g) ?? []).length, 2, "album list and all songs")
  assert.match(src("readers/MusicScreen.jsx"), /t\.isPreview && <span class="music-preview">Preview<\/span>/)
})
