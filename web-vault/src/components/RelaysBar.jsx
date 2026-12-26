// Under the Feed's head when the Relays feed is picked (net/relays-feed.js): a chip naming the relays it reads
// ("relay.primal.net", "3 relays"), which opens the picker (RelayPicker.jsx). With none picked yet it says so and the
// picker opens by itself the first time.
import { useEffect, useRef, useState } from "preact/hooks"
import { feedScroller } from "./FeedExtras.jsx"
import { RelayPicker } from "./RelayPicker.jsx"
import { relaysLabel } from "../net/relays-feed.js"
import { endFeedVisit, feedVisit, takeFreshVisit } from "../net/relay-feed-visit.js"
import { clean } from "../net/clean-mode.js"
import { RELAYS_PICK_EVENT } from "../net/relays-empty.js"

if (import.meta.env) import("../styles/relay-picker.css")

const RELAY_ICON = "M4 4h16v6H4zM4 14h16v6H4zM8 7h.01M8 17h.01"

/** `choice`: the Relays feed's ({ mode: "relays", relays }). `onPick(choice)`: FeedScreen's pick, after the set changed. */
export function RelaysBar({ ctx, choice, onPick }) {
  const relays = choice.relays ?? [], me = ctx.session?.pubkey
  // A group relay's special feed, opened from its page: which one, and the way back to your own relays.
  const visit = feedVisit(me, relays), bar = useRef(null)
  useEffect(() => { if (visit && takeFreshVisit()) (feedScroller(bar.current) ?? globalThis).scrollTo(0, 0) }, [visit?.url])
  const [open, setOpen] = useState(false)
  useEffect(() => { if (!relays.length) setOpen(true) }, [])
  // The empty state's "Choose relays" (RelaysEmpty.jsx).
  useEffect(() => { const show = () => setOpen(true); addEventListener(RELAYS_PICK_EVENT, show); return () => removeEventListener(RELAYS_PICK_EVENT, show) }, [])
  return <>
    {visit && <div class="feed-visit" ref={bar}><span>{clean(visit.title)}</span>
      <button type="button" onClick={() => { endFeedVisit(me); onPick({ mode: "relays" }) }}>{visit.before.length ? "Back to your relays" : "Close"}</button></div>}
    <div class="feed-relays">
      <button type="button" class="feed-relays-chip" onClick={() => setOpen(true)} aria-haspopup="dialog"
        aria-label={relays.length ? `Reading from ${relays.length === 1 ? relaysLabel(relays) : relays.length + " relays"}. Change relays` : "Choose relays"}
        title={relays.join("\n") || "Choose relays"}>
        <svg viewBox="0 0 24 24" width="15" height="15" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={RELAY_ICON} /></svg>
        <span>{relays.length ? relaysLabel(relays) : "Choose relays"}</span>
      </button>
      {open && <RelayPicker account={ctx.account} me={ctx.session?.pubkey} onClose={() => setOpen(false)}
        onDone={() => { setOpen(false); onPick({ mode: "relays" }) }} />}
    </div>
  </>
}
