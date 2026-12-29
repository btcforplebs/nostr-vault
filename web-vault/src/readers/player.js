// The Music player (the iPhone's MusicPlayerService): one audio element for the page, a queue, play/pause, previous
// and next, and on to the next song when one ends. It lives outside the Music screen, so switching feeds keeps the
// song playing. Wavlake's mediaUrl is a plain MP3. Every song that starts puts its artist in Your artists. Shuffle,
// repeat (off / all / one) and stop work as the iPhone's toggleShuffle, cycleRepeat and stop. A live stream can be
// minimized into it too (the iPhone's playLive): its sound plays here, through hls.js where the browser needs it. So
// can a note's, Vault or DM video (playVideo): its sound carries on from where it was, once, with seeking.
import { meshAway } from "../net/mesh-host.js"
import { rememberRecent, trackArtist } from "./wavlake.js"
import { attachHls, playMode } from "./hls.js"
import { holdBlob, releaseBlob } from "./blob-hold.js"
import { dropIfBar, heldLive } from "./live-video.js"
import { ROOM_HOLD_TEXT, onRoomHold, roomHoldsPlayer } from "./player-guard.js"
import { SKIP_BACK, SKIP_FORWARD, allowsSpeed, clampedSpeed, itemNoun, loadErrorText, nextSpeed, resumeStore, skipTarget, skipsBySeconds } from "./audio-playback.js"
const listeners = new Map() // listener → wants the playing position (time) as it moves
let audio = null
let stopHls = null // the hls.js feeding a minimized stream, when the browser can't play HLS itself
let hlsGaveUp = false // that hls.js stopped for good: Play builds a new one rather than playing an empty element
let loadFailed = false // the item's file didn't load: Play asks for it again, where a paused element would stay silent
let placed = true // false while an episode that resumes hasn't reached its saved place, so 0:00 isn't kept over it
let hlsLoad // how hls.js is loaded: attachHls's own import unless a test sets one (setHlsLoader)
// A live window's own <video>, minimized (live-video.js): the bar plays and pauses it instead of the audio element,
// so the stream carries on with no reload. { video, unwire }.
let adopted = null
/** What the bar drives now: a minimized stream's own element, else the page's audio element. */
const media = () => adopted?.video ?? element()
const EMPTY = { queue: [], index: -1, playing: false, time: 0, duration: 0, error: "", shuffled: false, repeat: "off", unshuffled: [], rate: 1 }
// Where each episode was left (Audio plan B2), made on first use so tests and the build never touch storage early.
let resume = null
const places = () => (resume ??= resumeStore())
let state = { ...EMPTY }
export const REPEATS = ["off", "all", "one"]

// The position moves 4× a second while anything plays. Only listeners that draw it (the bar's progress, Now Playing)
// hear those ticks, nobody does for a live stream (no position) or while the page is hidden; showing the page
// catches them up once
// (perf review 2026-12-02 #6: every list on the page re-rendered and re-laid-out at 4 Hz, hidden too).
const isTick = patch => { for (const k in patch) if (k !== "time") return false; return true }
const pageHidden = () => globalThis.document?.visibilityState === "hidden"
const set = patch => {
  state = { ...state, ...patch }
  const tick = isTick(patch)
  if (tick && (pageHidden() || current()?.live)) return // a live stream shows no position
  for (const [f, time] of listeners) if (!tick || time) f(state)
}
const catchUp = () => { if (!pageHidden()) for (const [f, time] of listeners) if (time) f(state) }
export const playerState = () => state
/** `f` hears every change; with `time`, also every move of the position (only what draws it should ask). */
export function onPlayer(f, { time = false } = {}) { listeners.set(f, time); return () => listeners.delete(f) }
export const current = (s = state) => s.queue[s.index] ?? null

