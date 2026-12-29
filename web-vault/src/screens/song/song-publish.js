// The web Song form's logic (SongPublishScreen.jsx; Apple NewSongView + SongSplitEditor #3147/#3223, Android
// NewSongPage + ZapSplitEditor #3224): what stops Publish, the split rows, and the unsigned kind 36787 it signs
// (net/audio-publish.js songEvent). Kept free of the page so the tests can build the event.
import { newGuid, songEvent } from "../../net/audio-publish.js"
import { splitsFromDraft } from "../../readers/zap-splits.js"
import { pictureProblem } from "../podcasts/podcast-publish.js"

export const EMPTY_SONG = { title: "", artist: "", album: "", track: "", genre: "", notes: "", art: "", splits: [] }

/** A file name as a title: no extension, _ and - as spaces (PickedAudioFile.title). */
export const titleFromFile = name => String(name ?? "").replace(/\.[^.]+$/, "").replace(/[_-]+/g, " ").replace(/\s+/g, " ").trim()

/** "3" -> 3; "" -> null; anything else -> NaN (the form says so). */
export function trackNumber(raw) {
  const t = String(raw ?? "").trim()
  if (!t) return null
  return /^\d+$/.test(t) && Number(t) > 0 ? Number(t) : NaN
}

/** Why Publish is off, or null. `upload`: { state: "none" | "sending" | "done" | "failed" }. */
export function songProblem(form, upload, art) {
  if (upload?.state !== "done") return upload?.state === "sending" ? "Wait for the upload to finish." : "Choose an audio file."
  if (!form.title.trim()) return "Give the song a title."
  if (Number.isNaN(trackNumber(form.track))) return "The track number is a whole number from 1."
  return pictureProblem(art)
}

/** The split editor's Add: the person `entry` names (npub, nostr:npub or hex), at weight 1. Adding the first person
 *  adds you too, so you keep a share unless you take yourself out (SongSplitEditor.add).
 *  -> { splits, error } with `splits` the new list. */
export function addSplit(splits, entry, owner) {
  const { splits: [one] = [], error } = splitsFromDraft([{ who: entry, weight: "1" }])
  if (error || !one) return { splits, error: error ?? "That isn't an npub." }
  if (splits.some(s => s.pubkey === one.pubkey)) return { splits, error: "Already in the split." }
  const me = String(owner ?? "").toLowerCase()
  const start = !splits.length && me && one.pubkey !== me ? [{ pubkey: me, relay: null, weight: 1 }] : []
  return { splits: [...splits, ...start, one], error: null }
}

/** A row's weight, kept to whole numbers 1 to 100 (the Apple stepper's range). */
export const clampWeight = v => Math.min(100, Math.max(1, Math.round(Number(v) || 1)))

/** Each row's share, whole percent (SongZapSplit.percent). */
export function splitPercent(split, splits) {
  const sum = splits.reduce((n, s) => n + s.weight, 0)
  return sum > 0 ? Math.round((100 * split.weight) / sum) : 0
}

/** The unsigned song event: `audio` is publishAudio's result. A split that is only you is no split (zap tags left
 *  out, every zap goes to you as before). `d` is for tests. */
export function songTemplate(form, audio, owner, { d = newGuid(), splitRelay } = {}) {
  const me = String(owner ?? "").toLowerCase()
  const splits = form.splits.length === 1 && form.splits[0].pubkey === me ? [] : form.splits
  return songEvent({
    d, title: form.title.trim(), artist: form.artist.trim() || undefined, album: form.album.trim() || undefined,
    image: form.art || undefined, audio, trackNumber: trackNumber(form.track) ?? undefined,
    genres: form.genre.trim() ? [form.genre.trim()] : [], notes: form.notes, splits, splitRelay,
  })
}
