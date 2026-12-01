// Calls: a call ringing in, over everything (the iPhone's incoming call screen). Only someone the user follows ever
// rings (net/calls/call-machine.js). Accept says, before it is tapped, what a direct call shows the other person.
import { Avatar } from "../Avatar.jsx"
import { AuthorName } from "../NoteCard.jsx"
import { acceptCall, declineCall } from "../../net/calls/call-service.js"
import { DIRECT_CALL_NOTE } from "./call-view.js"

export function IncomingCall({ call }) {
  const { peer, callType } = call.state
  const video = callType === "video"
  return (
    <div class="call-incoming" role="alertdialog" aria-modal="true" aria-label={`Incoming ${video ? "video" : "voice"} call`}>
      <div class="call-card">
        <Avatar pubkey={peer} size={88} />
        <div class="call-name"><AuthorName pubkey={peer} /></div>
        <div class="call-kind">{video ? "Video call" : "Voice call"}</div>
        <p class="call-note">{DIRECT_CALL_NOTE}</p>
        {call.error && <p class="call-error" role="alert">{call.error}</p>}
        <div class="call-actions">
          <button type="button" class="call-btn decline" onClick={() => declineCall()}>Decline</button>
          {video && <button type="button" class="call-btn accept alt" onClick={() => acceptCall({ video: false })}>Voice only</button>}
          <button type="button" class="call-btn accept" autofocus onClick={() => acceptCall()}>Accept</button>
        </div>
      </div>
    </div>
  )
}
