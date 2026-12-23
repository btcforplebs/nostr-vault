// Speed, skip and resume for the one player (Audio plan B2; iPhone AudioPlaybackRules + AudioResumeStore, Android
// service/audio). A player item may carry `source`: { kind: "wavlake" | "nostrTrack" | "episode" | "web", id }. Live
// streams and minimized videos keep their own flags and have no source. Songs behave as they always have.

/** Speeds the speed button steps through, in order. */
export const SPEEDS = [1, 1.25, 1.5, 1.75, 2]
/** Back 15 s, forward 30 s: the usual podcast-app pair. */
export const SKIP_BACK = 15
export const SKIP_FORWARD = 30

/** Talk, web pages and audio from a message skip by seconds instead of song to song. */
export const skipsBySeconds = t => ["episode", "web", "message"].includes(t?.source?.kind)
/** Speed is for episodes (a web page keeps its own controls). */
export const allowsSpeed = t => t?.source?.kind === "episode"
/** An episode picks up where it was left; songs start over. */
export const remembersPosition = t => t?.source?.kind === "episode"

/** What the player calls the item: "episode" for a podcast episode, "audio" for a message's, "song" for the rest it plays as music. */
export const itemNoun = t => ({ episode: "episode", message: "audio" })[t?.source?.kind] ?? "song"
/** The player's message when the item fails to load. */
export const loadErrorText = t => (t?.live ? "The stream didn't load." : t?.video ? "The video didn't load." : `This ${itemNoun(t)} didn't load.`)

/** The next speed after `rate`, back to 1× after 2×; a speed off the list goes to the next one above it. */
export const nextSpeed = rate => SPEEDS.find(s => s > rate + 0.001) ?? SPEEDS[0]
/** A rate the player may use: on the list, otherwise 1×. */
export const clampedSpeed = rate => (SPEEDS.includes(rate) ? rate : 1)
/** "1×", "1.25×". */
export const speedLabel = rate => `${rate}×`

/** Where a skip of `by` seconds from `time` lands: never before the start, never past a known end. */
export function skipTarget(time, by, duration) {
  const t = Math.max(0, (Number.isFinite(time) ? time : 0) + by)
  return Number.isFinite(duration) && duration > 0 ? Math.min(t, duration) : t
}

export const RESUME_MIN = 15
export const RESUME_FINISHED_MARGIN = 30
export const RESUME_LIMIT = 300

/** Where each episode was left: `{ [id]: { seconds, savedAt } }`. Returns a new map; under 15 s, or within 30 s of a
 *  known end (finished), forgets the place; only the newest 300 are kept. */
export function recordPosition(positions, id, seconds, duration, now = Date.now()) {
  const finished = Number.isFinite(duration) && duration > 0 && seconds >= duration - RESUME_FINISHED_MARGIN
  const next = { ...positions }
  if (!Number.isFinite(seconds) || seconds < RESUME_MIN || finished) { delete next[id]; return next }
  next[id] = { seconds, savedAt: now }
  const keys = Object.keys(next)
  if (keys.length > RESUME_LIMIT) {
    keys.sort((a, b) => next[a].savedAt - next[b].savedAt).slice(0, keys.length - RESUME_LIMIT).forEach(k => delete next[k])
  }
  return next
}

/** The saved place for `id`, in seconds. */
export const positionOf = (positions, id) => positions?.[id]?.seconds ?? null

const KEY = "nv-audio-resume"
const WRITE_EVERY_MS = 10_000

/** The browser's saved places, kept in memory and written at most every 10 s and on pause or stop. */
export function resumeStore(storage = globalThis.localStorage) {
  let positions = {}
  try { positions = JSON.parse(storage?.getItem(KEY) ?? "{}") || {} } catch { positions = {} }
  let dirty = false, lastWrite = 0
  const write = now => { lastWrite = now; if (!dirty) return; try { storage?.setItem(KEY, JSON.stringify(positions)) } catch {}; dirty = false }
  return {
    /** Where `t` starts: its own `resumeAt`, then the saved place. */
    start(t) {
      if (t?.resumeAt > 0.5) return t.resumeAt
      return remembersPosition(t) ? positionOf(positions, t.id) : null
    },
    note(t, seconds, duration, flush = false, now = Date.now()) {
      if (!remembersPosition(t)) return
      const next = recordPosition(positions, t.id, seconds, duration, now)
      if (JSON.stringify(next[t.id]) !== JSON.stringify(positions[t.id]) || Object.keys(next).length !== Object.keys(positions).length) {
        positions = next; dirty = true
      }
      if (flush || now - lastWrite >= WRITE_EVERY_MS) write(now)
    },
    finish(t, now = Date.now()) {
      if (!remembersPosition(t) || !(t.id in positions)) return
      positions = { ...positions }; delete positions[t.id]; dirty = true; write(now)
    },
    positions: () => positions,
  }
}