/** The page's audio element, made on first use. `make` is for tests. */
export function element(make = () => new Audio()) {
  if (audio) return audio
  audio = make()
  audio.preload = "none"
  globalThis.document?.addEventListener?.("visibilitychange", catchUp)
  // Playing takes the lock screen and media keys back (a live window may have cleared them, see makeWayForLive).
  // A live voice room holds the player (player-guard.js): anything that starts it anyway (media keys) stops at once.
  audio.addEventListener("play", () => { if (roomHoldsPlayer()) { audio.pause(); set({ playing: false, error: ROOM_HOLD_TEXT }); return } set({ playing: true, error: "" }); if (current()) nowPlaying(current()); playbackState("playing") })
  audio.addEventListener("pause", () => { set({ playing: false }); notePlace(true); if (current()) playbackState("paused") })
  audio.addEventListener("timeupdate", () => { set({ time: audio.currentTime || 0 }); notePlace(false) })
  audio.addEventListener("durationchange", () => set({ duration: Number.isFinite(audio.duration) ? audio.duration : 0 }))
  audio.addEventListener("ended", ended)
  audio.addEventListener("error", () => { if (adopted) return; if (!current()?.live || !stopHls) { loadFailed = true; set({ playing: false, error: loadErrorText(current()) }) } })
  return audio
}

/** Loads the queue's item at `index`; `from`: where a second try carries on. */
function load(index, from = 0) {
  const t = state.queue[index]
  if (!t) return
  dropAdopted()
  const a = element()
  // An episode picks up where it was left (Audio plan B2), as a minimized video does at its time.
  const start = from || (t.video ? t.at ?? 0 : (!t.live && places().start(t)) || 0)
  loadFailed = false
  placed = !(start > 0)
  const rate = allowsSpeed(t) ? clampedSpeed(t.rate ?? 1) : 1
  set({ index, time: start, duration: t.duration ?? 0, error: "", rate })
  a.defaultPlaybackRate = rate
  a.playbackRate = rate
  stopHls?.(); stopHls = null
  hlsGaveUp = false
  // A .fips file is never asked for: its name would go to DNS (net/mesh-host.js).
  if (meshAway(t.mediaUrl)) {
    a.pause(); a.removeAttribute?.("src"); a.load?.()
    loadFailed = true
    set({ playing: false, error: loadErrorText(t) })
    return
  }
  nowPlaying(t)
  if (!t.live && !t.video && !skipsBySeconds(t)) rememberRecent(trackArtist(t))
  if (start > 0) {
    // A position before the file's length is known is lost: seek once there is one.
    a.addEventListener?.("loadedmetadata", () => { if (current() === t) { a.currentTime = start; a.playbackRate = rate; placed = true } }, { once: true })
  }
  if (t.live && playMode(a) === "hlsjs") {
    // hls.js loads itself and the stream first: playing before that plays nothing, so play once there is something.
    // The song before goes quiet now, not when (or if) the stream arrives.
    a.pause()
    a.removeAttribute?.("src")
    a.load?.()
    a.addEventListener?.("loadedmetadata", () => { if (current() === t && !roomHoldsPlayer()) a.play()?.catch?.(() => {}) }, { once: true })
    // Sound only: the audio rendition (or the smallest picture), not the full video (perf review 2026-12-02 #2).
    stopHls = attachHls(a, t.mediaUrl, () => { hlsGaveUp = true; set({ playing: false, error: "The stream didn't load." }) }, hlsLoad, { soundOnly: true })
    return
  }
  a.src = t.mediaUrl
  // In a voice room the song loads paused, ready to play once the room is left (player-guard.js).
  if (roomHoldsPlayer()) { a.preload = "metadata"; a.load?.(); set({ playing: false, error: ROOM_HOLD_TEXT }); return }
  const p = a.play()
  if (p?.catch) p.catch(e => { if (e?.name !== "AbortError") set({ playing: false, error: `Press play to start the ${itemNoun(current())}.` }) })
}

/** The phone's lock screen and the desktop's media keys (Media Session), as the iPhone's lock-screen controls. */
function nowPlaying(t, ms = globalThis.navigator?.mediaSession) {
  if (!ms || typeof MediaMetadata === "undefined") return
  ms.metadata = new MediaMetadata({ title: t.title, artist: t.artist, album: t.albumTitle ?? "", artwork: t.art && !meshAway(t.art) ? [{ src: t.art }] : [] })
  // Play plays and Pause pauses: a toggle under the Play key would start a paused song over whatever else is on.
  for (const [action, f] of [["play", play], ["pause", pause], ["nexttrack", next], ["previoustrack", previous]]) {
    try { ms.setActionHandler(action, f) } catch {}
  }
  // Episodes and web pages: the lock screen skips back 15 / forward 30 (Audio plan B2); songs keep next/previous.
  const skips = skipsBySeconds(t)
  for (const [action, by] of [["seekbackward", -SKIP_BACK], ["seekforward", SKIP_FORWARD]]) {
    try { ms.setActionHandler(action, skips ? () => skip(by) : null) } catch {}
  }
}

