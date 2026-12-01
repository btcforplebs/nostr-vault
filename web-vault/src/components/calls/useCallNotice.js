// Calls: a browser notification for a call ringing in while the tab is in the background (Settings › Notifications
// on and allowed). Its click brings the tab forward, where the incoming call screen is waiting. Only calls the call
// machine let ring (someone the user follows) ever get here.
import { useEffect } from "preact/hooks"
import { onCall } from "../../net/calls/call-service.js"
import { notifyOn, permission } from "../../net/notify-watch.js"
import { showNotice } from "../../net/notify-show.js"
import { getProfile } from "../../net/profiles.js"

/** The notification for a ringing call, or null when none should show. */
export function callNotice(state, { visible = globalThis.document?.visibilityState === "visible", allowed = notifyOn() && permission() === "granted", nameOf = pk => getProfile(pk)?.name ?? "" } = {}) {
  if (state?.phase !== "ringing" || visible || !allowed) return null
  return { title: state.callType === "video" ? "Incoming video call" : "Incoming call", body: `From ${nameOf(state.peer) || "someone you follow"}`, tag: `nv:call:${state.callId}`, href: globalThis.location?.hash || "#/" }
}

export function useCallNotice() {
  useEffect(() => {
    let shown = null
    return onCall(s => {
      const n = callNotice(s.state)
      if (n && shown !== s.state.callId) { shown = s.state.callId; showNotice(n).catch(() => {}) }
      if (s.state.phase !== "ringing") shown = null
    })
  }, [])
}
