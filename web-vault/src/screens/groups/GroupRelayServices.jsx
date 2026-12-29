// What a relay runs, on its page (Apple Views/Groups/GroupRelayServicesSection.swift): services, special feeds, and what
// works behind the scenes. Only what answered yes (net/relay-page.js); a relay with nothing has no section.
import { clean } from "../../net/clean-mode.js"
import { openFeedVisit } from "../../net/relay-feed-visit.js"
import { feedAddress, feedDetail, feedReaders, feedTitle, relayHttp, SERVICES } from "../../net/relay-page.js"
import { PageIcon, PageSection } from "./GroupPageParts.jsx"

const PATHS = {
  voice: "M4 14v-2a8 8 0 0 1 16 0v2M4 14h3v6H5a1 1 0 0 1-1-1zM20 14h-3v6h2a1 1 0 0 0 1-1z", code: "M8 7l-5 5 5 5M16 7l5 5-5 5M14 4l-4 16",
  files: "M4 5h16v6H4zM4 13h16v6H4zM7 8h.01M7 16h.01M11 8h6M11 16h6",
  search: "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM20 20l-4-4", paidPosts: "M13 3L5 13.5h6L10 21l8-10.5h-6z", linkPreviews: "M4 5h16v14H4zM4 15h16M8 9h5",
  inbox: "M4 13l3-8h10l3 8v6H4zM4 13h5l1 2h4l1-2h5", popular: "M12 3c1 4 5 5.5 5 10a5 5 0 0 1-10 0c0-2 1-3 2-4 0 2 1 2.5 2 2.5C12 9 11 6 12 3z",
  uppermost: "M4 18h16M4 15L3 7l5 3 4-6 4 6 5-3-1 8z", favorites: "M12 4l2.5 5.2 5.5.8-4 4 1 5.6-5-2.7-5 2.7 1-5.6-4-4 5.5-.8z",
  moderated: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18zM8 12l3 3 5-6", bookmarks: "M7 4h10v16l-5-4-5 4z",
  internal: "M7 11V8a5 5 0 0 1 10 0v3M5 11h14v9H5z", personal: "M4 5h16v4H4zM5 9v10h14V9M10 13h4",
}
const Mark = ({ id }) => <span class="gp-mark" aria-hidden="true"><svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d={PATHS[id]} /></svg></span>

const Row = ({ id, title, detail, who, children }) => (
  <li class="gp-row gp-service"><Mark id={id} />
    <span class="gp-row-text"><span class="gp-service-name">{title}</span><span class="gp-service-line">{detail}</span>
      {who && <span class="gp-service-line gp-service-who"><PageIcon name="people" size={12} />{who}</span>}</span>
    {children}
  </li>
)

export function GroupRelayServices({ me, relay, name, answer, onGroups }) {
  const web = relayHttp(relay), shown = SERVICES.filter(s => answer.services.includes(s.id)), quiet = shown.filter(s => s.quiet)
  const service = s => (
    <Row key={s.id} id={s.id} title={s.title} detail={s.detail} who={s.who}>
      {s.id === "voice" ? <button type="button" class="gp-pill" aria-label={`See groups, ${s.title}`} onClick={onGroups}>See groups</button>
        : s.browse && web && <a class="gp-pill" aria-label={`Browse, ${s.title}`} href={web + s.browse} target="_blank" rel="noopener noreferrer">Browse</a>}
    </Row>
  )
  const open = feed => { if (openFeedVisit(me, feedAddress(feed, relay), `${feedTitle(feed)} · ${name}`)) location.hash = "#/feed?feed=relays" }
  const main = shown.filter(s => !s.quiet)
  return <>
    {main.length > 0 && <PageSection title="Services"><ul class="gp-card">{main.map(service)}</ul></PageSection>}
    {answer.feeds.length > 0 && <PageSection title="Special feeds"><ul class="gp-card">{answer.feeds.map(f => (
      <Row key={f.kind} id={f.kind} title={clean(feedTitle(f))} detail={feedDetail(f)} who={feedReaders(f)}>
        {f.readers === "anyone" && <button type="button" class="gp-pill" aria-label={`Open, ${clean(feedTitle(f))}`} onClick={() => open(f)}>Open</button>}
      </Row>
    ))}</ul></PageSection>}
    {quiet.length > 0 && <PageSection title="Behind the scenes"><ul class="gp-card">{quiet.map(service)}</ul></PageSection>}
  </>
}
