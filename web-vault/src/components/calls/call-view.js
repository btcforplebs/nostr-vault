// Calls: the words and small rules the call screens share (kept out of the .jsx files so tests can read them).

/** Accept's and Call's sentence: what a direct call shows the other person (plan §1, Logen's wording to approve). */
export const DIRECT_CALL_NOTE = "Direct call. They'll see your internet address (IP), not your home network."

export const callClock = ms => { const s = Math.max(0, Math.floor(ms / 1000)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}` }

/** The line under the name. */
export function callStatus(state, now = Date.now()) {
  switch (state?.phase) {
    case "calling": return "Calling…"
    case "connecting": return "Connecting…"
    case "connected": return callClock(now - (state.connectedAt ?? now))
    case "ended": return state.detail || "Call ended"
    default: return ""
  }
}

/** Which sound the phase makes: the ring for a call coming in, the ringback while yours rings. */
export const ringFor = phase => (phase === "ringing" ? "ring" : phase === "calling" ? "ringback" : null)

/** Which call view shows: none, the incoming call, the bar (a minimised call) or the call screen. */
export function callView(phase, minimised) {
  if (!phase || phase === "idle") return null
  if (phase === "ringing") return "incoming"
  if (minimised && phase !== "ended") return "bar"
  return "screen"
}

/** Settings › Calls' footer. */
export const CALLS_NOTE = `Only people you follow can ring you. ${DIRECT_CALL_NOTE} Calls connect directly with no server in the middle, so some networks can't connect.`
