// Audio plan B3 (web): songs posted on Nostr, from the same live samples as iPhone NostrTrackTests and Android
// NostrTrackTest, the per-author relay plan, blocks and mutes, and the profile Music tab.
import { test } from "node:test"
import assert from "node:assert/strict"
import { MUSIC_FALLBACK_RELAY, SONG_PAGE, followsSongs, latestSongs, musicRelayPlan, parseSong, personSongs, seconds, songItem, visibleSongs, withoutWavlake } from "../src/readers/nostr-music.js"
import { muteSet } from "../src/net/blocks.js"
import { visibleTabs, isNoteTab } from "../src/net/profile-tabs.js"

const hash = "66b2b0bf783599cc4e61abd4a277fcb89594001b12bd3444a802dc99e9b25b16"
const blossom = [
  ["d", "count-me-incorrectly-66b2b0bf783599cc"], ["artist", "Chaoticka"],
  ["url", `https://blossom.primal.net/${hash}.mp3`], ["image", "https://blossom.primal.net/a58f.png"], ["duration", "178"],
  ["imeta", `url https://blossom.primal.net/${hash}.mp3`, "m audio/mpeg"], ["imeta", "url https://blossom.primal.net/a58f.png", "m image/png"],
  ["fallback", `https://cdn.nostrcheck.me/${hash}.mp3`], ["title", "Count Me Incorrectly"], ["t", "Punk"],
]
const ev = (tags, { kind = 36787, created_at = 100, id = "e1", pubkey = "AB" } = {}) => ({ kind, created_at, id, pubkey, tags, content: "" })

test("a Blossom song", () => {
  const s = parseSong(ev(blossom))
  assert.equal(s.title, "Count Me Incorrectly")
  assert.equal(s.artist, "Chaoticka")
  assert.deepEqual(s.fallbacks, [`https://cdn.nostrcheck.me/${hash}.mp3`], "the image imeta is not a fallback")
  assert.equal(s.duration, 178)
  assert.equal(s.address, "36787:ab:count-me-incorrectly-66b2b0bf783599cc")
  assert.deepEqual(s.hashtags, ["punk"])
  assert.equal(s.wavlakeId, null)
})

test("a paywalled Wavlake song is a preview with its page", () => {
  const s = parseSong(ev([
    ["d", "D6880D49-8480-48c3-a729-08ebd4dfbee1"], ["title", "Let It Land"], ["access_mode", "paywall"],
    ["url", "https://stream.wavlake.com/v1/audio/d6880d49-8480-48c3-a729-08ebd4dfbee1?preview=true"], ["client", "wavlake"],
    ["alt", "Music track: Let It Land. Full song: https://wavlake.com/track/naddr1qvzq"],
  ]))
  assert.ok(s.isPreview)
  assert.ok(s.audioUrl.endsWith("?preview=true"))
  assert.equal(s.pageUrl, "https://wavlake.com/track/naddr1qvzq")
  assert.equal(s.wavlakeId, "d6880d49-8480-48c3-a729-08ebd4dfbee1")
})

test("a zapstr song with its length in milliseconds; not-songs are dropped", () => {
  const s = parseSong(ev([["d", "nova"], ["title", "The Last Will"], ["media", "https://r.ai/m.mp3"], ["url", "https://r.ai/m.mp3"], ["duration", "179775"]], { kind: 31337 }))
  assert.equal(s.duration, 180)
  assert.deepEqual(s.fallbacks, [])
  assert.equal(parseSong(ev([["d", "b988"]], { kind: 31337 })), null, "a reused 31337")
  assert.equal(parseSong(ev([["d", "x"], ["title", "Pic"], ["url", "https://e.com/a.jpg"]], { kind: 31337 })), null)
  assert.equal(parseSong(ev(blossom.filter(t => t[0] !== "title"))), null)
  assert.equal(parseSong(ev([["d", "x"], ["title", "T"], ["url", "ipfs://abc.mp3"]])), null)
  assert.equal(parseSong(ev([["url", "https://a.b/n.m4a"], ["subject", "Audio Note"]], { kind: 1808 })), null, "voice notes")
  assert.equal(seconds("84.5"), 85)
  assert.equal(seconds("0"), null)
})

test("the newest version of each address, newest first; Wavlake's own songs once", () => {
  const old = parseSong(ev(blossom, { created_at: 100, id: "a" }))
  const neu = parseSong(ev(blossom.map(t => (t[0] === "title" ? ["title", "Count Me In"] : t)), { created_at: 200, id: "b" }))
  const other = parseSong(ev([["d", "y"], ["title", "Y"], ["url", "https://e.com/y.mp3"]], { created_at: 150, id: "c" }))
  assert.deepEqual(latestSongs([old, other, neu]).map(s => s.title), ["Count Me In", "Y"])
  const wl = parseSong(ev([["d", "ABC"], ["title", "W"], ["client", "wavlake"], ["url", "https://stream.wavlake.com/v1/audio/abc"]]))
  assert.deepEqual(withoutWavlake([wl, other], new Set(["abc"])).map(s => s.title), ["Y"])
})

