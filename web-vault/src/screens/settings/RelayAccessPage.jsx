// Settings › Who Can Reach You (iPhone RelayAccessSettingsView): the Web of Trust section's Minimum Followers and
// Refresh Trust List (net/trust-settings.js). Which of your devices may reach this browser is Your devices
// (#/devices), not this page. Follow Distance is how far out Messages trusts (dm-trust.js).
import { useEffect, useState } from "preact/hooks"
import { MIN_FOLLOWERS_RANGE, REFRESH_CHOICES, minFollowers, setMinFollowers, refreshChoice, setRefreshChoice, onTrustSettings,
  FOLLOW_DISTANCE_RANGE, followDistance, setFollowDistance } from "../../net/trust-settings.js"
import { reachesPastTwo } from "../../net/dm-trust.js"
import { followDistanceNote } from "./follow-distance-note.js"
import { rankCopyFor, onRankCopy } from "../../net/rank-copy-store.js"
import { SettingInfo } from "../../components/SettingInfo.jsx"
import { Section } from "./Section.jsx"
import { RankFileLink } from "../../components/RankFileRow.jsx"

export const RELAY_ACCESS_NOTE = "Someone is in your web when at least this many of the people you follow follow them. Notes, replies, mentions and messages from outside your web are folded away or held back."

export function RelayAccessPage({ me = null }) {
  const [n, setN] = useState(() => minFollowers())
  const [refresh, setRefresh] = useState(() => refreshChoice())
  const [hops, setHops] = useState(() => followDistance())
  const [copy, setCopy] = useState(() => rankCopyFor(me))
  useEffect(() => onTrustSettings(() => { setN(minFollowers()); setRefresh(refreshChoice()); setHops(followDistance()) }), [])
  useEffect(() => onRankCopy(() => setCopy(rankCopyFor(me))), [me])
  const step = d => setN(setMinFollowers(n + d))
  const stepHops = d => setHops(setFollowDistance(hops + d))
  return (
    <Section label="Web of Trust" note={RELAY_ACCESS_NOTE}>
      <div class="settings-row static line-stepper">
        <span class="settings-title">Minimum Followers<SettingInfo topic="relay.minFollowers" /></span>
        <span class="muted line-stepper-value" aria-live="polite">{n}</span>
        <span class="seg-pill" role="group" aria-label="Minimum Followers">
          <button type="button" aria-label="Fewer followers" disabled={n <= MIN_FOLLOWERS_RANGE[0]} onClick={() => step(-1)}>−</button>
          <button type="button" aria-label="More followers" disabled={n >= MIN_FOLLOWERS_RANGE[1]} onClick={() => step(1)}>+</button>
        </span>
      </div>
      <div class="settings-row static line-stepper">
        <span class="settings-title">Follow Distance</span>
        <span class="muted line-stepper-value" aria-live="polite">{hops === 1 ? "1 hop" : `${hops} hops`}</span>
        <span class="seg-pill" role="group" aria-label="Follow Distance">
          <button type="button" aria-label="Fewer hops" disabled={hops <= FOLLOW_DISTANCE_RANGE[0]} onClick={() => stepHops(-1)}>−</button>
          <button type="button" aria-label="More hops" disabled={hops >= FOLLOW_DISTANCE_RANGE[1]} onClick={() => stepHops(1)}>+</button>
        </span>
      </div>
      <p class="muted small settings-row-note">{followDistanceNote(hops, reachesPastTwo(copy))}</p>
      <RankFileLink me={me} />
      <label class="settings-row static">
        <span class="settings-title">Refresh Trust List<SettingInfo topic="relay.wotRefresh" /></span>
        <select class="settings-select" value={refresh} onChange={e => setRefresh(setRefreshChoice(e.currentTarget.value))}>
          {REFRESH_CHOICES.map(c => <option key={c.id} value={c.id}>{c.label}</option>)}
        </select>
      </label>
    </Section>
  )
}
