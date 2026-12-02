// Mounted once by the app (main.jsx): tells the live ring store (net/live-ring.js) whose account, relays and blocks it
// is, and opens the stream player when a ringed avatar is clicked (LiveEmbed.jsx LiveSheet, as the iPhone's sheet).
import { useEffect, useState } from "preact/hooks"
import { configureLiveRing } from "../net/live-ring.js"
import { useBlocks } from "./useBlocks.js"
import { OPEN_LIVE_EVENT } from "./useLiveRing.js"

export function LiveRingHost({ ctx }) {
  const { blocked } = useBlocks(ctx)
  const me = ctx.session.pubkey
  const relays = ctx.account.relays.read
  useEffect(() => { configureLiveRing({ account: me, readRelays: relays, blocked }) }, [me, relays.join(), blocked])
  const [playing, setPlaying] = useState(null)
  const [Sheet, setSheet] = useState(null) // the player's code, fetched on the first click
  useEffect(() => {
    const f = e => { setPlaying(e.detail); import("../readers/LiveEmbed.jsx").then(m => setSheet(() => m.LiveSheet)).catch(() => {}) }
    addEventListener(OPEN_LIVE_EVENT, f)
    return () => removeEventListener(OPEN_LIVE_EVENT, f)
  }, [])
  return playing && Sheet ? <Sheet ctx={ctx} stream={playing} onClose={() => setPlaying(null)} /> : null
}
