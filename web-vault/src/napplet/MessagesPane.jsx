// Messages as the Messages napplet (plan P7), when the napplet switch is on (flag.js). The shell keeps the whole DM
// stack: this pane runs the classic loading and live watching (MessagesScreen.jsx useMessages), shows the classic
// signer, AUTH and Open more lines above the napplet (they are about your signer, which the napplet never sees), and
// answers NAP-DM from that state (dm-dispatch.js). `open`: a conversation to show first (#/dm/<pubkey>), handed over
// by intent (napplet:dm/open).
import { useEffect, useRef, useState } from "preact/hooks"
import { EmojiPicker } from "../components/ReactionButton.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { useDmTrust } from "../components/useDmTrust.js"
import { unreadCounts } from "../net/dm-read.js"
import { fetchProfiles, onProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { useMessages, SignerTrouble, AuthTrouble, OpenMore, TooBig, BunkerNote } from "../screens/MessagesScreen.jsx"
import { MESSAGES_DTAG } from "./first-party.js"
import { usePaneNapplet } from "./usePaneNapplet.js"
import { searchName } from "../screens/MessagesTools.jsx"
import { dmLinkOf, openPayload } from "./dm-open.js"
import { isPeerId, membersOf } from "../net/dm-room.js"
import { GroupsSection, useGroups } from "../components/GroupsSection.jsx"
import { MessagesTabs, useMessagesTab, useLoudUnreadGroups } from "../components/MessagesTabs.jsx"
import { useUnread } from "../screens/MessagesScreen.jsx"
import { parseHash } from "../desktop/routes.js"
import { profileShow } from "./profile-show.js"
import "./napplet.css"


export function MessagesPane({ ctx, open = null }) {
  const me = ctx.session.pubkey
  const { trouble, retry, refresh, more, tooBig, messages } = useMessages(ctx)
  const { blocked } = useBlocks(ctx)
  const trusted = useDmTrust(ctx)
  const blockedRef = useRef(blocked), trustedRef = useRef(trusted)
  blockedRef.current = blocked; trustedRef.current = trusted
  const host = useRef(null)
  // Direct | Groups above the napplet (Logen 12-03). The napplet speaks only NAP-DM, so Groups is the shell's own list;
  // the napplet stays up behind it, hidden, and a group's chat opens beside as before (DesktopShell).
  const [tab, pickTab] = useMessagesTab()
  const { total } = useUnread(ctx, messages, blocked, trusted)
  const unreadGroups = useLoudUnreadGroups(useGroups()) // muted groups leave the tab dot (group-mute.js)
  const ctxRef = useRef(ctx), looked = useRef(new Set())
  const [picker, setPicker] = useState(null) // { resolve } while the napplet's "+" picker is up
  ctxRef.current = ctx
  const openRef = useRef(open)
  openRef.current = open
  const { live, note } = usePaneNapplet(ctx, host, {
    dTag: MESSAGES_DTAG, actions: { dm: ["open", "refresh"] },
    // A tapped @name in a message (the napplet's mentionNode): the app's own profile screen, as the Reader's does.
    handlers: [profileShow(pk => { location.hash = `#/profile/${pk}` })],
    extra: { dm: {
      blocked: () => blockedRef.current, trusted: () => trustedRef.current, unread: msgs => unreadCounts(msgs, me, blockedRef.current),
      // Search by the names the classic page searches by; your follows' photos load without a tap, as there; a
      // brand-new conversation's name is looked up as the classic thread looks it up.
      searchName, follows: pk => ctxRef.current.account.follows.includes(pk),
      // "+" on a held bubble in the napplet: the feed's emoji picker, over the app (one at a time).
      pickEmoji: () => new Promise(resolve => setPicker(old => { old?.resolve(null); return { resolve } })),
      // Once per person while the page is up: a key with no profile anywhere would otherwise be asked for again on
      // every refresh the napplet gets.
      lookup: pks => { const fresh = pks.filter(pk => !looked.current.has(pk)); fresh.forEach(pk => looked.current.add(pk)); if (fresh.length) fetchProfiles(ctxRef.current.vault, fresh, uniq([...ctxRef.current.account.relays.read, ...PROFILE_RELAYS, ...DEFAULT_RELAYS])).catch(() => {}) },
    } },
    onReady: l => {
      if (isPeerId(openRef.current)) l.invoke({ archetype: "dm", action: "open", payload: openPayload(openRef.current) })
      // Names that landed before the napplet was up: one redraw now; later arrivals redraw through onProfiles below.
      l.invoke({ archetype: "dm", action: "refresh", payload: {} })
    },
  })

  // Names and pictures for the people you talk with, as the classic page fetches them; the napplet redraws when
  // they land (napplet:dm/refresh), at most every second.
  // Not a memo on `messages`: the DM state fills the same Map in place (net/dms.js), so its identity never changes.
  const peers = uniq([...messages.values()].flatMap(m => membersOf(m.peer))).sort()
  useEffect(() => { if (peers.length) fetchProfiles(ctx.vault, peers, uniq([...ctx.account.relays.read, ...PROFILE_RELAYS, ...DEFAULT_RELAYS])).catch(() => {}) }, [peers.join()])
  useEffect(() => {
    let t = null
    const off = onProfiles(() => { if (t) return; t = setTimeout(() => { t = null; const l = live.current; if (l) l.invoke({ archetype: "dm", action: "refresh", payload: {} }) }, 1000) })
    return () => { off(); clearTimeout(t) }
  }, [])

  // Opened to a conversation or a group's chat: that tab, whatever was remembered.
  useEffect(() => {
    if (isPeerId(open)) pickTab("direct")
    else if (parseHash(location.hash).params.get("group")) pickTab("groups")
  }, [])
  const sent = useRef(open)
  useEffect(() => {
    if (open === sent.current) return
    sent.current = open
    if (isPeerId(open)) pickTab("direct") // a conversation asked for shows, whichever tab was up
    const l = live.current
    if (l && isPeerId(open)) l.invoke({ archetype: "dm", action: "open", payload: openPayload(open) })
  }, [open])
  // Every click on a chat link (#/dm/<pk>) opens it, also the one already open: main.jsx turns it into the same
  // #/messages?dm=<pk>, so `open` doesn't change and nothing happened (B10). The event's newURL is the link itself.
  useEffect(() => {
    const f = e => {
      // A chat link shows Direct, a group link Groups, whichever tab was up.
      if (dmLinkOf(e?.newURL)) pickTab("direct")
      else if (parseHash(new URL(e?.newURL ?? location.href).hash).params.get("group")) pickTab("groups")
      const pk = dmLinkOf(e?.newURL), l = live.current
      if (!pk || !l) return
      sent.current = pk
      l.invoke({ archetype: "dm", action: "open", payload: openPayload(pk) })
    }
    addEventListener("hashchange", f)
    return () => removeEventListener("hashchange", f)
  }, [])

  return (
    <main class="screen messages-pane">
      {/* The phone's Messages page wears the Vault menu, as the classic one does; the desktop column doesn't. */}
      <BunkerNote ctx={ctx} />
      <SignerTrouble trouble={trouble} retry={retry} />
      <AuthTrouble refresh={refresh} />
      <OpenMore ctx={ctx} more={more} />
      <TooBig n={tooBig} />
      <MessagesTabs tab={tab} onPick={pickTab} unread={{ direct: total > 0, groups: unreadGroups.size > 0 }} />
      {tab === "groups" && <div class="messages-groups"><GroupsSection ctx={ctx} /></div>}
      {note && tab === "direct" && <p class="muted small napplet-note" role="status">{note}</p>}
      <div class="napplet-host messages-host" ref={host} hidden={tab !== "direct"} />
      {picker && <EmojiPicker ctx={ctx} onPick={(emoji, custom) => { picker.resolve({ emoji, custom }); setPicker(null) }} onClose={() => { picker.resolve(null); setPicker(null) }} />}
    </main>
  )
}
