// "People" on a group's page (Apple Views/Groups/GroupPagePeopleSection.swift + GroupPeopleView.swift): its admins, then
// members you follow, and See all: everyone, where admins can remove someone.
import { useState } from "preact/hooks"
import { RemoveMemberButton } from "../../components/GroupAdminTools.jsx"
import { FOLLOW_ROWS, pagePeople, roleOf } from "../../net/group-page.js"
import { PagePerson, PageSection, PageSheet } from "./GroupPageParts.jsx"

/** Rows added at a time: a big group's list can hold thousands. */
const STEP = 100

function Everyone({ people, admin, me, groupRef: ref, trust, onClose }) {
  const [shown, setShown] = useState(STEP)
  const list = (title, rows, note) => rows.length > 0 && <>
    <h4>{title}</h4>
    <ul class="gp-card">{rows.map(m => (
      <PagePerson key={m.pubkey} pubkey={m.pubkey} trust={trust} note={note(m)}>{admin && m.pubkey !== me && <RemoveMemberButton groupRef={ref} pubkey={m.pubkey} />}</PagePerson>
    ))}</ul>
  </>
  const roles = m => m.roles.join(", ")
  return (
    <PageSheet title="People" onClose={onClose}>
      {list("Admins", people.admins, roleOf)}
      {list("You follow", people.follows, roles)}
      {list("Everyone else", people.others.slice(0, shown), roles)}
      {people.others.length > shown && <button type="button" onClick={() => setShown(shown + STEP)}>Show more ({people.others.length - shown} left)</button>}
    </PageSheet>
  )
}

export function GroupPagePeople({ st, groupRef: ref, me, admin, trust }) {
  const [all, setAll] = useState(false)
  const people = pagePeople(st, trust.follows), follows = people.follows.slice(0, FOLLOW_ROWS)
  return (
    <PageSection title="People" more={people.count > 0 && <button type="button" class="link" onClick={() => setAll(true)}>See all {people.count}</button>}>
      <ul class="gp-card">
        {people.admins.map(m => <PagePerson key={m.pubkey} pubkey={m.pubkey} trust={trust} note={roleOf(m)} />)}
        {follows.map(m => <PagePerson key={m.pubkey} pubkey={m.pubkey} trust={trust} note="you follow" />)}
        {!people.admins.length && !follows.length && <li class="gp-empty">{!st?.metadataLoaded ? "Loading…" : !st.members ? "The relay doesn't show who is in this group." : people.count ? "Nobody you follow is in it yet." : "Nobody yet"}</li>}
      </ul>
      {all && <Everyone people={people} admin={admin} me={me} groupRef={ref} trust={trust} onClose={() => setAll(false)} />}
    </PageSection>
  )
}