const ACTIONS = ["play", "pause", "nexttrack", "previoustrack", "seekbackward", "seekforward"]

/** Lets go of the lock screen and media keys: no title, no handlers, so they no longer drive (or show) this player. */
export function releaseSession(ms = globalThis.navigator?.mediaSession) {
  if (!ms) return
  ms.metadata = null
  for (const action of ACTIONS) { try { ms.setActionHandler(action, null) } catch {} }
  try { ms.playbackState = "none" } catch {}
}

function playbackState(value, ms = globalThis.navigator?.mediaSession) {
  if (ms) try { ms.playbackState = value } catch {}
}

/** Keeps the current episode's place (written every 10 s, and on pause). */
function notePlace(flush) {
  const t = current()
  if (!t || t.live || t.video || !audio) return
  if (!placed && !(audio.currentTime > 0)) return // never opened: its saved place stands
  places().note(t, audio.currentTime || 0, Number.isFinite(audio.duration) ? audio.duration : t.duration ?? 0, flush)
}

/** Back or forward `seconds` within the item, never past either end. */
export function skip(seconds) {
  const t = current()
  if (!t || t.live) return
  const a = element()
  const total = Number.isFinite(a.duration) && a.duration > 0 ? a.duration : t.duration ?? 0
  a.currentTime = skipTarget(a.currentTime || 0, seconds, total)
  set({ time: a.currentTime })
  notePlace(false)
}

/** 1× → 1.25× → 1.5× → 1.75× → 2× → 1×, for episodes; kept with the item in the queue. */
export function cycleSpeed() {
  const t = current()
  if (!allowsSpeed(t)) return
  const rate = nextSpeed(state.rate)
  const a = element()
  a.defaultPlaybackRate = rate
  a.playbackRate = rate
  const queue = state.queue.slice()
  queue[state.index] = { ...t, rate }
  set({ queue, rate })
}

/** Play `tracks` from `at`: the list becomes the queue, so Next walks on through it. Pressing the song already
 *  playing toggles it instead. */
export function playList(tracks, at = 0) {
  const t = tracks[at]
  if (!t) return
  if (current()?.id === t.id) return toggle()
  const gone = state.queue
  state = { ...state, queue: tracks.slice(), shuffled: false, unshuffled: [] }
  release(gone)
  load(at)
}

/** A live stream as a player item: no duration, no seeking, no queue. `stream` is live.js parseStream's. */
export const liveItem = (stream, hostName = "") => ({
  id: `live:${stream.address}`, live: true, title: stream.title || "Untitled stream", artist: hostName || "Live", art: stream.image ?? null,
  mediaUrl: stream.streaming, duration: null, stream,
})

/** Minimize: the stream's sound carries on in the player while you browse (the iPhone's playLive). `held`: the
 *  window's own element (live-video.js giveToBar), which the bar then drives as it is, with no new player and no
 *  gap; without one the bar loads the stream itself. */
export function playLive(stream, hostName, held = null) {
  if (!stream?.streaming) return
  const gone = state.queue
  state = { ...state, queue: [liveItem(stream, hostName)], shuffled: false, unshuffled: [] }
  release(gone)
  if (held?.video) return adopt(held)
  load(0)
}

/** The bar takes a live window's element as it plays (playLive with `held`). */
function adopt(h) {
  dropAdopted()
  const a = element()
  if (!a.paused) a.pause()
  stopHls?.(); stopHls = null
  hlsGaveUp = false
  const v = h.video
  const on = {
    play: () => { if (roomHoldsPlayer()) { v.pause(); set({ playing: false, error: ROOM_HOLD_TEXT }); return } set({ playing: true, error: "" }); if (current()) nowPlaying(current()); playbackState("playing") },
    pause: () => { set({ playing: false }); if (current()) playbackState("paused") },
    ended: () => stop(),
  }
  for (const k in on) v.addEventListener?.(k, on[k])
  adopted = { video: v, unwire: () => { for (const k in on) v.removeEventListener?.(k, on[k]) } }
  // Gave up for good: let it go, and Play (restartDeadStream) loads the stream in the bar's own way.
  h.onFail = () => { if (adopted?.video !== v) return; dropAdopted(); hlsGaveUp = true; set({ playing: false, error: "The stream didn't load." }) }
  set({ index: 0, time: 0, duration: 0, error: "", rate: 1, playing: !v.paused })
  nowPlaying(current())
  playbackState(v.paused ? "paused" : "playing")
  if (roomHoldsPlayer() && !v.paused) v.pause()
}

