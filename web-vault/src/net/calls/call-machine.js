// Calls: the NIP-AC call state machine (nips#2301 "Call State Machine"), one call at a time, one to one.
//
//  idle ──call()──▶ calling ──answer──▶ connecting ──connected()──▶ connected
//   │                 │ reject / ring timeout / hangup │ fail / hangup / timeout   │ hangup / peer hangup / fail
//   └─offer(follow)─▶ ringing ──accept()──▶ connecting                          ended ──2 s──▶ idle
//                     │ decline / ring timeout / caller hangup / answered elsewhere ──▶ ended
//
// It holds no network or media: `send(type, opts)` publishes a signal (call-watch.js), the `on*` hooks hand SDP and
// candidates to the media code (rtc.js), and `onRelease` runs exactly once when a call ends, from any state.
//
// Gate before anything rings: a good signature (nipac.js), created_at within "Ignore call signals older than"
// (call-settings.js), an event id not seen before, addressed to the user alone, from someone the user follows and
// hasn't blocked. Anything else is dropped and nothing is sent back. A follow calling during a call gets "busy".
//
// Privacy (Logen 2026-12-01, call-privacy.js): every SDP that leaves is stripped of candidates and addresses, and an
// ICE candidate leaves only once both sides are in `connecting` (the callee tapped Accept, or the caller has the
// answer), only as a public srflx candidate. Until then they are held here; a call that ends drops them.
import { outgoingCandidate, outgoingSdp } from "./call-privacy.js"
import { newCallId, parseCandidate, serializeCandidate } from "./nipac.js"
import { RING_DEFAULT, STALE_DEFAULT } from "./call-settings.js"

export const ENDED_MS = 2000
/** How long `connecting` may take before the call ends: ICE through STUN alone either finds a path in a few seconds
 *  or not at all (symmetric NAT, blocked UDP). */
export const CONNECT_MS = 20_000
const MAX_BUFFERED = 40 // remote candidates kept per sender before a call exists for them
const SEEN_MAX = 2000

/** Why a call ended, as the screens say it. `failed` carries its own sentence. */
export const REASON = {
  hangup: "Call ended",
  peer_hangup: "Call ended",
  declined: "Call declined",
  peer_rejected: "Call declined",
  busy: "They're on another call",
  no_answer: "No answer",
  missed: "Missed call",
  cancelled: "Missed call",
  answered_elsewhere: "Answered on another device",
  rejected_elsewhere: "Declined on another device",
  failed: "Call failed",
}
/** The sentence for a call that never connected (no direct path through STUN). */
export const NO_DIRECT_PATH = "Couldn't connect directly. Their network or yours blocks direct calls."
export const SEND_FAILED = "Couldn't reach their relays."

const IDLE = Object.freeze({ phase: "idle", callId: null, peer: null, callType: null, role: null, reason: null, detail: "", offerSdp: null, at: 0 })

/**
 * `me`: the user's hex key. `send(type, { to, callId, content, callType, self })` -> Promise (self: also a copy to
 * the user's own pubkey, for their other devices). `isFollowed(pk)`, `isBlocked(pk)`. `settings()` -> { ringSeconds,
 * staleSeconds }. Hooks: onChange(state), onRemoteOffer(sdp, state) when ringing begins, onAnswer(sdp, { renegotiation }),
 * onIce(candidateInit), onRenegotiate(sdp), onRelease(state).
 */
