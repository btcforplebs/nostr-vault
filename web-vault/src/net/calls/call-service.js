// Calls: one call service for the signed-in account, shared by every screen that shows a call (the overlay, the call
// bar, the Call buttons, the ring). It joins the call machine (call-watch.js) to the media (rtc.js) and keeps what the
// screens draw in one snapshot: the machine's state, the streams, mute and camera.
import { startCalls } from "./call-watch.js"
import { createCallMedia } from "./rtc.js"

const IDLE = { phase: "idle", callId: null, peer: null, callType: null, role: null, reason: null, detail: "" }
let svc = null // { me, machine, media, stop }
let snap = { state: IDLE, local: null, remote: null, muted: false, video: false, error: "" }
const listeners = new Set()
const changed = next => { snap = { ...snap, ...next }; for (const cb of listeners) { try { cb(snap) } catch {} } }

export const getCall = () => snap
export function onCall(cb) { listeners.add(cb); return () => listeners.delete(cb) }

/**
 * Start (or restart) the service for `getCtx()`'s account, listening on `relays` (its DM inbox relays). A running
 * service for another account is stopped first, its call released. `deps` are for tests (startCalls / media options).
 * -> stop()
 */
export function startCallService(getCtx, relays, { isBlocked, media: mediaOpts = {}, ...deps } = {}) {
  stopCallService()
  const me = getCtx().session?.pubkey
  const media = createCallMedia({ ...mediaOpts, onStreams: ({ local, remote }) => changed({ local, remote, video: !!local?.getVideoTracks?.().some(t => t.readyState !== "ended") }) })
  const { machine, stop, reason } = startCalls(getCtx, relays, {
    ...deps,
    isBlocked,
    hooks: media.hooks({ onChange: state => changed({ state, ...(state.phase === "idle" ? { muted: false, error: "" } : {}) }) }),
  })
  media.attach(machine)
  const mine = { me, machine, media, stop, reason }
  svc = mine
  changed({ state: machine.state, local: null, remote: null, muted: false, video: false, error: "" })
  return () => { if (svc === mine) stopCallService() }
}

export function stopCallService() {
  const s = svc
  svc = null
  if (!s) return
  try { s.stop() } catch {}
  changed({ state: IDLE, local: null, remote: null, muted: false, video: false, error: "" })
}

/** Whether this sign-in can call at all (a decrypting signer, a running subscription). */
export const canCall = () => !!svc && !svc.reason

/** Ring `peer`. A refused microphone/camera comes back as `error` (our sentence), never thrown at the screen. */
export async function placeCall(peer, callType = "voice") {
  if (!svc) return null
  changed({ error: "" })
  try { return await svc.media.call(peer, callType) } catch (e) { changed({ error: e?.fixed ? e.message : "The call couldn't start." }); return null }
}
export async function acceptCall(opts) {
  if (!svc) return false
  try { return await svc.media.accept(opts) } catch (e) { changed({ error: e?.fixed ? e.message : "The call couldn't start." }); return false }
}
export const declineCall = () => svc?.media.decline()
export const hangupCall = () => svc?.media.hangup()
export function toggleMute() { if (svc) changed({ muted: svc.media.setMuted(!snap.muted) }) }
export async function toggleVideo() {
  if (!svc) return
  try { changed({ video: await svc.media.setVideo(!snap.video) }) } catch (e) { changed({ error: e?.fixed ? e.message : "The camera didn't start." }) }
}
