// Messages: the user's conversations, newest first (iPhone DMInboxView). Read from Haven's /chat and the relays
// through net/dms.js; the text is decrypted in memory only. Blocked people's conversations are left out. Unread
// conversations are bold with a count, as on the iPhone (net/dm-read.js). People outside the user's Web of Trust
// whom the user never wrote to wait under Requests (net/dm-trust.js, the iPhone's DMTrust): the tray button at the top
// right opens them at #/messages/requests, and they never count towards an unread badge. The search runs on this
// device only (MessagesTools.jsx, net/dm-search.js), and finds joined groups too
// (net/group-search.js). Its own tab now (Logen 12-02), so the title shows: no Vault menu takes its place.
import { useEffect, useRef, useState } from "preact/hooks"
import { GroupsSection, useGroups } from "../components/GroupsSection.jsx"
import { MessagesTabs, useMessagesTab, useLoudUnreadGroups } from "../components/MessagesTabs.jsx"
import { decode } from "nostr-tools/nip19"
import { PeerFace, PeerName } from "../components/DmPeer.jsx"
import { membersOf } from "../net/dm-room.js"
import { ago } from "../components/time.js"
import { useBlocks } from "../components/useBlocks.js"
import { MentionPicker } from "../components/MentionPicker.jsx"
import { askDmProfiles } from "../net/dm-profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, pool, uniq } from "../net/pool.js"
import { inboxRelays } from "../net/dm-inbox-relays.js"
import { markRead, onRead, unreadCounts } from "../net/dm-read.js"
import { forgetDeclinedAuth, getAuthProblems, onAuthProblems } from "../net/dm-read-auth.js"
import { signInNow } from "../net/relay-auth.js"
import { conversations, loadedRecently, forgetUnopened, getMessages, lastPreview, loadMessages, onMessages, openMore, claimResync, onResyncNeeded, watchMessages } from "../net/dms.js"
import { SkeletonList } from "../components/Loading.jsx"
import { hiddenFromUnread, useDmTrust } from "../components/useDmTrust.js"
import { searchChats } from "../net/dm-search.js"
import { searchGroups } from "../net/group-search.js"
import { groupFold } from "../net/group-web-fold.js"
import { GroupsFound } from "../components/GroupsFound.jsx"
import { RequestsButton, searchName } from "./MessagesTools.jsx"
import { MessagesSearchBar, MessagesSearchButton } from "./MessagesSearchToggle.jsx"
import { MessagesOlder, MessagesOlderEnd, useOlder, useOlderMessages } from "./MessagesOlder.jsx"
import { splitConversations } from "../net/dm-trust.js"
import { openChatAt } from "../net/chat-open-at.js"

// The people strip under "New message" is the composer's @mention picker; its styles come with it.
if (import.meta.env) import("../styles/compose.css")

let lastDrop = null

/** Messages state for a screen, loading once and re-rendering as messages land. `refresh` (the iPhone's pull to
 *  refresh) looks at the relays again; `retry` also asks again for every message that isn't open (the signer refused
 *  or stopped answering: `trouble`). Coming back to the tab after five minutes, or back online, looks again
 *  too (DMService.syncOnForeground / reconnect), with a fresh live subscription. `syncing` while a look is running. */
