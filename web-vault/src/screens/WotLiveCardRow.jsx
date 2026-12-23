// The trust card's live line: where they are, and Watch or Join (a room opens on HiveTalk; there is no joining in the
// app yet, so it says "Work in progress"). The web twin of Apple's and Android's WotLiveCardRow.
import { liveWords } from "../net/wot-live-sessions.js"
import { OpenLive } from "./WotLiveList.jsx"

const PLAY = "M8 5.5v13l11-6.5z", WAVE = "M4 10v4M8 7v10M12 4v16M16 7v10M20 10v4"

export function WotLiveCardRow({ session: s, pubkey }) {
  const room = s.kind === "room"
  return (
    <div class={`wot-live-card ${s.kind}`}>
      <span class="wot-live-words">
        <i class={s.kind} />
        <span class="wot-live-text">
          <b>{liveWords.headline(s, pubkey)}</b>
          <small>{liveWords.place(s)}</small>
          {room && <em>Work in progress</em>}
        </span>
      </span>
      {(s.stream || s.link) && (
        <OpenLive session={s} class="wot-live-open" label={room ? "Join on HiveTalk" : "Watch the stream"}>
          <svg viewBox="0 0 24 24" width="15" height="15" fill={room ? "none" : "currentColor"} stroke="currentColor" stroke-width={room ? 2.4 : 0} stroke-linecap="round" aria-hidden="true"><path d={room ? WAVE : PLAY} /></svg>
          {room ? "Join on HiveTalk" : "Watch"}
        </OpenLive>
      )}
    </div>
  )
}
