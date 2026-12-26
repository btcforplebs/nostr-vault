// A group relay's page (Apple Views/Groups/GroupRelayView.swift): banner, picture, name, address and about, your groups
// there and the others it lists, then the services and special feeds it runs. Opened from the Relay row on a group's page
// and from "Your group relays" under the Groups list. The relay is asked only while this is open, and without signing in
// (net/relay-page-reader.js).
import { useEffect, useRef, useState } from "preact/hooks"
import { copyMessage } from "../../components/copy-message.js"
import { clean } from "../../net/clean-mode.js"
import { groupRelay } from "../../net/group-ref.js"
import { otherGroups, relayHost } from "../../net/relay-page.js"
import { readRelayPage } from "../../net/relay-page-reader.js"
import { backToMessages } from "../ConversationScreen.jsx"
import { PageBanner } from "./GroupPageHeader.jsx"
import { PageIcon } from "./GroupPageParts.jsx"
import { RelayFace } from "./GroupRelaysSection.jsx"
import { GroupRelayGroups } from "./GroupRelayGroups.jsx"
import { GroupRelayServices } from "./GroupRelayServices.jsx"

const count = (n, one) => (n === 1 ? `1 ${one}` : `${n} ${one}s`)

/** `relay`: from the address, so it is checked as any group relay is. `g`: getGroups(), redrawn by the caller. */
export function GroupRelayPage({ ctx, relay: given, g }) {
  const { url: relay, error } = groupRelay(given)
  const [page, setPage] = useState({ info: null, groups: [], listed: false, unreachable: false, answer: null })
  const [passed, setPassed] = useState(false)
  const title = useRef(null), groupsAt = useRef(null), servicesAt = useRef(null)
  useEffect(() => (relay ? readRelayPage(relay, setPage) : undefined), [relay])
  useEffect(() => {
    if (!title.current || !globalThis.IntersectionObserver) return
    const io = new IntersectionObserver(([e]) => setPassed(!e.isIntersecting && e.boundingClientRect.top < (e.rootBounds?.top ?? 0) + 60), { rootMargin: "-56px 0px 0px 0px" })
    io.observe(title.current)
    return () => io.disconnect()
  }, [])
  if (error) return <main class="screen"><p class="status-line error">That isn't a group relay's address.</p></main>

  const { info, answer } = page, name = info?.name || relayHost(relay)
  const mine = g.entries.map(e => e.ref).filter(r => r.relay === relay), others = otherGroups(page.groups, mine)
  const groupCount = mine.length + others.length, serviceCount = answer ? answer.services.length + answer.feeds.length : 0
  const jump = at => at.current?.scrollIntoView({ block: "start" })
  return (
    <main class="screen group-screen gp" aria-label={`Relay ${name}`}>
      <div class={`gp-bar${passed ? " solid" : ""}`}>
        <button type="button" class="gp-round group-back" aria-label="Back" onClick={() => backToMessages()}><PageIcon name="back" /></button>
        <span class="gp-bar-name" aria-hidden="true">{passed && clean(name)}</span>
        <button type="button" class="gp-round" aria-label="Copy relay address" title="Copy relay address" onClick={() => copyMessage(relay)}><PageIcon name="share" /></button>
      </div>
      <header class="gp-header">
        <PageBanner banner={info?.banner} picture={info?.icon} />
        <div class="gp-id">
          <span class="gp-picture"><RelayFace key={info?.icon} icon={info?.icon} size={86} /></span>
          <h2 ref={title}>{clean(name)}</h2>
          <p class="gp-facts"><span class="gp-fact gp-address"><PageIcon name="relay" size={15} />{relayHost(relay)}</span></p>
          {info?.about && <p class="gp-about">{clean(info.about)}</p>}
          {groupCount + serviceCount > 0 && <p class="gp-chips">
            {groupCount > 0 && <button type="button" onClick={() => jump(groupsAt)}><PageIcon name="people" size={15} />{count(groupCount, "group")}</button>}
            {serviceCount > 0 && <button type="button" onClick={() => jump(servicesAt)}><PageIcon name="relay" size={15} />{count(serviceCount, "service")}</button>}
          </p>}
        </div>
      </header>
      <div class="gp-body">
        <div class="gp-part" ref={groupsAt}><GroupRelayGroups g={g} mine={mine} others={others} listed={page.listed} unreachable={page.unreachable} /></div>
        {serviceCount > 0 && <div class="gp-part" ref={servicesAt}><GroupRelayServices me={ctx.session.pubkey} relay={relay} name={name} answer={answer} onGroups={() => jump(groupsAt)} /></div>}
      </div>
    </main>
  )
}
