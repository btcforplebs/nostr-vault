// A group's page, joined or not (Apple Views/Groups/GroupInfoView.swift): banner, picture, name and about, Join or Open
// chat, who is in voice, then recent activity, photos and videos, links and people. A private group you're not in shows
// only its public details, and the chat of one you haven't joined is read only while this is open (net/groups.js
// previewGroup). Opening it publishes nothing. Everything you can change is behind ⋯ (GroupManage.jsx).
import { useEffect, useState } from "preact/hooks"
import { groupHash, rowLine } from "../../components/GroupsSection.jsx"
import { useBlocks } from "../../components/useBlocks.js"
import { useDmTrust } from "../../components/useDmTrust.js"
import { clean } from "../../net/clean-mode.js"
import { isGroupAdmin } from "../../net/group-admin.js"
import { isLocked, pageActivity, pageLinks, pageMedia, pagePeople } from "../../net/group-page.js"
import { canonicalId, groupKey } from "../../net/group-ref.js"
import { relayPageHash } from "../../net/relay-page.js"
import { FOLDS, groupFold } from "../../net/group-web-fold.js"
import { previewGroup, readGroupChat } from "../../net/groups.js"
import { leaveVoiceRoomOf } from "../../net/groups-voice.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../../net/pool.js"
import { fetchProfiles } from "../../net/profiles.js"
import { openVoiceInBrowser, voiceNeedsBrowser } from "../../net/voice-handoff.js"
import { askRoomOpen } from "../../net/voice-minimise.js"
import { backToMessages } from "../ConversationScreen.jsx"
import { askVoiceJoin, takeChatBehind } from "./group-page-nav.js"
import { GroupManage } from "./GroupManage.jsx"
import { GroupPageActions } from "./GroupPageActions.jsx"
import { GroupPageActivity } from "./GroupPageActivity.jsx"
import { GroupPageHeader } from "./GroupPageHeader.jsx"
import { GroupPageLinks } from "./GroupPageLinks.jsx"
import { GroupPageMedia } from "./GroupPageMedia.jsx"
import { PageIcon, PageMark, PageSection } from "./GroupPageParts.jsx"
import { GroupPagePeople } from "./GroupPagePeople.jsx"
import { GroupPageVoiceCard } from "./GroupPageVoiceCard.jsx"
import { relayName } from "./GroupRelaysSection.jsx"

/** "Only members can see inside": where a private group's sections would be. */
const Locked = () => (
  <div class="gp-card gp-locked">
    <span class="gp-lock"><PageIcon name="lock" size={30} /></span>
    <h4>Only members can see inside</h4>
    <p>The chat, voice, photos, links and people show up here once you're in.</p>
  </div>
)

