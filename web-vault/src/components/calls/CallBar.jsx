// Calls: the bar at the top while a minimised call goes on: who, how long, back to the call, end it.
import { AuthorName } from "../NoteCard.jsx"
import { hangupCall } from "../../net/calls/call-service.js"
import { useTick } from "./CallScreen.jsx"
import { callStatus } from "./call-view.js"

export function CallBar({ call, onOpen }) {
  const now = useTick(call.state.phase === "connected")
  return (
    <div class="call-bar" role="status">
      <button type="button" class="call-bar-open" onClick={onOpen}>
        <span class="call-bar-dot" aria-hidden="true" />
        <AuthorName pubkey={call.state.peer} /> · {callStatus(call.state, now)}{call.muted ? " · muted" : ""}
      </button>
      <button type="button" class="call-btn decline small" onClick={() => hangupCall()}>End</button>
    </div>
  )
}
