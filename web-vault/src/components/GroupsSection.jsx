// The Groups tab of Messages (Messages tabs, Logen 12-03; before that a section under the one-to-one conversations: groups rebuild W2; Apple
// Views/Groups/GroupInboxSection.swift, A3 #2941). One row per group in the account's kind 10009 and the joins made
// here (net/groups.js), with "Join a group". Everything shown comes from net/groups.js; nothing here talks to a relay.
import { openChatAt } from "../net/chat-open-at.js"
import { useEffect, useState } from "preact/hooks"
import { getGroups, onGroups } from "../net/groups.js"
import { groupHost, groupKey } from "../net/group-ref.js"
import { lastPreview } from "../net/dms.js"
import { groupPreviewText } from "../net/group-photo.js"
import { ago } from "./time.js"
import { GroupJoinSheet } from "./GroupJoinSheet.jsx"
import { GroupCreateSheet } from "./GroupCreateSheet.jsx"
import { useUnreadGroups } from "./MessagesTabs.jsx"
import { groupFold, outsideLine } from "../net/group-web-fold.js"
import { useDmTrust } from "./useDmTrust.js"
import { useBlocks } from "./useBlocks.js"
import { GroupMuteMenu, useGroupMute, BELL_OFF } from "./GroupMuteMenu.jsx"
import { Icon } from "./FeedPickerMenu.jsx"
import { LivePill, useLiveGroups } from "./GroupLive.jsx"
import { groupAboutHash } from "../net/group-page.js"
import { GroupRelaysSection } from "../screens/groups/GroupRelaysSection.jsx"

/** What net/groups.js knows now, redrawn on every change. */
export function useGroups() {
  const [, tick] = useState(0)
  useEffect(() => onGroups(() => tick(n => n + 1)), [])
  return getGroups()
}

/** The phone's address of a group's chat; the desktop shows it beside Messages (desktop/routes.js). */
export const groupHash = ref => `#/group/${encodeURIComponent(groupKey(ref))}`

/** The group's picture (an https link from its 39000), else its first letter. */
export function GroupFace({ name, picture, size = 44 }) {
  const [broken, setBroken] = useState(false)
  return picture && !broken
    ? <img class="group-face" src={picture} alt="" width={size} height={size} loading="lazy" referrerpolicy="no-referrer" onError={() => setBroken(true)} />
    : <span class="group-face group-face-letter" style={{ width: `${size}px`, height: `${size}px` }} aria-hidden="true">{(name || "#").slice(0, 1).toUpperCase()}</span>
}

/** One message as a row's second line. */
const lineOf = m => ({ text: `${m.mine ? "You: " : ""}${lastPreview(groupPreviewText(m.text))}`, at: m.at })

/** A row's second line: why the group can't be shown, else the last message, else where it is in loading. `foldOf`
 *  (message -> FOLDS value, nothing revealed): a last message from outside your web shows its fold label, never its
 *  words, as the chat folds it (net/group-web-fold.js). */
export function rowLine(g, e, foldOf = null) {
  const st = g.groups.get(groupKey(e.ref)), relay = g.relay(e.ref.relay)
  if (st?.problem) return { text: st.problem, trouble: true }
  if (relay.state === "down") return { text: relay.reason, trouble: true }
  const last = st?.messages.at(-1)
  const folded = foldOf ? outsideLine(foldOf(last), last) : null
  if (folded) return { text: folded, at: last.at }
  if (last) return lineOf(last)
  return { text: st?.loaded ? "No messages yet" : "Loading…" }
}

/** One group's row; `live` (people in its voice room now) adds a "Live · N" pill. A group muted here (group-mute.js)
 *  keeps its dot, in grey, and wears a bell-slash by its name, so something new still shows without asking for
 *  attention; the bell at its end (or a right-click on it) picks the group's Notifications. `hit`: the message a search
 *  found, shown instead of the last line (GroupsFound.jsx). */