/** `g`: getGroups(), redrawn by the caller. `code`: an invite's, from the address. */
export function GroupPage({ ctx, groupRef: ref, g, inGroup, code = "" }) {
  const key = groupKey(ref), me = ctx.session.pubkey, st = g.groups.get(key), info = st?.info
  const [chatBehind] = useState(() => takeChatBehind(key))
  const [managing, setManaging] = useState(false)
  const [passed, setPassed] = useState(false)
  // Messages opened with Reveal, for as long as the page is open; a new block list folds them again, as in the chat.
  const [revealed, setRevealed] = useState(() => new Set())
  const { blocked, loaded } = useBlocks(ctx)
  useEffect(() => setRevealed(new Set()), [blocked])
  const trust = { me, follows: ctx.account?.follows ?? [], trusted: useDmTrust(ctx), blocked, blocksLoaded: loaded === true }
  useEffect(() => (g.me ? inGroup ? readGroupChat(ref) : previewGroup(ref) : undefined), [key, inGroup, g.me])

  const name = info?.name ?? g.entries.find(e => groupKey(e.ref) === key)?.name ?? ref.id
  const locked = isLocked(inGroup, info), known = inGroup || !!info
  const foldOf = m => groupFold(m, { ...trust, revealed })
  const messages = locked ? [] : st?.messages ?? [], shown = messages.filter(m => foldOf(m) === FOLDS.shown)
  // Whose pictures and link titles load by themselves: the chat's rule (GroupChatScreen.jsx).
  const follows = new Set(trust.follows), opens = m => m.mine || follows.has(m.from) || revealed.has(m.id)
  const activity = pageActivity(messages, foldOf), links = pageLinks(shown), media = pageMedia(shown)

  const people = locked || !known ? null : pagePeople(st, trust.follows)
  const wanted = people ? uniq([...activity.rows, ...activity.held, ...links.map(l => l.m)].map(m => m.from)
    .concat(st?.voiceHere ?? [], people.admins.map(m => m.pubkey), people.follows.slice(0, 3).map(m => m.pubkey)).filter(Boolean)).slice(0, 60) : []
  useEffect(() => {
    if (wanted.length && ctx.vault) fetchProfiles(ctx.vault, wanted, uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS])).catch(() => {})
  }, [wanted.join()])

  // The chat takes this page's place, so Back from it goes where the page was opened from.
  const openChat = () => { if (chatBehind) history.back(); else location.replace(groupHash(ref)) }
  const openRoom = join => {
    if (join && voiceNeedsBrowser()) openVoiceInBrowser(ref) // from the tap itself (net/voice-handoff.js)
    if (join) askVoiceJoin(key); else askRoomOpen(key)
    openChat()
  }
  const gone = () => { leaveVoiceRoomOf(ref); location.hash = "#/messages" }
  const line = rowLine(g, { ref })
  return (
    <main class="screen group-screen gp" aria-label={`About ${name}`}>
      <div class={`gp-bar${passed ? " solid" : ""}`}>
        <button type="button" class="gp-round group-back" aria-label="Back" onClick={() => backToMessages()}><PageIcon name="back" /></button>
        <span class="gp-bar-name" aria-hidden="true">{passed && clean(name)}</span>
        {inGroup && <button type="button" class="gp-round" aria-label="Group settings" title="Group settings" onClick={() => setManaging(true)}><PageIcon name="more" width={3} /></button>}
      </div>
      <GroupPageHeader ctx={ctx} st={st} name={name} inGroup={inGroup} locked={locked} trust={trust} trouble={!!line.trouble} onPassed={setPassed} />
      {line.trouble && <div class="status-line error" role="alert">{line.text}</div>}
      <div class="gp-body">
        <GroupPageActions groupRef={ref} st={st} g={g} name={name} inGroup={inGroup} trouble={!!line.trouble} code={code} onOpenChat={openChat} onJoined={openChat} />
        {locked ? <Locked /> : known && <>
          <GroupPageVoiceCard st={st} groupRef={ref} name={name} inGroup={inGroup} canSign={g.canSign} trust={trust} onOpenRoom={openRoom} />
          <GroupPageActivity st={st} activity={activity} me={me} trust={trust} opens={opens} inGroup={inGroup} onOpenChat={openChat}
            onReveal={ms => setRevealed(r => new Set([...r, ...ms.map(m => m.id)]))} />
          <GroupPageMedia media={media} opens={opens} />
          <GroupPageLinks links={links} opens={opens} />
          <GroupPagePeople st={st} groupRef={ref} me={me} admin={inGroup && g.canSign && isGroupAdmin(st, me)} trust={trust} />
        </>}
        <PageSection title="Relay">
          <a class="gp-card gp-row gp-relay" href={relayPageHash(ref.relay)}><PageMark name="relay" /><span class="gp-row-text"><span class="gp-link-title">{clean(relayName(ref.relay))}</span><span class="gp-link-sub gp-mono">{canonicalId(ref)}</span></span><PageIcon name="chevron" size={15} /></a>
        </PageSection>
      </div>
      {managing && inGroup && <GroupManage ctx={ctx} groupRef={ref} st={st} g={g} name={name} admin={g.canSign && isGroupAdmin(st, me)} onGone={gone} onClose={() => setManaging(false)} />}
    </main>
  )
}
