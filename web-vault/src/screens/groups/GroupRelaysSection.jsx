// "Your group relays" under the Groups list (Apple Views/Groups/GroupRelaysSection.swift): each relay your groups are
// on, and the way to its page. Name and picture come from what the group's own connection already read (net/groups.js
// relaySigner keeps it); nothing more is asked for this.
import { useState } from "preact/hooks"
import { clean } from "../../net/clean-mode.js"
import { groupRelays, joinedLine, relayHost, relayPageHash } from "../../net/relay-page.js"
import { keptInfo } from "../../net/relay-page-store.js"
import { PageIcon, PageSection } from "./GroupPageParts.jsx"

/** A relay's picture, or the relay mark. */
export function RelayFace({ icon, size = 36 }) {
  const [broken, setBroken] = useState(false)
  return icon && !broken
    ? <img class="group-face gp-relay-face" src={icon} alt="" width={size} height={size} loading="lazy" referrerpolicy="no-referrer" onError={() => setBroken(true)} />
    : <span class="group-face group-face-letter gp-relay-face" style={{ width: `${size}px`, height: `${size}px` }} aria-hidden="true"><PageIcon name="relay" size={Math.round(size * .45)} /></span>
}
/** The relay's own name when it is known, else its address. */
export const relayName = relay => keptInfo(relay)?.name || relayHost(relay)

export function GroupRelaysSection({ refs }) {
  const relays = groupRelays(refs)
  if (!relays.length) return null
  return (
    <div class="gp-relays"><PageSection title="Your group relays"><div class="gp-card">
      {relays.map(r => (
        <a key={r.url} class="gp-row gp-relay-row" href={relayPageHash(r.url)}>
          <RelayFace key={keptInfo(r.url)?.icon} icon={keptInfo(r.url)?.icon} />
          <span class="gp-row-text"><span class="gp-link-title">{clean(relayName(r.url))}</span><span class="gp-link-sub">{joinedLine(r.joined)}</span></span>
          <PageIcon name="chevron" size={15} />
        </a>
      ))}
    </div></PageSection></div>
  )
}
