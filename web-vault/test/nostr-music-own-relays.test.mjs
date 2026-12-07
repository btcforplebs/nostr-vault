// The Music tab also reads our own relays (RESEARCH/NV_MUSIC_TAB_CHECK_2026_12_07.md fixes 1, 2): Logen's BTCforPlebs
// song sat on primal + btcforplebs while the account's 10002 named only localhost + nos.lol, so it was never asked
// where it lives. Your own songs are in the list, and one you publish goes in at once.
import { test } from "node:test"
import assert from "node:assert/strict"
import { followsSongs, musicRelayPlan, ownMusicRelays } from "../src/readers/nostr-music.js"
import { forgetFollowsSongs, heldFollows, insertPublished } from "../src/readers/follows-songs-hold.js"
import { announcePublished, onPublished } from "../src/net/published-events.js"

const PRIMAL = "wss://relay.primal.net", BFP = "wss://relay.btcforplebs.com"
const song = (pubkey, d = "s1", extra = {}) => ({
  id: `${pubkey}-${d}`, kind: 36787, pubkey, created_at: 1796643730, content: "Hidden track b9",
  tags: [["d", d], ["title", "untitled"], ["url", "https://cdn.example.org/a.mp3"]], ...extra,
})

test("our own relays are the recommended pair plus the account's write relays, never loopback or nos.lol-style junk", () => {
  assert.deepEqual(ownMusicRelays(["wss://relay.example.org", "ws://localhost:3355", PRIMAL]), [PRIMAL, BFP, "wss://relay.example.org"])
  assert.deepEqual(ownMusicRelays(undefined), [PRIMAL, BFP])
})

test("an author with a stale list is asked on our own relays too", () => {
  const lists = new Map([["bfp", ["ws://localhost:3355", "wss://relay.stale.example"]]])
  const plan = musicRelayPlan(["bfp", "x"], lists, [PRIMAL], [PRIMAL, BFP])
  assert.deepEqual(plan.get(PRIMAL), ["bfp", "x"])
  assert.deepEqual(plan.get(BFP), ["bfp", "x"])
  assert.deepEqual(plan.get("wss://relay.stale.example"), ["bfp"], "the author's own list is still asked")
})

test("an own relay the plan already has, spelled with a trailing slash, is asked once", () => {
  const plan = musicRelayPlan(["a"], new Map(), [`${PRIMAL}/`], [PRIMAL])
  assert.deepEqual([...plan.keys()], [`${PRIMAL}/`])
})

test("the BTCforPlebs case: the song on primal + btcforplebs is found, and your own songs come too", async () => {
  const held = { [PRIMAL]: [song("bfp"), song("me", "mine")], [BFP]: [song("bfp")] }
  const query = async ([url], f) => (held[url] ?? []).filter(e => f.authors.includes(e.pubkey))
  const fetchLists = async () => new Map([["bfp", ["ws://localhost:3355", "wss://nos.example"]]])
  const songs = await followsSongs({ follows: ["bfp"], me: "me", readRelays: ["wss://nos.example"], ownRelays: [PRIMAL, BFP], query, fetchLists })
  assert.deepEqual(songs.map(s => s.address).sort(), ["36787:bfp:s1", "36787:me:mine"])
  const without = await followsSongs({ follows: ["bfp"], readRelays: ["wss://nos.example"], query, fetchLists })
  assert.deepEqual(without, [], "before: only the stale list was asked")
})

test("a published song is told to listeners; one that throws never stops the rest", () => {
  const got = []
  const off1 = onPublished(() => { throw new Error("boom") })
  const off2 = onPublished(ev => got.push(ev.id))
  announcePublished({ id: "e1" })
  off1(); off2()
  announcePublished({ id: "e2" })
  assert.deepEqual(got, ["e1"])
})

test("insertPublished puts a new song in the held list at once and makes the next visit read again", async () => {
  forgetFollowsSongs()
  assert.equal(insertPublished(song("me")), null, "nothing held yet: the next read finds it")
  let loads = 0
  const load = () => { loads++; return { songs: Promise.resolve([]), lists: Promise.resolve([]) } }
  heldFollows("me|1|bfp", load, 1000)
  assert.equal(heldFollows("me|1|bfp", load, 2000).at, 1000, "reused inside ten minutes")
  assert.equal(insertPublished({ kind: 1, id: "n", pubkey: "me", tags: [], content: "hi" }, "me|1|bfp"), null, "a note is not a song")
  assert.equal(insertPublished(song("me"), "other|0|"), null, "another account's list is left alone")
  const after = insertPublished(song("me"), "me|1|bfp")
  assert.deepEqual((await after.songs).map(s => s.address), ["36787:me:s1"])
  heldFollows("me|1|bfp", load, 3000)
  assert.equal(loads, 2, "the next visit reads again")
  forgetFollowsSongs()
})
