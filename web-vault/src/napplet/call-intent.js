// Calls from the Messages napplet (calls follow-up to W3): the napplet's conversation header shows Call and Video, as
// the classic conversation does (components/calls/CallButtons.jsx). The frame has no network and no key, so it asks
// the shell, which runs the same call service (net/calls/call-service.js). Two shell-answered intents, the Messages
// napplet's only:
//   call/state { pubkey } -> data { show, busy, error }: whether this conversation gets the buttons (a sign-in that can
//                            call, not blocked, not yourself), whether a call is on (the buttons are off), and the
//                            sentence of a call that couldn't start.
//   call/place { pubkey, callType: "voice" | "video" } -> rings them; refused when the buttons wouldn't show or are off.
// The shell tells the napplet when that changes with napplet:dm/calls (MessagesPane.jsx); it asks call/state again.
// Pure apart from `deps`, so node tests drive it with fakes.
import { MESSAGES_DTAG } from "./first-party-list.js"

const HEX = /^[0-9a-f]{64}$/
const TYPES = new Set(["voice", "video"])

/** Whether a call is on: the buttons are off then (CallButtons.jsx). */
export const callBusy = phase => phase !== "idle" && phase !== "ended"

/** What the napplet draws for `pubkey`'s conversation, by CallButtons.jsx's own rules. */
export function callState(pubkey, { me, canCall, blocked, getCall }) {
  const show = HEX.test(pubkey ?? "") && pubkey !== me && canCall() && !blocked().has(pubkey)
  if (!show) return { show: false, busy: false, error: "" }
  const s = getCall()
  const busy = callBusy(s.state?.phase ?? "idle")
  return { show, busy, error: busy ? "" : String(s.error ?? "") }
}

/**
 * Handlers for usePaneNapplet's `handlers`. deps: { me, canCall(), blocked() -> Set, getCall(), placeCall(peer, type) }.
 * Read live on every ask, so a block or a call starting is seen at once.
 */
export function callHandlers(deps) {
  const ours = (from, run) => (from?.dTag !== MESSAGES_DTAG ? { ok: false, error: "the Messages napplet's only" } : run())
  return [
    { id: "shell-call-state", title: "Calls", archetype: "call", actions: ["state"], conventions: [], deliver: (p, from) =>
      ours(from, () => ({ ok: true, data: callState(p?.pubkey, deps) })) },
    { id: "shell-call-place", title: "Calls", archetype: "call", actions: ["place"], conventions: [], deliver: (p, from) => ours(from, () => {
      const st = callState(p?.pubkey, deps)
      if (!st.show) return { ok: false, error: "no calls in this conversation" }
      if (st.busy) return { ok: false, error: "a call is already on" }
      if (!TYPES.has(p?.callType)) return { ok: false, error: "callType: voice or video" }
      deps.placeCall(p.pubkey, p.callType) // its refusals (no microphone…) come back through call/state's `error`
      return { ok: true }
    }) },
  ]
}