test("blocks and mutes hide songs", () => {
  const s = parseSong(ev(blossom, { pubkey: "a".repeat(64) }))
  assert.equal(visibleSongs([s], new Set(["a".repeat(64)])).length, 0, "blocked author")
  assert.equal(visibleSongs([s], muteSet([], [["word", "incorrectly"]])).length, 0, "muted word in the title")
  assert.equal(visibleSongs([s], muteSet([], [["t", "punk"]])).length, 0, "muted hashtag")
  assert.equal(visibleSongs([s], muteSet([], [["word", "class"]])).length, 1)
})

test("a listed author is asked only on its own relays; an unlisted one on your read relays", () => {
  const plan = musicRelayPlan(["a", "b", "c"], new Map([["a", ["wss://relay.btcforplebs.com"]], ["b", ["wss://relay.example.org"]]]),
    ["wss://relay.btcforplebs.com", "wss://relay.primal.net"])
  assert.deepEqual(plan.get("wss://relay.btcforplebs.com"), ["a", "c"])
  assert.deepEqual(plan.get("wss://relay.primal.net"), ["c"])
  assert.deepEqual(plan.get("wss://relay.example.org"), ["b"])
})

test("follows' songs are asked per relay for that relay's authors only, others' events dropped", async () => {
  const asked = []
  const query = async (urls, f) => { asked.push([urls[0], f.authors]); return [ev(blossom, { pubkey: f.authors[0] }), ev(blossom, { pubkey: "stranger", id: "s" })] }
  const songs = await followsSongs({ follows: ["a"], readRelays: ["wss://relay.primal.net"], query, fetchLists: async () => new Map() })
  assert.deepEqual(asked, [["wss://relay.primal.net", ["a"]]], "a follow with songs on their own relays is not asked elsewhere")
  assert.deepEqual(songs.map(s => s.pubkey), ["a"])
  assert.equal(songItem(songs[0]).source.kind, "nostrTrack")
})

test("the profile Music tab shows only with songs, and is not a note tab", async () => {
  const songs = await personSongs("p", ["wss://r"], { query: async () => [ev(blossom, { pubkey: "p" })] })
  assert.equal(songs.length, 1)
  assert.ok(visibleTabs([], [], false, songs).some(t => t.id === "music"))
  assert.ok(!visibleTabs([], [], false, []).some(t => t.id === "music"))
  assert.ok(!isNoteTab("music"))
})

// gruuv fit (RESEARCH NV_GRUUV_FIT_2026_12_05): soft deletes and album track order.
test("a soft-deleted song is gone, even when an older live copy is on another relay", () => {
  const live = parseSong(ev(blossom, { created_at: 100, id: "a" }))
  const gone = parseSong(ev([...blossom, ["deleted"]], { created_at: 200, id: "b" }))
  assert.equal(gone.deleted, true)
  assert.deepEqual(latestSongs([live, gone]), [])
  assert.deepEqual(latestSongs([gone, live]), [])
  assert.equal(latestSongs([live]).length, 1)
})

test("an album plays in track_number order, kept where its newest song falls", () => {
  const song = (d, n, at, album = "Kid A", extra = []) =>
    parseSong(ev([["d", d], ["title", d], ["url", `https://e.com/${d}.mp3`], ["album", album], ["track_number", n], ...extra], { created_at: at, id: d }))
  const lone = parseSong(ev([["d", "solo"], ["title", "solo"], ["url", "https://e.com/s.mp3"]], { created_at: 150, id: "solo" }))
  const songs = [song("t3", "3", 300), song("t1", "1/10", 100), song("t2", "2", 200), lone, song("d2t1", "1", 50, "Kid A", [["disc_number", "2"]])]
  assert.deepEqual(latestSongs(songs).map(s => s.d), ["t1", "t2", "t3", "d2t1", "solo"])
  assert.equal(song("x", "07/12", 1).trackNumber, 7)
  assert.equal(song("y", "0", 1).trackNumber, null)
})

// gruuv fit (RESEARCH NV_GRUUV_FIT_2026_12_05): the 500 cap and gruuv's relay as a fallback.
test("a bulk uploader no longer crowds the others out: full pages are read back with until", async () => {
  const bulk = Array.from({ length: SONG_PAGE + 40 }, (_, i) => ev([["d", `b${i}`], ["title", `B${i}`], ["url", `https://e.com/b${i}.mp3`]], { pubkey: "bulk", id: `b${i}`, created_at: 10_000 - i }))
  const quiet = ev([["d", "q"], ["title", "Quiet"], ["url", "https://e.com/q.mp3"]], { pubkey: "quiet", id: "q", created_at: 5 })
  const all = [...bulk, quiet]
  const filters = []
  const query = async (urls, f) => {
    filters.push(f)
    return all.filter(e => f.authors.includes(e.pubkey) && (!f.until || e.created_at <= f.until)).slice(0, f.limit)
  }
  const songs = await followsSongs({ follows: ["bulk", "quiet"], readRelays: ["wss://relay.primal.net"], query, fetchLists: async () => new Map() })
  assert.equal(songs.length, SONG_PAGE + 41)
  assert.ok(songs.some(s => s.pubkey === "quiet"), "the quiet follow's song shows")
  assert.equal(filters.length, 2, "one more page, which comes back short")
  assert.equal(filters[1].until, 10_000 - (SONG_PAGE - 1))
})