export function useMessages(ctx) {
  const [m, setM] = useState(getMessages)
  const [round, setRound] = useState(0)
  const [syncing, setSyncing] = useState(false)
  // Refresh and Try again read every inbox relay in full; any other look asks only for what is newer (dms.js inboxSince).
  const full = useRef(false)
  useEffect(() => {
    const off = onMessages(() => setM(getMessages()))
    let stop = () => {}
    let live = true
    ;(async () => {
      const relays = inboxRelays(ctx) // looked up while Haven's copies open (loadMessages)
      // Opening a screen right after a load (list -> conversation -> back) keeps what's held and only listens.
      if (round === 0 && loadedRecently(ctx.session.pubkey)) { const r = await relays; if (live) stop = watchMessages(ctx, r); return }
      setSyncing(true)
      const whole = full.current
      full.current = false
      try {
        await loadMessages(ctx, relays, { full: whole }).catch(() => {})
        if (live) stop = watchMessages(ctx, await relays)
      } finally { if (live) setSyncing(false) }
    })()
    return () => { live = false; off(); stop() }
  }, [ctx.session.pubkey, round])
  useEffect(() => {
    // Both screens may be mounted (desktop list + thread): claimResync lets only one of them look.
    const back = () => { if (document.visibilityState === "visible" && claimResync()) setRound(r => r + 1) }
    const online = () => { if (claimResync({ after: 10_000 })) setRound(r => r + 1) }
    // A relay dropped after a failed AUTH (dms.js) took its live subscription with it: look again at once. Each drop
    // hands every listener the same list, so with both screens mounted only the first one looks.
    const dropped = urls => { if (urls === lastDrop) return; lastDrop = urls; setRound(r => r + 1) }
    const offDropped = onResyncNeeded(dropped)
    document.addEventListener("visibilitychange", back)
    addEventListener("online", online)
    return () => { offDropped(); document.removeEventListener("visibilitychange", back); removeEventListener("online", online) }
  }, [])
  // `refresh` (AuthTrouble's Sign in again) looks again without forgetting what was settled: wraps found not to be the user's, and ones refused past
  // MAX_REFUSALS, stay settled, so a routine tap never costs a bunker user a run of prompts. Only "Try again" does.
  // Both also ask again about an inbox whose AUTH was declined; a return to the tab doesn't (dm-read-auth.js).
  const retry = () => { forgetUnopened(); forgetDeclinedAuth(); full.current = true; setRound(r => r + 1) }
  return { ...m, syncing, retry, refresh: () => { forgetDeclinedAuth(); full.current = true; setRound(r => r + 1) } }
}

/** Unread counts per conversation, re-counted as messages land or are read. `total` leaves Requests out (they are
 *  unread but silent). -> { counts: Map peer -> n, total } */
export function useUnread(ctx, messages, blocked, trusted = new Set()) {
  const [, setTick] = useState(0)
  useEffect(() => onRead(() => setTick(t => t + 1)), [])
  const counts = unreadCounts(messages, ctx.session.pubkey, blocked)
  const hidden = hiddenFromUnread(messages, ctx.session.pubkey, blocked, trusted)
  let total = 0
  for (const [peer, n] of counts) if (!hidden.has(peer)) total += n
  return { counts, total }
}

/** Whether the address is the Requests list ("#/messages/requests", maybe with a desktop "?dm="). */
export const isRequestsHash = (hash = location.hash) => /^#\/?messages\/requests(\?|$)/.test(hash)

/** Messages past the first load's ceiling, or held back live (dm-live.js): open the next lot. */
export function OpenMore({ ctx, more }) {
  const [busy, setBusy] = useState(false)
  if (!more) return null
  const go = async () => { setBusy(true); try { await openMore(ctx) } finally { setBusy(false) } }
  return (
    <div class="status-line">
      {more === 1 ? "1 more message isn't open yet." : `${more} more messages aren't open yet.`}{" "}
      <button type="button" class="small" disabled={busy} onClick={go} aria-busy={busy || undefined}>{busy ? (ctx.session.method === "nip46" ? "Waiting for your signer…" : "Opening…") : "Open more"}</button>
    </div>
  )
}

/** Messages too long for one request to a bunker (net/bunker-size.js) are never asked about: how many, said quietly. */
export function TooBig({ n }) {
  if (!n) return null
  return <p class="status-line muted small">{n === 1 ? "1 message is" : `${n} messages are`} too big for your signer to open.</p>
}

/** With a bunker, the bunker decrypts and encrypts message text for the page, so it sees that text. Said once, plainly. */
export function BunkerNote({ ctx }) {
  if (ctx.session.method !== "nip46") return null
  return <p class="status-line muted small">Your bunker opens and seals your messages for this page, so the bunker app sees their text.</p>
}

const hostOf = url => { try { return new URL(url).host } catch { return url } }

/** A relay that wanted a sign-in before showing messages and didn't get one (dm-read-auth.js): say which, in our
 *  words, with Sign in again to ask again (the only way it is asked again: a declined sign-in isn't asked on its own).
 *  With a bunker nothing signs by itself ("held"): `Sign in now` signs in once to each such relay (relay-auth.js),
 *  as the relay's own page does, and the reads held for it go again. */
