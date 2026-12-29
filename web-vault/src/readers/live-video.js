// The live window's one <video> (RESEARCH/NV_LIVE_MINIMIZE_AUDIO_2026_12_16.md, web): one element and one hls.js per
// stream, moved between the window and the player bar instead of a new player each way. Minimize parks the element,
// still playing, in a hidden spot in the page, and the bar drives it (player.js adoptLive). Reopen moves it back into
// the window. Neither move reloads the stream, so there is no gap either way. While parked, hls.js is capped to its
// smallest picture (a level switch at the next fragment, not a reload); the window lifts the cap.
// A media element taken out of the page pauses, so the element is only ever moved from one place in the page to
// another in the same step (moveBefore where the browser has it, else appendChild).
import { meshAway } from "../net/mesh-host.js"
import { attachLiveVideo } from "./hls.js"

let held = null // { address, url, mode, video, stop, owner: "window" | "bar", onFail }

/** The held element for `address`, if there is one. */
export const heldLive = address => (held && held.address === address ? held : null)

/** The window's element for `stream` in `mode` ("native" or "hlsjs"): the one already held for this stream (from the
 *  bar, or a window drawn again), else a new one. Another stream's element is let go first. `make` and `attach` are
 *  for tests. */
export function takeLive(stream, mode, { make = () => document.createElement("video"), attach = attachLiveVideo } = {}) {
  if (held && (held.address !== stream.address || held.url !== stream.streaming || held.mode !== mode)) dropLive()
  if (!held) {
    const video = make()
    video.className = "live-video"
    video.autoplay = true
    video.playsInline = true
    video.setAttribute?.("playsinline", "")
    if (stream.image && !meshAway(stream.image)) video.poster = stream.image
    held = { address: stream.address, url: stream.streaming, mode, video, stop: null, owner: "window", onFail: null }
    const h = held
    const fail = () => h.onFail?.()
    if (mode === "native") {
      video.addEventListener?.("error", fail)
      video.src = stream.streaming
    } else h.stop = attach(video, stream.streaming, fail)
  }
  held.owner = "window"
  held.video.controls = true
  held.stop?.cap?.(false)
  return held
}

/** Moves `video` to the end of `host` without it leaving the page (which would pause it). */
export function moveInto(host, video) {
  if (!host || !video || video.parentNode === host) return
  if (video.isConnected && typeof host.moveBefore === "function") {
    try { host.moveBefore(video, null); return } catch {}
  }
  host.appendChild(video)
}

/** The hidden spot in the page a minimized stream's element plays from. `doc` is for tests. */
export function parkingLot(doc = globalThis.document) {
  let lot = doc.getElementById?.("live-parking")
  if (lot) return lot
  lot = doc.createElement("div")
  lot.id = "live-parking"
  lot.hidden = true
  lot.setAttribute?.("aria-hidden", "true")
  doc.body.appendChild(lot)
  return lot
}

/** Minimize: the bar takes the element. It stays where it is until the window goes (leaveWindow parks it). */
export function giveToBar(address) {
  const h = heldLive(address)
  if (!h) return null
  h.owner = "bar"
  h.stop?.cap?.(true)
  return h
}

/** The window is going: a stream the bar took is parked, still playing; anything else is let go. */
export function leaveWindow(h, doc) {
  if (!h || h !== held) return
  if (h.owner === "bar") {
    h.video.controls = false
    moveInto(parkingLot(doc), h.video)
  } else dropLive()
}

/** Stops and lets go of the held element. */
export function dropLive() {
  const h = held
  if (!h) return
  held = null
  h.onFail = null
  h.stop?.()
  try { h.video.pause() } catch {}
  h.video.removeAttribute?.("src")
  try { h.video.load?.() } catch {}
  h.video.remove?.()
}

/** The bar is done with `video` (player.js stop, another item): it stops, unless a window has taken it back. */
export function dropIfBar(video) { if (held && held.video === video && held.owner === "bar") dropLive() }

/** For tests. */
export const resetLive = () => { held = null }