test("a follow with no songs on their own relays is asked on gruuv's relay, by author only", async () => {
  const asked = []
  const query = async (urls, f) => {
    asked.push([urls[0], f.authors, Object.keys(f).sort().join(",")])
    if (urls[0] !== MUSIC_FALLBACK_RELAY) return [ev(blossom, { pubkey: "a" })]
    return [ev([["d", "w"], ["title", "Weev"], ["url", "https://e.com/w.mp3"]], { pubkey: "weev", id: "w" }), ev(blossom, { pubkey: "stranger", id: "s" })]
  }
  const songs = await followsSongs({ follows: ["a", "weev"], readRelays: ["wss://relay.primal.net"], query, fetchLists: async () => new Map() })
  assert.deepEqual(asked.filter(a => a[0] === MUSIC_FALLBACK_RELAY).map(a => a[1]), [["weev"]])
  assert.ok(asked.every(a => a[2] === "authors,kinds,limit"), "never an ask without authors")
  assert.deepEqual(songs.map(s => s.pubkey).sort(), ["a", "weev"])
})

// Profile Music shelf (Logen 2026-12-06, RESEARCH NV_PROFILE_MUSIC §4 B): the person's 34139s, shaped like Henrik
// Flyman's Sunami albums (each an ordered list of his own 36787s).
const { latestPlaylists, parsePlaylist, personMusic, profileShelf } = await import("../src/readers/nostr-playlists.js")
const H = "9c73236f".padEnd(64, "0"), X = "ab".repeat(32)
const tune = (pk, d, title, extra = [], at = 50) => ({ kind: 36787, created_at: at, id: `${pk.slice(0, 2)}${d}${at}`, pubkey: pk, content: "",
  tags: [["d", d], ["title", title], ["url", `https://e.com/${d}.mp3`], ...extra] })
const album = (d, title, refs, { pubkey = H, at = 90 } = {}) => ({ kind: 34139, created_at: at, id: `al${d}${at}`, pubkey, content: "",
  tags: [["d", d], ["title", title], ["image", `https://e.com/${d}.jpg`], ["alt", `Playlist: ${title}`], ["public", "true"], ...refs.map(r => ["a", r])] })
const own = d => `36787:${H}:${d}`

test("personMusic: their songs and their albums, in one go, strangers' events left out", async () => {
  const asked = []
  const query = async (urls, f) => {
    asked.push(f.kinds)
    if (f.kinds.includes(34139)) return [album("hem", "Hemtrakter", [own("norrland"), own("fjall")]), album("x", "Not his", [own("norrland")], { pubkey: X })]
    return [tune(H, "fjall", "Fjäll", [], 60), tune(H, "norrland", "Norrland", [], 70), tune(X, "s", "Stranger")]
  }
  const { songs, lists } = await personMusic(H, ["wss://r", "wss://r"], { query })
  assert.deepEqual(asked.map(k => k.join()).sort(), ["34139", "36787,31337"])
  assert.deepEqual(songs.map(s => s.title), ["Norrland", "Fjäll"])
  assert.deepEqual(lists.map(l => l.title), ["Hemtrakter"])
  const shelf = profileShelf(lists, songs, H)
  assert.equal(shelf.label, "Albums")
  assert.deepEqual(shelf.lists[0].tracks.map(s => s.title), ["Norrland", "Fjäll"], "the album's own order, not newest first")
})

test("profileShelf: only their own songs; a list with none found is hidden; any foreign song makes them Playlists", () => {
  const songs = latestSongs([tune(H, "a", "A"), tune(H, "b", "B"), tune(H, "gone", "Gone", [["deleted"]], 99)].map(parseSong))
  const lists = latestPlaylists([
    album("one", "One", [own("b"), `36787:${X}:theirs`, own("a"), own("gone")]),
    album("empty", "Empty", [own("missing")], { at: 80 }),
  ].map(parsePlaylist))
  const shelf = profileShelf(lists, songs, H)
  assert.deepEqual(shelf.lists.map(l => l.title), ["One"])
  assert.deepEqual(shelf.lists[0].tracks.map(s => s.title), ["B", "A"], "the foreign and deleted songs are dropped")
  assert.equal(shelf.label, "Playlists")
  assert.deepEqual(profileShelf(null, songs, H), { label: "Albums", lists: [] })
  assert.equal(profileShelf(lists, songs, X).lists.length, 0, "someone else's lists never show on this profile")
  // Even if a foreign song is loaded, it stays off this person's shelf.
  const withTheirs = [...songs, parseSong(tune(X, "theirs", "Theirs"))]
  assert.deepEqual(profileShelf(lists, withTheirs, H).lists[0].tracks.map(s => s.title), ["B", "A"])
})
