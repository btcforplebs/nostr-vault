// The web Song form (screens/song): what stops Publish, the split rows, and the unsigned kind 36787 it signs, field
// for field as Apple NewSongView / Android NewSongPage write it. Throwaway keys; nothing is signed or published.
import test from "node:test"
import assert from "node:assert/strict"
import { npubEncode } from "nostr-tools/nip19"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { EMPTY_SONG, addSplit, clampWeight, songProblem, songTemplate, splitPercent, titleFromFile, trackNumber } from "../src/screens/song/song-publish.js"
import { parseSong } from "../src/readers/nostr-music.js"

const [me, friend] = [1, 2].map(() => getPublicKey(generateSecretKey()))
const audio = { urls: ["https://blossom.primal.net/abc.mp3", "https://blossom.nostr.build/abc.mp3"], mime: "audio/mpeg", sha256: "ab".repeat(32), size: 1234, duration: 85 }
const done = { state: "done", audio }

test("Publish waits for the file, its upload, a title and a sane track number", () => {
  assert.equal(songProblem(EMPTY_SONG, { state: "none" }), "Choose an audio file.")
  assert.equal(songProblem(EMPTY_SONG, { state: "sending" }), "Wait for the upload to finish.")
  assert.equal(songProblem(EMPTY_SONG, { state: "failed" }), "Choose an audio file.")
  assert.equal(songProblem({ ...EMPTY_SONG, title: "  " }, done), "Give the song a title.")
  assert.match(songProblem({ ...EMPTY_SONG, title: "T", track: "two" }, done), /whole number/)
  assert.match(songProblem({ ...EMPTY_SONG, title: "T", track: "0" }, done), /whole number/)
  assert.equal(songProblem({ ...EMPTY_SONG, title: "T", track: "3" }, done), null)
  assert.equal(trackNumber(""), null)
  assert.equal(titleFromFile("my_new-song.final.mp3"), "my new song.final")
})

test("adding the first person adds you at weight 1; repeats and junk are refused", () => {
  let r = addSplit([], npubEncode(friend), me)
  assert.deepEqual(r, { splits: [{ pubkey: me, relay: null, weight: 1 }, { pubkey: friend, relay: null, weight: 1 }], error: null })
  assert.equal(addSplit(r.splits, `nostr:${npubEncode(friend)}`, me).error, "Already in the split.")
  assert.match(addSplit([], "bob", me).error, /isn't an npub/)
  assert.deepEqual(addSplit([], me, me).splits, [{ pubkey: me, relay: null, weight: 1 }], "adding yourself first adds you once")
  assert.equal(clampWeight("250"), 100); assert.equal(clampWeight("0"), 1); assert.equal(clampWeight("2.6"), 3)
  const s = [{ pubkey: me, weight: 3 }, { pubkey: friend, weight: 1 }]
  assert.deepEqual(s.map(x => splitPercent(x, s)), [75, 25])
})

test("the unsigned event: Apple's tag order, track number, genre, notes, and zap tags by weight", () => {
  const form = { ...EMPTY_SONG, title: " untitled ", artist: "Corp", album: "LP", track: "2", genre: "Techno", notes: "Hidden track b9",
    art: "https://blossom.primal.net/art.png", splits: [{ pubkey: me, relay: null, weight: 3 }, { pubkey: friend, relay: null, weight: 1 }] }
  const ev = songTemplate(form, audio, me, { d: "fixed-d" })
  assert.equal(ev.kind, 36787)
  assert.equal(ev.content, "Hidden track b9")
  assert.ok(!("pubkey" in ev) && !("sig" in ev) && !("id" in ev), "unsigned")
  assert.deepEqual(ev.tags.map(t => t[0]), ["d", "title", "artist", "album", "image", "url", "imeta", "fallback", "duration", "track_number", "t", "zap", "zap", "alt"])
  assert.deepEqual(ev.tags.find(t => t[0] === "track_number"), ["track_number", "2"])
  assert.deepEqual(ev.tags.filter(t => t[0] === "zap"), [["zap", me, "wss://relay.primal.net", "3"], ["zap", friend, "wss://relay.primal.net", "1"]])
  assert.deepEqual(ev.tags.at(-1), ["alt", "Song: untitled by Corp"])
  const song = parseSong({ ...ev, id: "x", pubkey: me, created_at: 1 })
  assert.equal(song.trackNumber, 2)
  assert.deepEqual(song.splits.map(s => s.weight), [3, 1], "the Music tab reads back what the form wrote")
})

test("a split that is only you writes no zap tags; empty optional fields write nothing", () => {
  const ev = songTemplate({ ...EMPTY_SONG, title: "Solo", splits: [{ pubkey: me, relay: null, weight: 1 }] }, audio, me, { d: "d" })
  assert.equal(ev.tags.filter(t => t[0] === "zap").length, 0)
  assert.deepEqual(ev.tags.map(t => t[0]), ["d", "title", "url", "imeta", "fallback", "duration", "alt"])
  assert.match(ev.tags.find(t => t[0] === "d")[1], /^d$/)
  assert.match(songTemplate({ ...EMPTY_SONG, title: "x" }, audio, me).tags[0][1], /^[0-9a-f-]{36}$/, "a fresh lower-case uuid d")
})
