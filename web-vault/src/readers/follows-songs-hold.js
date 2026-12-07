// The Music tab's held "From your follows" read (NostrMusicSection.jsx): one per account and follow set, reused for ten
// minutes. A song this account publishes goes in at once and the next visit reads again.
import { latestSongs, parseSong } from "./nostr-music.js"

export const FRESH_MS = 10 * 60_000
let held = null // { key, at, stale?, songs: Promise, lists: Promise }

/** The held read for `key`, or a new one from `load()` -> { songs, lists } when it's another key or too old. */
export function heldFollows(key, load, now = Date.now()) {
  if (held?.key !== key || held.stale || now - held.at > FRESH_MS) held = { key, at: now, ...load() }
  return held
}

/** A just-published event: a song goes into the held list (for `key` only) and the next visit reads again.
 *  -> the held read with it, or null (not a song, nothing held, another account's). */
export function insertPublished(ev, key = held?.key) {
  const song = parseSong(ev)
  if (!song || !held || held.key !== key) return null
  held = { ...held, stale: true, songs: held.songs.then(s => latestSongs([song, ...s])) }
  return held
}

/** For tests: forget the held load. */
export const forgetFollowsSongs = () => { held = null }