/** The bar stops driving the adopted element (without touching it). -> that element, or null */
function letGo() {
  const v = adopted?.video ?? null
  adopted?.unwire()
  adopted = null
  return v
}

/** The bar is done with the adopted element: it stops, unless a window has taken it back. */
function dropAdopted() { const v = letGo(); if (v) dropIfBar(v) }

/** A note's or file's video as a player item: its sound plays once (no loop), from `at`, and seeks like a song.
 *  `meta`: { title?, author? (pubkey), art? }. */
export const videoItem = (url, at = 0, meta = {}) => ({
  id: `video:${url}`, video: true, title: meta.title || "Video", artist: meta.artist || "", author: meta.author ?? null, art: meta.art ?? null,
  mediaUrl: url, duration: null, at: Math.max(0, Number(at) || 0),
})

/** Minimize a video (live's Minimize for a clip): its sound carries on in the player from `at` seconds. A blob: URL
 *  (a DM video, decrypted in the page) is held while the player has it, so closing the chat doesn't end it. */
export function playVideo(url, at = 0, meta = {}) {
  if (!url) return
  const t = videoItem(url, at, meta)
  holdBlob(url)
  const gone = state.queue
  state = { ...state, queue: [t], shuffled: false, unshuffled: [] }
  release(gone)
  load(0)
}

/** The minimized stream at `address`, if that's what is playing. */
export const liveAt = (address, s = state) => (current(s)?.live && current(s).stream.address === address ? current(s) : null)

/** Fisher–Yates; `random` is for tests. */
export function shuffled(list, random = Math.random) {
  const out = list.slice()
  for (let i = out.length - 1; i > 0; i--) { const j = Math.floor(random() * (i + 1)); [out[i], out[j]] = [out[j], out[i]] }
  return out
}

/** Plays `tracks` in a random order with shuffle on, so turning it off goes back to the list's own order. */
export function playShuffled(tracks, random) {
  if (!tracks.length) return
  const gone = state.queue
  state = { ...state, queue: shuffled(tracks, random), shuffled: true, unshuffled: tracks.slice() }
  release(gone)
  load(0)
}

/** Shuffles everything but the song playing, which stays on top and keeps playing; off puts the list's order back
 *  with the current song in its place. */
export function toggleShuffle(random) {
  const t = current()
  if (!t || t.live || t.video) return
  if (state.shuffled) {
    const back = state.unshuffled.length ? state.unshuffled : state.queue
    set({ queue: back, index: Math.max(0, back.findIndex(x => x.id === t.id)), shuffled: false, unshuffled: [] })
  } else {
    const rest = state.queue.filter((_, i) => i !== state.index)
    set({ unshuffled: state.queue, queue: [t, ...shuffled(rest, random)], index: 0, shuffled: true })
  }
}

/** The songs after this one, with their places in the queue (NowPlayingView's Up Next). */
export const upNext = (s = state) => s.queue.slice(s.index + 1).map((track, i) => ({ track, position: s.index + 1 + i }))

/** Plays the queue's song at `position`, from Up Next. */
export function jump(position) {
  if (position === state.index || !state.queue[position]) return
  load(position)
}

/** Off → repeat all → repeat one → off. */
export const cycleRepeat = () => set({ repeat: REPEATS[(REPEATS.indexOf(state.repeat) + 1) % REPEATS.length] })

/** Is there a song after this one: later in the queue, or round again under repeat all. */
export const hasNext = (s = state) => !current(s)?.live && !current(s)?.video && (s.index + 1 < s.queue.length || (s.repeat === "all" && s.queue.length > 0))