export function createCallMachine({ me, send, isFollowed = () => false, isBlocked = () => false, settings = () => ({ ringSeconds: RING_DEFAULT, staleSeconds: STALE_DEFAULT }),
  clock = () => Date.now(), timers = { set: (f, ms) => setTimeout(f, ms), clear: id => clearTimeout(id) }, hooks = {} } = {}) {
  let state = IDLE
  const seen = new Set()
  const endedIds = new Set() // calls already over: a late copy of their offer never rings again
  const remoteBuffer = new Map() // sender -> [{ callId, candidate }] that came before a call with them exists
  let heldLocal = [] // our candidates waiting for both sides to be in `connecting`
  let timer = null, resetTimer = null
  let renegotiating = false

  const hook = (name, ...a) => { try { hooks[name]?.(...a) } catch {} }
  const set = next => { state = Object.freeze({ ...state, ...next }); hook("onChange", state) }
  const stopTimer = () => { if (timer != null) timers.clear(timer); timer = null }
  const arm = (ms, f) => { stopTimer(); timer = timers.set(f, ms) }
  const nowS = () => Math.floor(clock() / 1000)
  const active = () => state.phase !== "idle" && state.phase !== "ended"
  const shared = () => state.phase === "connecting" || state.phase === "connected"
  // The address is taken now: by the time the send runs, the call may already be over.
  const out = (type, extra = {}) => { const opts = { to: state.peer, callId: state.callId, ...extra }; return Promise.resolve().then(() => send(type, opts)) }

  function end(reason, detail = "") {
    if (!active()) return
    stopTimer()
    heldLocal = []
    renegotiating = false
    endedIds.add(state.callId)
    remoteBuffer.delete(state.peer)
    set({ phase: "ended", reason, detail: detail || REASON[reason] || "" })
    hook("onRelease", state)
    if (resetTimer != null) timers.clear(resetTimer)
    const ended = state.callId
    resetTimer = timers.set(() => { resetTimer = null; if (state.phase === "ended" && state.callId === ended) set(IDLE) }, ENDED_MS)
  }

  function shareHeld() {
    const held = heldLocal; heldLocal = []
    for (const c of held) out("ice", { content: serializeCandidate(c) }).catch(() => {})
  }
  function drainRemote() {
    const buf = remoteBuffer.get(state.peer) ?? []
    remoteBuffer.delete(state.peer)
    for (const b of buf) if (b.callId === state.callId) hook("onIce", b.candidate)
  }
  function connectingNow() {
    set({ phase: "connecting" })
    arm(CONNECT_MS, () => fail(NO_DIRECT_PATH))
    drainRemote()
    shareHeld()
  }

  /** Ring someone. `sdp`: the offer (rtc.js). -> the call id, or null when a call is already on. */
  function call(peer, callType, sdp, { callId = newCallId() } = {}) {
    if (active() || !/^[0-9a-f]{64}$/.test(peer ?? "") || peer === me) return null
    if (resetTimer != null) { timers.clear(resetTimer); resetTimer = null }
    state = IDLE
    set({ phase: "calling", callId, peer, callType: callType === "video" ? "video" : "voice", role: "caller", at: clock() })
    arm(settings().ringSeconds * 1000, () => { out("hangup", { content: "timeout" }).catch(() => {}); end("no_answer") })
    out("offer", { content: outgoingSdp(sdp), callType: state.callType }).catch(() => end("failed", SEND_FAILED))
    return callId
  }

  /** Take the ringing call. `sdp`: the answer (rtc.js). */
  function accept(sdp) {
    if (state.phase !== "ringing") return false
    out("answer", { content: outgoingSdp(sdp), self: true }).catch(() => end("failed", SEND_FAILED))
    connectingNow()
    return true
  }

  function decline() {
    if (state.phase !== "ringing") return false
    out("reject", { content: "", self: true }).catch(() => {})
    end("declined")
    return true
  }

  /** The red button, whatever the state. Idle: nothing. */
  function hangup() {
    if (state.phase === "ringing") return decline()
    if (!active()) return false
    out("hangup", { content: "" }).catch(() => {})
    end("hangup")
    return true
  }

  /** The media connected (ICE connected). */
  function connected() {
    if (state.phase !== "connecting") return false
    stopTimer()
    set({ phase: "connected", connectedAt: clock() })
    return true
  }

  /** The call can't go on (ICE failed, the media broke): the peer is told, and the call ends with `detail`. */
  function fail(detail = NO_DIRECT_PATH) {
    if (!active()) return false
    if (state.phase === "ringing") out("reject", { content: "error" }).catch(() => {})
    else out("hangup", { content: "error" }).catch(() => {})
    end("failed", detail)
    return true
  }

  /** A local ICE candidate from the media code. It leaves only when allowed (see the top). -> sent / held / dropped */
  function sendIce(candidate) {
    if (!active()) return "dropped"
    const ok = outgoingCandidate(candidate)
    if (!ok) return "dropped"
    if (!shared()) { heldLocal.push(ok); return "held" }
    out("ice", { content: serializeCandidate(ok) }).catch(() => {})
    return "sent"
  }

  /** A new offer mid-call (video on/off). The answer comes back through onAnswer({ renegotiation: true }). */
  function renegotiate(sdp) {
    if (!shared()) return false
    renegotiating = true
    out("renegotiate", { content: outgoingSdp(sdp) }).catch(() => {})
    return true
  }
  /** Our answer to their renegotiation: a kind 25051, never a 25055 (NIP-AC R5). */
  function answerRenegotiation(sdp) {
    if (!shared()) return false
    out("answer", { content: outgoingSdp(sdp) }).catch(() => {})
    return true
  }

  function bufferRemote(from, callId, candidate) {
    const list = remoteBuffer.get(from) ?? []
    if (list.length >= MAX_BUFFERED) return
    list.push({ callId, candidate })
    remoteBuffer.set(from, list)
  }

  /** A signal from call-watch.js (nipac.js unwrapSignal). -> what happened, for tests and the log. */
  function receive(sig) {
    if (!sig?.id || !sig.type) return "invalid"
    if (seen.has(sig.id)) return "duplicate"
    const age = nowS() - sig.created_at
    const stale = settings().staleSeconds
    if (age > stale || age < -stale) return "stale"
    if (seen.size >= SEEN_MAX) seen.clear()
    seen.add(sig.id)
    const ours = state.callId === sig.callId && active()

    if (sig.from === me) {
      // Our own signals echo back (and our other devices send answer/reject to us): only "answered/declined elsewhere".
      if (state.phase === "ringing" && ours && sig.type === "answer") { end("answered_elsewhere"); return "answered_elsewhere" }
      if (state.phase === "ringing" && ours && sig.type === "reject") { end("rejected_elsewhere"); return "rejected_elsewhere" }
      return "self"
    }
    if (!sig.to.includes(me)) return "not_for_me"
    if (isBlocked(sig.from)) return "blocked"

    switch (sig.type) {
      case "offer": {
        if (sig.to.length !== 1) return "group" // NV calls are one to one
        if (!isFollowed(sig.from)) return "not_followed"
        if (endedIds.has(sig.callId)) return "over"
        if (active()) {
          if (ours) return "duplicate"
          Promise.resolve().then(() => send("reject", { to: sig.from, callId: sig.callId, content: "busy" })).catch(() => {})
          return "busy"
        }
        if (resetTimer != null) { timers.clear(resetTimer); resetTimer = null }
        state = IDLE
        set({ phase: "ringing", callId: sig.callId, peer: sig.from, callType: sig.callType, role: "callee", offerSdp: sig.content, at: clock() })
        arm(settings().ringSeconds * 1000, () => end("missed"))
        hook("onRemoteOffer", sig.content, state)
        return "ringing"
      }
      case "answer": {
        if (!ours || sig.from !== state.peer) return "ignored"
        if (state.phase === "calling") { hook("onAnswer", sig.content, { renegotiation: false }); connectingNow(); return "connecting" }
        if (shared()) { const r = renegotiating; renegotiating = false; hook("onAnswer", sig.content, { renegotiation: r }); return "answer" }
        return "ignored"
      }
      case "ice": {
        const cand = parseCandidate(sig.content)
        if (!cand) return "invalid"
        if (ours && sig.from === state.peer && shared()) { hook("onIce", cand); return "ice" }
        if (endedIds.has(sig.callId)) return "over"
        bufferRemote(sig.from, sig.callId, cand)
        return "buffered"
      }
      case "hangup": {
        if (!ours || sig.from !== state.peer) return "ignored"
        // Their side gave up connecting ("error" from fail()): this side says why too, not just "Call ended".
        if (sig.content === "error" && state.phase !== "connected") { end("failed", state.phase === "connecting" ? NO_DIRECT_PATH : ""); return "ended" }
        end(state.phase === "ringing" ? "cancelled" : "peer_hangup")
        return "ended"
      }
      case "reject": {
        if (!ours || sig.from !== state.peer) return "ignored"
        if (state.phase !== "calling") return "ignored"
        end(sig.content === "busy" ? "busy" : "peer_rejected")
        return "ended"
      }
      case "renegotiate": {
        if (!ours || sig.from !== state.peer || !shared()) return "ignored"
        hook("onRenegotiate", sig.content)
        return "renegotiate"
      }
    }
    return "ignored"
  }

  /** Back to idle at once (sign-out, account switch). A live call is released first. */
  function reset() {
    if (active()) end("hangup")
    if (resetTimer != null) { timers.clear(resetTimer); resetTimer = null }
    stopTimer()
    remoteBuffer.clear(); heldLocal = []
    if (state.phase !== "idle") set(IDLE)
  }

  return {
    get state() { return state },
    call, accept, decline, hangup, connected, fail, sendIce, renegotiate, answerRenegotiation, receive, reset,
    /** NIP-AC glare: the higher pubkey's renegotiation wins; the lower one rolls back. */
    winsGlare: () => !!state.peer && me > state.peer,
    /** For tests: what is held and buffered. */
    debug: () => ({ heldLocal: heldLocal.length, buffered: [...remoteBuffer.values()].reduce((n, l) => n + l.length, 0), seen: seen.size }),
  }
}
