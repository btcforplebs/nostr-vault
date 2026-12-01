// Calls: the media side, the browser's own RTCPeerConnection (codecs, echo cancelling, jitter buffer, DTLS-SRTP).
// Logen 2026-12-01: STUN only, no TURN ever, so the ICE servers below are STUN and nothing else; a call that STUN
// can't connect (symmetric NAT, blocked UDP) fails with a reason instead of going through someone's server.
//
// The call machine (call-machine.js) decides what leaves: every SDP made here goes through it (no candidates, no
// addresses), and every local candidate is handed to machine.sendIce, which holds it until Accept and lets out only
// public srflx ones. This file never sends anything itself.
//
// NIP-AC's two buffers: remote candidates before a call exists are the machine's (per sender); ones that come after
// the peer connection exists but before its remote description is set wait here (`pending`) and are added once it is.
import { NO_DIRECT_PATH } from "./call-machine.js"

/** Public STUN only (the same three operators the native FIPS punch uses: Google, Cloudflare). No `turn:` entry, ever. */
export const STUN_SERVERS = [{ urls: ["stun:stun.l.google.com:19302", "stun:stun.cloudflare.com:3478"] }]
export const rtcConfig = () => ({ iceServers: STUN_SERVERS, iceTransportPolicy: "all", bundlePolicy: "max-bundle", rtcpMuxPolicy: "require", iceCandidatePoolSize: 0 })
/** A connected call whose link drops this long is over ("Connection lost"): ICE gets this long to recover. */
export const LOST_MS = 8000
export const CONNECTION_LOST = "Connection lost."
export const NO_MIC = "Calls need your microphone. Allow it in the browser's site settings."
export const NO_CAMERA = "Video calls need your camera. Allow it in the browser's site settings."

const constraints = video => ({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true }, video: video ? { width: { ideal: 1280 }, height: { ideal: 720 }, facingMode: "user" } : false })

/**
 * The media for one call at a time. `attach(machine)` once the machine exists; `hooks(extra)` are the machine hooks
 * (pass them to startCalls). `onStreams({ local, remote })` whenever a stream changes. `RTC` / `getUserMedia` /
 * `timers` are for tests.
 */