/** Stops and clears the queue; the player bar goes away. Repeat stays as chosen, as on the iPhone. */
export function stop() {
  notePlace(true)
  if (adopted) adopted.video.pause()
  dropAdopted()
  const a = element()
  a.pause()
  stopHls?.(); stopHls = null
  a.removeAttribute?.("src")
  clear()
}

/** No item: the bar goes away and the lock screen lets go. */
function clear() {
  const gone = state.queue
  set({ ...EMPTY, repeat: state.repeat })
  release(gone)
  releaseSession()
}

/** A live window is opening: the bar goes quiet so the two never play together. A minimized stream
 *  (this one, or another) stops, since its window is the place to watch it; a song, episode or video pauses and stays
 *  in the bar, and gives the media keys up until it plays again. `address`: the window's stream. When the window has
 *  just taken back the element the bar was driving for it (live-video.js takeLive), the bar only lets go: the
 *  stream plays on in the window with no gap. */
export function makeWayForLive(address) {
  const t = current()
  if (!t) return
  if (t.live && adopted && t.stream.address === address && heldLive(address)?.video === adopted.video) { letGo(); return clear() }
  if (t.live) return stop()
  if (!element().paused) pause()
  releaseSession()
}

/** Lets go of the blob: URLs a queue held (playVideo, a message's locked audio), once it is no longer the player's. */
function release(queue) { for (const t of queue) if ((t.video || t.source?.kind === "message") && !state.queue.includes(t)) releaseBlob(t.mediaUrl) }

function ended() {
  if (current()?.live || current()?.video) return stop() // the stream ended; a video plays once
  if (current()) places().finish(current()) // played to the end: next time starts over
  const a = element()
  if (state.repeat === "one") { a.currentTime = 0; const p = a.play(); if (p?.catch) p.catch(() => {}); return }
  next()
}

/** A minimized stream whose hls.js gave up, or a song, episode or video that didn't load: Play (the bar's, the lock
 *  screen's, the song's own) loads it again. */
const restartDeadStream = () => (current()?.live && hlsGaveUp ? (load(state.index), true) : loadFailed && current() ? (load(state.index, state.time), true) : false)

/** In a live voice room Play says why it waits instead of playing (player-guard.js). -> held */
const heldByRoom = () => { if (!roomHoldsPlayer() || !current()) return false; set({ playing: false, error: ROOM_HOLD_TEXT }); return true }
// The room going live pauses the player; leaving clears the "after you leave" line.
onRoomHold(on => {
  if (on) { if (adopted && !adopted.video.paused) adopted.video.pause(); if (audio && !audio.paused) audio.pause() }
  else if (state.error === ROOM_HOLD_TEXT) set({ error: "" })
})

export function play() {
  const a = media()
  if (heldByRoom() || restartDeadStream() || !current() || !a.paused) return
  const p = a.play()
  if (p?.catch) p.catch(() => {})
}

export function pause() { const a = media(); if (current() && !a.paused) a.pause() }

export function toggle() {
  const a = media()
  if (!current()) return
  if (a.paused && heldByRoom()) return
  if (restartDeadStream()) return
  if (a.paused) { const p = a.play(); if (p?.catch) p.catch(() => {}) } else a.pause()
}

/** Next song; under repeat all the end of the queue goes round to the first, otherwise it stops there. */
export function next() {
  if (current()?.live || current()?.video) return
  if (state.index + 1 < state.queue.length) load(state.index + 1)
  else if (hasNext()) load(0)
  else { const a = element(); a.pause(); a.currentTime = 0; set({ playing: false }) }
}

/** Past three seconds, back to the start of this song; otherwise the song before. */
export function previous() {
  if (current()?.live) return
  const a = element()
  if (a.currentTime > 3 || state.index <= 0) { a.currentTime = 0; return }
  load(state.index - 1)
}

export function seek(seconds) { const a = element(); if (current() && !current().live) a.currentTime = Math.max(0, seconds) }

/** For tests: forget the element and the queue. */
export function resetPlayer() { letGo(); stopHls?.(); stopHls = null; hlsGaveUp = false; loadFailed = false; placed = true; audio = null; resume = null; const gone = state.queue; state = { ...EMPTY }; release(gone); for (const f of listeners.keys()) f(state) }

/** For tests: how hls.js is loaded (undefined: the real import). */
export function setHlsLoader(load) { hlsLoad = load }