export function AuthTrouble({ refresh, net = pool }) {
  const [problems, setProblems] = useState(getAuthProblems)
  const [signing, setSigning] = useState(false)
  useEffect(() => onAuthProblems(() => setProblems(getAuthProblems())), [])
  if (!problems.length) return null
  const heldUrls = problems.filter(p => p.kind === "held").map(p => p.url)
  const signIn = async () => {
    if (signing) return
    setSigning(true)
    try { for (const url of heldUrls) await signInNow(url, net).catch(() => false) } finally { setSigning(false) }
  }
  return (
    <div class="status-line error" role="alert">
      {problems.map(({ url, kind }) => (
        <span key={url} class="dm-auth-problem">
          {kind === "held"
            ? `${hostOf(url)} asks you to sign in before it shows your messages. `
            : kind === "declined"
            ? `${hostOf(url)} asks you to sign in before it shows your messages, and your signer didn't. `
            : `${hostOf(url)} turned down your sign-in, so messages kept there can't be read here. `}
        </span>
      ))}
      {heldUrls.length > 0 && <button type="button" class="small" disabled={signing} onClick={signIn}>Sign in now</button>}
      {heldUrls.length < problems.length && <button type="button" class="small" onClick={refresh}>Sign in again</button>}
    </div>
  )
}

/** The signer stopped answering while messages were being opened: say so, and offer to ask again. */
export function SignerTrouble({ trouble, retry }) {
  if (!trouble) return null
  return (
    <div class="status-line error" role="alert">
      Some messages aren't open yet: {trouble} <button type="button" class="small" onClick={retry}>Try again</button>
    </div>
  )
}

