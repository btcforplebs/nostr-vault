// Calls: what the app shows for a call, on the phone layout and the desktop alike. Runs the call service for the
// account (useCallService), rings (components/calls/ring.js) and draws the incoming call, the call screen or the
// call bar. Nothing at all while there's no call.
import { useEffect, useState } from "preact/hooks"
import "../../styles/calls.css"
import { useCall, useCallService } from "./useCall.js"
import { IncomingCall } from "./IncomingCall.jsx"
import { CallScreen } from "./CallScreen.jsx"
import { CallBar } from "./CallBar.jsx"
import { startRing, stopRing } from "./ring.js"
import { callView, ringFor } from "./call-view.js"

export function CallOverlay({ ctx }) {
  useCallService(ctx)
  const call = useCall()
  const { phase, callId } = call.state
  const [minimised, setMinimised] = useState(false)
  useEffect(() => { setMinimised(false) }, [callId])
  useEffect(() => { const k = ringFor(phase); if (k) startRing(k); else stopRing(); return () => stopRing() }, [phase])
  const view = callView(phase, minimised)
  if (view === "incoming") return <IncomingCall call={call} />
  if (view === "bar") return <CallBar call={call} onOpen={() => setMinimised(false)} />
  if (view === "screen") return <CallScreen call={call} onMinimise={() => setMinimised(true)} />
  return null
}
