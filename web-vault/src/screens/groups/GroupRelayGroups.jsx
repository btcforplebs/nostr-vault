// The groups on a relay's page (Apple Views/Groups/GroupRelayGroupsSection.swift): yours first, then the others it lists.
// A click opens the group's own page. "Last active" shows for open groups only.
import { GroupFace } from "../../components/GroupsSection.jsx"
import { LivePill } from "../../components/GroupLive.jsx"
import { ago } from "../../components/time.js"
import { clean } from "../../net/clean-mode.js"
import { groupAboutHash } from "../../net/group-page.js"
import { groupKey } from "../../net/group-ref.js"
import { ownGroup } from "../../net/relay-page.js"
import { PageIcon, PageSection } from "./GroupPageParts.jsx"

const Fact = ({ icon, children, ...rest }) => <span class="gp-fact" {...rest}><PageIcon name={icon} size={14} />{children}</span>

/** `group`: relay-page.js groupBook's, or null until its details are in. */
function Card({ groupRef: ref, name, group, joined }) {
  const info = group?.info, about = info?.about.replace(/\s+/g, " ").trim()
  return (
    <a class="gp-card gp-group" href={groupAboutHash(ref)}>
      <span class="gp-group-top">
        <GroupFace key={info?.picture} name={name} picture={info?.picture} size={48} />
        <span class="gp-row-text">
          <span class="gp-group-name"><span class="gp-link-title">{clean(name)}</span>{group?.voice > 0 && <LivePill n={group.voice} />}{joined && <span class="gp-joined">Joined</span>}</span>
          {about && <span class="gp-link-sub">{clean(about)}</span>}
        </span>
      </span>
      {info && <span class="gp-facts gp-group-facts">
        <Fact icon="people">{group.members == null ? "Members hidden" : group.members === 1 ? "1 member" : `${group.members} members`}</Fact>
        <Fact icon={info.isClosed ? "lock" : "open"}>{info.isClosed ? "Invite only" : "Open"}</Fact>
        {info.isPrivate && <Fact icon="hidden">Private</Fact>}
        {group.lastAt != null && <Fact icon="clock" title="Last active">{ago(group.lastAt)}</Fact>}
      </span>}
    </a>
  )
}

export function GroupRelayGroups({ g, mine, others, listed, unreachable }) {
  return <>
    {mine.length > 0 && <PageSection title="Your groups"><div class="gp-groups">{mine.map(ref => {
      const key = groupKey(ref), group = ownGroup(ref, g.groups.get(key))
      return <Card key={key} groupRef={ref} name={group?.info.name ?? g.entries.find(e => groupKey(e.ref) === key)?.name ?? ref.id} group={group} joined />
    })}</div></PageSection>}
    {others.length > 0 && <PageSection title={mine.length ? "More groups here" : "Groups here"}><div class="gp-groups">
      {others.map(group => <Card key={groupKey(group.ref)} groupRef={group.ref} name={group.info.name} group={group} />)}
    </div></PageSection>}
    {unreachable ? <p class="gp-note" role="alert">Couldn't reach this relay.</p>
      : !listed ? <p class="gp-note" role="status">Looking for its groups…</p>
      : !mine.length && !others.length && <p class="gp-note">This relay doesn't list any groups.</p>}
  </>
}