/** Messages: a tab of its own on the phone (Logen 12-02, where Search was) and a rail row on the desktop. */
export function MessagesScreen({ ctx }) {
  const { messages, note, trouble, retry, refresh, more, tooBig, loaded, syncing } = useMessages(ctx)
  const { blocked, loaded: blocksLoaded } = useBlocks(ctx)
  const [to, setTo] = useState("")
  const [err, setErr] = useState("")
  const toBox = useRef(null)
  const [people, setPeople] = useState(false) // the people strip: open while the box has focus, until Escape
  const trusted = useDmTrust(ctx)
  const me = ctx.session.pubkey
  const { inbox, requests } = splitConversations(conversations(messages, blocked), messages, me, trusted)
  const showRequests = isRequestsHash()
  const [query, setQuery] = useState("")
  const [searching, setSearching] = useState(false) // the field behind the magnifier is out (Apple #3012)
  useEffect(() => { setQuery(""); setSearching(false) }, [showRequests]) // a search is for the list it was typed over
  // A pick from the Messages tab's hold menu (DockTabMenu.jsx goTo) asks for the list whole.
  useEffect(() => { const clear = () => { setQuery(""); setSearching(false) }; addEventListener("nv:messages-reset", clear); return () => removeEventListener("nv:messages-reset", clear) }, [])
  const all = showRequests ? requests : inbox
  const list = searchChats(all, messages, query, searchName)
  const inboxPeers = new Set(inbox.map(c => c.peer))
  // Only a name is looked up: a key (whole or mistyped) or an address would tell the search relays who you mean to write to.
  const showPeople = people && peopleQuery(to)
  const { counts, total } = useUnread(ctx, messages, blocked, trusted)
  // Direct | Groups (Logen 12-03), remembered. Requests is part of Direct, so it shows no tabs.
  const [tab, pickTab] = useMessagesTab()
  const g = useGroups()
  const unreadGroups = useLoudUnreadGroups(g) // muted groups leave the tab dot (group-mute.js)
  const groupsTab = !showRequests && tab === "groups"
  // Older messages load while something is typed; the words stay on this page (net/dm-older.js).
  const older = useOlderMessages(ctx, searching && !!query.trim() && !groupsTab, loaded && !syncing)
  // Not searching: a conversation whose newest message is older than the first load comes in at the end of the list.
  const olderList = useOlder(ctx, { count: all.length, loaded: loaded && !syncing && !note, step: 5 })
  // Joined groups by name and by the messages already here; both tabs find them, Requests is people only. Folded as
  // the chat folds them (GroupsSection.jsx), so a message behind Reveal is never found. null: nothing typed.
  const foldOf = m => groupFold(m, { me, follows: ctx.account?.follows ?? [], trusted, blocked, blocksLoaded: blocksLoaded === true })
  const groupsFound = searching && !showRequests ? searchGroups(g, query, { me, foldOf }) : null
  const canSearch = groupsTab ? g.me === me && g.entries.length > 0 : all.length > 0
  const searchLabel = showRequests ? "Search requests" : groupsTab ? "Search groups" : "Search messages"

  useEffect(() => {
    const relays = uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS, ...PROFILE_RELAYS])
    askDmProfiles(ctx.vault, all.flatMap(c => membersOf(c.peer)), relays)
  }, [all.map(c => c.peer).join()])

  const open = e => {
    e.preventDefault()
    const pk = pubkeyOf(to.trim())
    if (!pk) return setErr("Pick someone from the list, or paste an npub, nprofile or hex public key.")
    setErr(""); setTo("")
    location.hash = `#/dm/${pk}`
  }

  const searchBar = <MessagesSearchBar value={query} onInput={setQuery} label={searchLabel} onClose={() => setSearching(false)} />

  return (
    <main class="screen">
      {/* Direct | Groups sits where the Feed's picker does, top left, in place of the title (Logen 12-03). */}
      <header class={showRequests ? "screen-head dm-head" : "screen-head dm-head feed-head"}>
        {showRequests && <a class="small button" href="#/messages">‹ Messages</a>}
        {showRequests ? <h2>Requests</h2> : <MessagesTabs tab={tab} onPick={pickTab} unread={{ direct: total > 0, groups: unreadGroups.size > 0 }} />}
        <span class="dm-head-actions">
          {!showRequests && !groupsTab && total > 0 && <button type="button" class="small" onClick={() => markRead(me, [...messages.values()].filter(m => inboxPeers.has(m.peer)))}>Mark all read</button>}
          {canSearch && <MessagesSearchButton open={searching} onOpen={() => setSearching(true)} label={searchLabel} />}
          {!showRequests && !groupsTab && <RequestsButton />}
        </span>
      </header>
      {groupsTab ? <>
      {searching && canSearch && searchBar}
      {!groupsFound ? <GroupsSection ctx={ctx} />
        : groupsFound.length ? <GroupsFound g={g} found={groupsFound} foldOf={foldOf} />
        : <div class="empty"><strong>No matches</strong><p class="small">No group name or group message loaded here matches “{query.trim()}”. Opening a group loads more of its messages.</p></div>}
      </> : <>
      {note && <div class="status-line">Your messages can't be read here ({note}).</div>}
      <BunkerNote ctx={ctx} />
      <SignerTrouble trouble={trouble} retry={retry} />
      <AuthTrouble refresh={refresh} />
      <OpenMore ctx={ctx} more={more} />
      <TooBig n={tooBig} />
      {!showRequests && <form class="dm-new" onSubmit={open}>
        <input ref={toBox} value={to} onInput={e => { setTo(e.currentTarget.value); setErr(""); setPeople(true) }}
          onFocus={() => setPeople(true)} onBlur={() => setPeople(false)} placeholder="New message to a name or npub…" autocapitalize="off" autocorrect="off" spellcheck={false}
          aria-label="New message to" aria-controls={showPeople ? "mention-picker" : undefined} />
        <button type="submit" class="small" disabled={!to.trim()}>Open</button>
      </form>}
      {/* MessageComposerView's search: people by name (follows first, then a NIP-50 search), picked to open the thread. */}
      {showPeople && (
        <div class="dm-people">
          <MentionPicker ctx={ctx} query={to.trim()} input={toBox} onClose={() => setPeople(false)}
            onPick={pk => { setTo(""); setErr(""); location.hash = `#/dm/${pk}` }} />
        </div>
      )}
      {err && <div class="status-line error">{err}</div>}
      {searching && canSearch && searchBar}
      {searching && query.trim() && all.length > 0 && !note && <MessagesOlder older={older} />}
      {/* They never notify, so the inbox says they are there; no count (Logen 11-04). */}
      {!showRequests && !query && inbox.length > 0 && requests.length > 0 && <a class="status-line dm-requests-line" href="#/messages/requests">Messages from people outside your Web of Trust are in Requests ›</a>}
      {showRequests && <p class="status-line muted small">From people outside your Web of Trust. Replying moves a conversation to Messages.</p>}
      {!loaded && !all.length ? <>
          {ctx.session.method === "nip46" && <p class="status-line">Your signer may ask you to approve.</p>}
          <SkeletonList rowClass="dm-row" avatar={44} label="Opening your messages…" />
        </>
        : query && all.length && !list.length ? !groupsFound?.length && <div class="empty"><strong>{older.busy ? "Nothing found so far" : "No matches"}</strong><p class="small">Nothing in your {showRequests ? "requests" : "messages"} {older.done && !older.failed.length ? "" : "loaded here "}matches “{query.trim()}”.</p></div>
        : !list.length ? (note ? null : showRequests ? <div class="empty"><strong>No Requests</strong></div> : (
          // DMInboxView's empty state; the web composer is the "New message to" box above, not a button.
          <div class="empty"><strong>No Messages Yet</strong><p class="small">{requests.length ? <>Start an encrypted conversation with New message above.<br />Requests from people outside your Web of Trust are behind the tray at the top.</> : <>Start an encrypted conversation<br />with New message above</>}</p></div>
        ))
        : list.map(c => { const unread = counts.get(c.peer) ?? 0; return (
          <a key={c.peer} class={unread ? "dm-row unread" : "dm-row"} href={`#/dm/${c.peer}`} onClick={() => openChatAt(c.peer, c.hit?.id)}>
            {/* A stranger's picture waits: their server would learn your IP the moment the list draws. As DMInboxView's
                row: an unread dot on the face, the time in the accent while unread, the count only past 1, two lines. */}
            <span class="dm-avatar"><PeerFace id={c.peer} size={44} follows={ctx.account.follows} />{unread > 0 && <span class="dm-dot" aria-hidden="true" />}</span>
            <span class="dm-row-text">
              {/* The row reads as its name, last message and time; the unread count is said after the name, never instead of it (B12). */}
              <span class="dm-row-head"><PeerName id={c.peer} />{unread > 0 && <span class="sr-only">, {unread} unread</span>}<time class="note-time dm-time" datetime={new Date(c.last.at * 1000).toISOString()}>{ago(c.last.at)}</time></span>
              <span class="dm-row-foot">
                <span class="dm-row-last">{(c.hit ?? c.last).from === ctx.session.pubkey ? "You: " : ""}{lastPreview((c.hit ?? c.last).content)}</span>
                {unread > 1 && <span class="dm-unread">{unread > 99 ? "99+" : unread}</span>}
              </span>
            </span>
          </a>
        ) })}
      {!query && loaded && !note && messages.size > 0 && <MessagesOlderEnd older={olderList} />}
      {groupsFound && all.length > 0 && <GroupsFound g={g} found={groupsFound} foldOf={foldOf} title />}
      {showRequests && list.length > 0 && <p class="status-line muted small">These people are outside your Web of Trust, so their messages never notify you. Reply to move a conversation to your inbox.</p>}
      </>}
    </main>
  )
}

/** Whether what's in "New message" is a name to look up: not a key, a near-key or an address. */
export const peopleQuery = s => {
  const q = String(s ?? "").trim()
  return !!q && !/^(npub1|nprofile1|nostr:)/i.test(q) && !/^[0-9a-f]{8,}$/i.test(q) && !q.includes("@") && !pubkeyOf(q)
}

/** npub / nprofile / 64-hex -> hex pubkey, else null. */
export function pubkeyOf(s) {
  if (/^[0-9a-f]{64}$/i.test(s)) return s.toLowerCase()
  try {
    const d = decode(s.replace(/^nostr:/, ""))
    if (d.type === "npub") return d.data
    if (d.type === "nprofile") return d.data.pubkey
  } catch {}
  return null
}
