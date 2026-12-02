// The live ring for an avatar (net/live-ring.js): `useLiveRing` asks about its key and redraws when it goes on or off
// air; a click on a ringed avatar asks LiveRingHost.jsx to open the stream. Kept apart from the player so every
// Avatar doesn't pull the player's code in.
import { useEffect, useState } from "preact/hooks"
import { liveStreamOf, onLiveRing, watchLive } from "../net/live-ring.js"

export const OPEN_LIVE_EVENT = "nv:open-live"

/** The stream `pubkey` hosts right now, or null; asks about `pubkey` once drawn. */
export function useLiveRing(pubkey) {
  const [stream, setStream] = useState(() => liveStreamOf(pubkey))
  useEffect(() => {
    watchLive(pubkey)
    setStream(liveStreamOf(pubkey))
    return onLiveRing(() => setStream(liveStreamOf(pubkey)))
  }, [pubkey])
  return stream
}

/** A click on a ringed avatar opens the stream instead of whatever its row does. */
export const openLiveOnClick = stream => e => {
  e.preventDefault(); e.stopPropagation()
  dispatchEvent(new CustomEvent(OPEN_LIVE_EVENT, { detail: stream }))
}

