// Calls: the call itself (calling, connecting, connected, and the reason it ended for two seconds). Their video fills
// the screen, yours sits in a corner; a voice call shows their face. Minimise keeps the call going under the call bar.
import { useEffect, useRef, useState } from "preact/hooks"
import { Avatar } from "../Avatar.jsx"
import { AuthorName } from "../NoteCard.jsx"
import { hangupCall, toggleMute, toggleVideo } from "../../net/calls/call-service.js"
import { DIRECT_CALL_NOTE, callStatus } from "./call-view.js"

function Video({ stream, muted, class: cls }) {
  const el = useRef(null)
  useEffect(() => { if (el.current && el.current.srcObject !== stream) el.current.srcObject = stream ?? null }, [stream])
  return <video ref={el} class={cls} autoplay playsinline muted={muted} />
}

export function useTick(on) {
  const [now, set] = useState(Date.now())
  useEffect(() => { if (!on) return; const id = setInterval(() => set(Date.now()), 1000); return () => clearInterval(id) }, [on])
  return now
}

export function CallScreen({ call, onMinimise }) {
  const { state, local, remote, muted, video } = call
  const now = useTick(state.phase === "connected")
  const theirVideo = !!remote?.getVideoTracks?.().length
  const live = state.phase !== "ended"
  return (
    <div class={`call-screen${theirVideo ? " has-video" : ""}`} role="dialog" aria-modal="true" aria-label="Call">
      {/* Their audio plays through this element even on a voice call. */}
      <Video stream={remote} class={theirVideo ? "call-remote" : "call-audio"} muted={false} />
      {!theirVideo && (
        <div class="call-card">
          <Avatar pubkey={state.peer} size={96} />
          <div class="call-name"><AuthorName pubkey={state.peer} /></div>
        </div>
      )}
      <div class="call-top">
        {theirVideo && <span class="call-name small"><AuthorName pubkey={state.peer} /></span>}
        <span class={`call-status${state.phase === "ended" && state.reason === "failed" ? " failed" : ""}`} role="status">{callStatus(state, now)}</span>
        {state.phase === "calling" && <span class="call-note">{DIRECT_CALL_NOTE}</span>}
      </div>
      {video && local && <Video stream={local} class="call-local" muted />}
      {call.error && <p class="call-error" role="alert">{call.error}</p>}
      {live && (
        <div class="call-controls">
          <button type="button" class={`call-btn round${muted ? " on" : ""}`} onClick={toggleMute} aria-pressed={muted} disabled={!local}>{muted ? "Unmute" : "Mute"}</button>
          <button type="button" class={`call-btn round${video ? " on" : ""}`} onClick={toggleVideo} aria-pressed={video} disabled={state.phase !== "connected"}>{video ? "Camera off" : "Camera"}</button>
          {onMinimise && <button type="button" class="call-btn round" onClick={onMinimise}>Minimise</button>}
          <button type="button" class="call-btn decline round" onClick={() => hangupCall()}>End</button>
        </div>
      )}
    </div>
  )
}
