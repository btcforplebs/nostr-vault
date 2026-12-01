// Calls: Call and Video in a conversation's header. Off while a call is on, for a blocked person, and for a sign-in
// that can't call (read-only, or no signer that decrypts). The other person only rings if they follow you.
import { useCall } from "./useCall.js"
import { canCall, placeCall } from "../../net/calls/call-service.js"

export function CallButtons({ peer, me, blocked }) {
  const call = useCall()
  if (!canCall() || blocked || !peer || peer === me) return null
  const busy = call.state.phase !== "idle" && call.state.phase !== "ended"
  return (
    <span class="call-buttons">
      <button type="button" class="small" disabled={busy} onClick={() => placeCall(peer, "voice")} aria-label="Voice call" title="Voice call (they only ring if they follow you)">Call</button>
      <button type="button" class="small" disabled={busy} onClick={() => placeCall(peer, "video")} aria-label="Video call" title="Video call (they only ring if they follow you)">Video</button>
      {!busy && call.error && <span class="call-error small" role="alert">{call.error}</span>}
    </span>
  )
}