export function createCallMedia({ RTC = globalThis.RTCPeerConnection, getUserMedia = c => globalThis.navigator.mediaDevices.getUserMedia(c),
  MediaStreamCtor = globalThis.MediaStream, onStreams = () => {}, timers = { set: (f, ms) => setTimeout(f, ms), clear: id => clearTimeout(id) } } = {}) {
  let machine = null
  let pc = null, local = null, remote = null
  let pending = [] // remote candidates waiting for the remote description
  let early = null // our candidates gathered before machine.call() took the offer (caller only)
  let lostTimer = null
  let callSeq = 0 // which call an async step belongs to: a step that finishes after its call ended does nothing

  const streams = () => { try { onStreams({ local, remote }) } catch {} }
  const stopLost = () => { if (lostTimer != null) timers.clear(lostTimer); lostTimer = null }

  function release() {
    callSeq++
    stopLost()
    for (const t of local?.getTracks?.() ?? []) { try { t.stop() } catch {} }
    for (const t of remote?.getTracks?.() ?? []) { try { t.stop() } catch {} }
    if (pc) {
      for (const k of ["onicecandidate", "ontrack", "onconnectionstatechange", "oniceconnectionstatechange"]) pc[k] = null
      try { pc.close() } catch {}
    }
    pc = null; local = null; remote = null; pending = []; early = null
    streams()
  }

  async function addPending() {
    const list = pending; pending = []
    for (const c of list) { try { await pc?.addIceCandidate(c) } catch {} }
  }

  function makePc() {
    const seq = callSeq
    const p = new RTC(rtcConfig())
    p.onicecandidate = e => {
      if (seq !== callSeq || !e?.candidate) return
      const c = e.candidate.toJSON?.() ?? e.candidate
      // Gathering starts with setLocalDescription, before the machine knows the call: keep those for it.
      if (early) early.push(c); else machine?.sendIce(c)
    }
    p.ontrack = e => {
      if (seq !== callSeq) return
      remote = e.streams?.[0] ?? remote ?? (MediaStreamCtor ? new MediaStreamCtor() : null)
      if (!e.streams?.[0] && remote?.addTrack && e.track) remote.addTrack(e.track)
      streams()
    }
    const watch = () => {
      if (seq !== callSeq) return
      const s = p.connectionState ?? p.iceConnectionState
      if (s === "connected" || s === "completed") { stopLost(); machine?.connected() }
      else if (s === "failed") machine?.fail(machine.state.phase === "connected" ? CONNECTION_LOST : NO_DIRECT_PATH)
      else if (s === "disconnected" && machine?.state.phase === "connected" && lostTimer == null)
        lostTimer = timers.set(() => { lostTimer = null; if (seq === callSeq) machine?.fail(CONNECTION_LOST) }, LOST_MS)
    }
    p.onconnectionstatechange = watch
    p.oniceconnectionstatechange = watch
    p.__nvWatch = watch // looked at again once the machine is in connecting: ICE may have connected a moment before
    return p
  }

  async function media(video) {
    try { return await getUserMedia(constraints(video)) } catch (e) {
      throw Object.assign(new Error(video && /video|camera/i.test(String(e?.message)) ? NO_CAMERA : NO_MIC), { fixed: true, cause: e })
    }
  }

  /** Ring `peer`. -> the call id. Throws (a `fixed` sentence) when the microphone/camera isn't allowed. */
  async function call(peer, callType = "voice") {
    if (!machine || machine.state.phase !== "idle" && machine.state.phase !== "ended") throw Object.assign(new Error("A call is already on."), { fixed: true })
    release()
    const seq = callSeq
    const video = callType === "video"
    const stream = await media(video)
    if (seq !== callSeq) { stream.getTracks().forEach(t => t.stop()); return null }
    local = stream; streams()
    pc = makePc()
    early = []
    for (const t of local.getTracks()) pc.addTrack(t, local)
    const offer = await pc.createOffer()
    await pc.setLocalDescription(offer)
    if (seq !== callSeq) return null
    const id = machine.call(peer, callType, offer.sdp)
    const gathered = early ?? []; early = null
    if (!id) { release(); throw Object.assign(new Error("A call is already on."), { fixed: true }) }
    for (const c of gathered) machine.sendIce(c) // held by the machine until the answer
    return id
  }

  /** Take the ringing call: only now are the microphone/camera opened and a peer connection made. */
  async function accept({ video } = {}) {
    if (machine?.state.phase !== "ringing") return false
    const st = machine.state, seq = callSeq
    const wantVideo = video ?? st.callType === "video"
    let stream
    try { stream = await media(wantVideo) } catch (e) { machine.fail(e.message); throw e }
    if (seq !== callSeq || machine.state.callId !== st.callId || machine.state.phase !== "ringing") { stream.getTracks().forEach(t => t.stop()); return false }
    local = stream; streams()
    pc = makePc()
    try {
      await pc.setRemoteDescription({ type: "offer", sdp: st.offerSdp })
      for (const t of local.getTracks()) pc.addTrack(t, local)
      const answer = await pc.createAnswer()
      await pc.setLocalDescription(answer)
      if (seq !== callSeq || machine.state.phase !== "ringing") return false
      machine.accept(answer.sdp) // drains the candidates that came while ringing into onIce
      await addPending()
      pc?.__nvWatch?.()
      return true
    } catch (e) {
      machine.fail("The call couldn't start.")
      return false
    }
  }

  async function onAnswer(sdp) {
    if (!pc) return
    const seq = callSeq
    try {
      await pc.setRemoteDescription({ type: "answer", sdp })
      if (seq === callSeq) { await addPending(); pc?.__nvWatch?.() }
    } catch { if (seq === callSeq) machine?.fail("The call couldn't start.") }
  }

  function onIce(c) {
    if (pc?.remoteDescription) pc.addIceCandidate(c).catch(() => {})
    else pending.push(c)
  }

  // Their new offer mid-call. Glare (we sent one too): the higher pubkey wins; the lower rolls its own back.
  async function onRenegotiate(sdp) {
    if (!pc) return
    const seq = callSeq
    try {
      if (pc.signalingState === "have-local-offer") {
        if (machine.winsGlare()) return // ours stands; they roll back and answer it
        await pc.setLocalDescription({ type: "rollback" })
      }
      await pc.setRemoteDescription({ type: "offer", sdp })
      await addPending()
      const answer = await pc.createAnswer()
      await pc.setLocalDescription(answer)
      if (seq === callSeq) machine.answerRenegotiation(answer.sdp)
    } catch {}
  }

  async function renegotiate() {
    const offer = await pc.createOffer()
    await pc.setLocalDescription(offer)
    machine.renegotiate(offer.sdp)
  }

  /** Mute: the track keeps running but sends silence. -> muted */
  function setMuted(on) {
    for (const t of local?.getAudioTracks?.() ?? []) t.enabled = !on
    return !!on
  }

  /** Camera on/off mid-call: adds or removes the video track and renegotiates (kind 25055). -> video on */
  async function setVideo(on) {
    if (!pc || !local) return false
    const sender = pc.getSenders().find(s => s.track?.kind === "video")
    if (on && !sender) {
      const cam = await media(true).then(s => s.getVideoTracks()[0])
      if (!pc) { cam?.stop(); return false }
      local.addTrack?.(cam); pc.addTrack(cam, local)
      await renegotiate()
    } else if (!on && sender) {
      const t = sender.track
      pc.removeTrack(sender); t?.stop(); local.removeTrack?.(t)
      await renegotiate()
    }
    streams()
    return !!on
  }

  return {
    attach(m) { machine = m },
    hooks: (extra = {}) => ({
      ...extra,
      onAnswer: (sdp, o) => { onAnswer(sdp); extra.onAnswer?.(sdp, o) },
      onIce: c => { onIce(c); extra.onIce?.(c) },
      onRenegotiate: sdp => { onRenegotiate(sdp); extra.onRenegotiate?.(sdp) },
      onRelease: st => { release(); extra.onRelease?.(st) },
    }),
    call, accept, setMuted, setVideo,
    decline: () => machine?.decline(),
    hangup: () => machine?.hangup(),
    get local() { return local }, get remote() { return remote }, get pc() { return pc },
  }
}