export function GroupRow({ g, e, me, unread, foldOf, live = 0, hit = null }) {
  const key = groupKey(e.ref), st = g.groups.get(key), name = st?.info?.name ?? e.name ?? e.ref.id, line = hit ? lineOf(hit) : rowLine(g, e, foldOf)
  const [menu, setMenu] = useState(false)
  const muted = useGroupMute(me, key).mode === "muted"
  return (
    <div class="group-row-wrap">
      <a class={`dm-row group-row${unread ? " unread" : ""}${muted ? " group-muted" : ""}`} href={groupHash(e.ref)} onClick={() => openChatAt(key, hit?.id)}
        onContextMenu={ev => { ev.preventDefault(); setMenu(true) }}>
        <span class="dm-avatar"><GroupFace name={name} picture={st?.info?.picture} />{unread && <span class="dm-dot" aria-hidden="true" />}</span>
        <span class="dm-row-text">
          <span class="dm-row-head">
            <span class="group-name">{name}</span>{muted && <span class="group-muted-icon" title="Muted"><Icon d={BELL_OFF} size={14} /><span class="sr-only">, muted</span></span>}{unread && <span class="sr-only">, unread</span>}
            <span class="group-host muted small">{groupHost(e.ref)}</span>
            {live > 0 && <LivePill n={live} />}
            {line.at && <time class="note-time dm-time" datetime={new Date(line.at * 1000).toISOString()}>{ago(line.at)}</time>}
          </span>
          <span class={`dm-row-last${line.trouble ? " group-trouble" : ""}`}>{line.text}</span>
        </span>
      </a>
      {/* The picture opens the group's page (a link of its own over the row's, as links don't nest); the row, its chat. */}
      <a class="group-face-link" href={groupAboutHash(e.ref)} aria-label={`About ${name}`} title={`About ${name}`} />
      <GroupMuteMenu me={me} groupKey={key} name={name} open={menu} setOpen={setMenu} />
    </div>
  )
}

/** The Groups tab of Messages: "Join a group" at the top, then a row per group with a dot on one with unread. */
export function GroupsSection({ ctx }) {
  const g = useGroups()
  const unread = useUnreadGroups(g)
  const live = useLiveGroups(ctx) // group key -> people in its voice room now
  const [joining, setJoining] = useState(false)
  const [creating, setCreating] = useState(false)
  // The last line folds as the chat does (GroupChatScreen): the trust set Messages uses, the block list, nothing revealed.
  const trusted = useDmTrust(ctx)
  const { blocked, loaded } = useBlocks(ctx)
  const foldOf = m => groupFold(m, { me: ctx.session.pubkey, follows: ctx.account?.follows ?? [], trusted, blocked, blocksLoaded: loaded === true })
  if (!g.me || g.me !== ctx.session.pubkey) return null
  return (
    <section class="groups-section" aria-label="Groups">
      {/* The tab above names the list; the heading stays for screen readers. */}
      <h3 class="sr-only">Groups</h3>
      {g.canSign && <div class="groups-join-top"><button type="button" class="groups-join-btn" onClick={() => setJoining(true)}>+ Join a group</button><button type="button" class="groups-join-btn" onClick={() => setCreating(true)}>+ New group</button></div>}
      {!g.entries.length && !g.requests.length && (
        <p class="status-line muted small">{g.listLoaded ? "You're not in any groups yet." : "Looking for your groups…"}{g.canSign && g.listLoaded ? " Join one with its link." : ""}</p>
      )}
      {g.entries.map(e => <GroupRow key={groupKey(e.ref)} g={g} e={e} me={g.me} unread={unread.has(groupKey(e.ref))} foldOf={foldOf} live={live.get(groupKey(e.ref)) ?? 0} />)}
      {/* Requests an invite-only group's relay took that no admin has approved yet: kept so you know you asked (one-tap
          join, Logen 12-04). Tapping one opens its page, with Cancel request. */}
      {g.requests.filter(r => !g.entries.some(e => groupKey(e.ref) === groupKey(r.ref))).map(r => {
        const st = g.groups.get(groupKey(r.ref)), name = st?.info?.name ?? r.name ?? r.ref.id
        return (
          <a key={`req:${groupKey(r.ref)}`} class="dm-row group-row group-requested" href={groupHash(r.ref)}>
            <span class="dm-avatar"><GroupFace name={name} picture={st?.info?.picture} /></span>
            <span class="dm-row-text">
              <span class="dm-row-head"><span class="group-name">{name}</span><span class="group-host muted small">{groupHost(r.ref)}</span></span>
              <span class="dm-row-last">Requested · waiting for an admin</span>
            </span>
          </a>
        )
      })}
      <GroupRelaysSection refs={g.entries.map(e => e.ref)} />
      {creating && <GroupCreateSheet ctx={ctx} onClose={() => setCreating(false)} onCreated={ref => { setCreating(false); location.hash = groupHash(ref) }} />}
      {joining && <GroupJoinSheet onClose={() => setJoining(false)} onJoined={ref => { setJoining(false); location.hash = groupHash(ref) }} />}
    </section>
  )
}
