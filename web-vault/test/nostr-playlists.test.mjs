// gruuv fit item 4 (RESEARCH NV_GRUUV_FIT_2026_12_05): kind 34139 playlists from your follows, in their own order.
import { test } from "node:test"
import assert from "node:assert/strict"
import { followsPlaylists, latestPlaylists, parsePlaylist, playlistSongs } from "../src/readers/nostr-playlists.js"
import { parseSong } from "../src/readers/nostr-music.js"

const A = "3f11abb2e235da2d4dda5d6deb2f123173476a745a3ca56895a1d0f632a42f40"
const B = "047b0a885758425006386e758ec56f67883abcab5b635f64038f0eb9b39615ae"
// From the live "Acid Alert" playlist (gruuv, 12-06), cut to three songs.
const acid = [
  ["d", "acid-alert-1765801046831"], ["title", "Acid Alert"], ["description", "Four tracks full of acid sounds."],
  ["alt", "Playlist: Acid Alert"], ["t", "gruuv"], ["image", "https://media.basspistol.com/a.jpg"],
  ["a", `36787:${A}:acid-alert-0`], ["a", `36787:${B}:acid-ocean-2`], ["a", `36787:${A}:acid-bench-1`],
  ["a", `30023:${A}:an-article`], ["a", "36787:nothex:x"],
]
const ev = (tags, { kind = 34139, created_at = 100, id = "p1", pubkey = A } = {}) => ({ kind, created_at, id, pubkey, tags, content: "" })
const song = (pk, d, title, extra = [], at = 50) => ({ kind: 36787, created_at: at, id: `${pk.slice(0, 4)}${d}${at}`, pubkey: pk, content: "",
  tags: [["d", d], ["title", title], ["url", `https://e.com/${d}.mp3`], ...extra] })

test("a gruuv playlist: title, art, its song addresses in order, nothing else", () => {
  const p = parsePlaylist(ev(acid))
  assert.equal(p.title, "Acid Alert")
  assert.equal(p.description, "Four tracks full of acid sounds.")
  assert.equal(p.address, `34139:${A}:acid-alert-1765801046831`)
  assert.deepEqual(p.refs, [`36787:${A}:acid-alert-0`, `36787:${B}:acid-ocean-2`, `36787:${A}:acid-bench-1`])
  assert.equal(parsePlaylist(ev(acid.filter(t => t[0] !== "a"))), null, "no songs")
  assert.equal(parsePlaylist(ev(acid.filter(t => t[0] !== "title"))), null, "no title")
  assert.equal(parsePlaylist(ev(acid, { kind: 30004 })), null)
})

test("a soft-deleted playlist is gone, even when an older live copy is around", () => {
  const live = parsePlaylist(ev(acid, { created_at: 100, id: "a" }))
  const gone = parsePlaylist(ev([...acid, ["deleted"]], { created_at: 200, id: "b" }))
  assert.deepEqual(latestPlaylists([live, gone]), [])
  assert.equal(latestPlaylists([live]).length, 1)
})

test("follows' playlists are asked by author on their own relays; strangers' are dropped", async () => {
  const asked = []
  const query = async (urls, f) => { asked.push([urls[0], f.kinds, f.authors]); return [ev(acid), ev(acid, { pubkey: B, id: "s" })] }
  const lists = await followsPlaylists({ follows: [A], readRelays: ["wss://relay.primal.net"], query, fetchLists: async () => new Map() })
  assert.deepEqual(asked, [["wss://relay.primal.net", [34139], [A]]])
  assert.deepEqual(lists.map(l => l.pubkey), [A])
})

test("a playlist's songs play in its order: loaded ones reused, the rest asked by address, gone ones skipped", async () => {
  const p = parsePlaylist(ev(acid))
  const known = [parseSong(song(A, "acid-bench-1", "Acid Bench"))]
  const asked = []
  const query = async (urls, f) => { asked.push(f); return [song(B, "acid-ocean-2", "Acid Ocean"), song(B, "other", "Not In It")] }
  const songs = await playlistSongs(p, known, ["wss://r"], { query })
  assert.deepEqual(songs.map(s => s.title), ["Acid Ocean", "Acid Bench"], "acid-alert-0 was not found")
  assert.deepEqual(asked.map(f => [f.authors, f["#d"]]).sort(), [[[A], ["acid-alert-0"]], [[B], ["acid-ocean-2"]]].sort())
})
