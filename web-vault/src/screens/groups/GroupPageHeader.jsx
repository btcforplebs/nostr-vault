// The top of a group's page (Apple Views/Groups/GroupPageHeader.swift): its banner (or its picture, blurred), picture,
// name, whether anyone can join, how many are in it, its about, and who you follow in it.
import { useEffect, useRef, useState } from "preact/hooks"
import { GroupFace } from "../../components/GroupsSection.jsx"
import { GroupMemberWebWarning } from "../../components/GroupMemberWebWarning.jsx"
import { useProfile } from "../../components/useProfile.js"
import { clean } from "../../net/clean-mode.js"
import { followsLine, pagePeople } from "../../net/group-page.js"
import { npubEncode } from "nostr-tools/nip19"
import { PageFace, PageIcon } from "./GroupPageParts.jsx"

export function PageBanner({ banner, picture }) {
  const [broken, setBroken] = useState("")
  const own = banner && broken !== banner, src = own ? banner : picture && broken !== picture ? picture : ""
  return <div class={`gp-banner${src && !own ? " blurred" : ""}`} aria-hidden="true">
    {src && <img src={src} alt="" decoding="async" referrerpolicy="no-referrer" onError={() => setBroken(src)} />}
  </div>
}

const Fact = ({ icon, children }) => <span class="gp-fact"><PageIcon name={icon} size={15} />{children}</span>

/** What the small line under the name says: [{ icon, text }]. Pure, for tests. */
export function pageFacts(st) {
  const info = st?.info, out = []
  if (info) out.push(info.isClosed ? { icon: "lock", text: "Invite only" } : { icon: "open", text: "Open" })
  if (info?.isPrivate) out.push({ icon: "hidden", text: "Private" })
  if (st?.members) out.push({ icon: "people", text: st.members.length === 1 ? "1 member" : `${st.members.length} members` })
  else if (info && st?.metadataLoaded) out.push({ icon: "people", text: "Members hidden" })
  return out
}

function Follows({ pubkeys, trust }) {
  const a = useProfile(pubkeys[0]), b = useProfile(pubkeys[1] ?? pubkeys[0])
  const name = (p, pk) => clean(p?.display_name || p?.name || npubEncode(pk).slice(0, 12) + "…")
  const names = [name(a, pubkeys[0]), ...(pubkeys[1] ? [name(b, pubkeys[1])] : [])]
  return (
    <p class="gp-follows">
      <span class="gp-follows-faces" aria-hidden="true">{pubkeys.slice(0, 3).map(pk => <PageFace key={pk} pubkey={pk} size={28} trust={trust} />)}</span>
      <span>{followsLine(names, pubkeys.length)}</span>
    </p>
  )
}

/** `onPassed(bool)`: the name has scrolled under the bar, so the bar says it. */
export function GroupPageHeader({ ctx, st, name, inGroup, locked, trust, trouble, onPassed }) {
  const title = useRef(null)
  useEffect(() => {
    if (!title.current || !globalThis.IntersectionObserver) return
    const io = new IntersectionObserver(([e]) => onPassed(!e.isIntersecting && e.boundingClientRect.top < (e.rootBounds?.top ?? 0) + 60), { rootMargin: "-56px 0px 0px 0px" })
    io.observe(title.current)
    return () => io.disconnect()
  }, [])
  const info = st?.info, facts = pageFacts(st)
  // A private group you're not in: nobody in it is named.
  const follows = locked ? [] : pagePeople({ members: st?.members }, trust.follows).follows.map(m => m.pubkey)
  return (
    <header class="gp-header">
      <PageBanner banner={info?.banner} picture={info?.picture} />
      <div class="gp-id">
        <span class="gp-picture"><GroupFace key={info?.picture} name={name} picture={info?.picture} size={86} /></span>
        <h2 ref={title}>{clean(name)}</h2>
        <p class="gp-facts">
          {facts.map(f => <Fact key={f.text} icon={f.icon}>{f.text}</Fact>)}
          {!info && !trouble && <span role="status">{st?.metadataLoaded ? "The relay doesn't show this group's details to people outside it." : "Loading the group's details…"}</span>}
        </p>
        {info?.about && <p class="gp-about">{clean(info.about)}</p>}
        {follows.length > 0 && <Follows pubkeys={follows} trust={trust} />}
        {!inGroup && <GroupMemberWebWarning ctx={ctx} members={st?.members ? st.members.map(m => m.pubkey) : null} membersLoaded={!!st?.metadataLoaded || trouble} />}
      </div>
    </header>
  )
}
