// The By person feed (net/by-person.js): the people you follow who posted this week, newest activity first, read ones
// kept without a count; a tap shows
// only that person's notes and marks them seen. Everything is read from Haven /feed, the Following feed's store, kept
// fresh the way Following keeps it: the same sync when it hasn't run lately, and the same live watch while shown.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { FeedRows, rootFetcher } from "../components/FeedRows.jsx"
import { SkeletonRows } from "../components/FeedExtras.jsx"
import { EmptyState } from "./EmptyState.jsx"
import { useProfile } from "../components/useProfile.js"
import { useBlocks } from "../components/useBlocks.js"
import { ago } from "../components/time.js"
import { npubEncode } from "nostr-tools/nip19"
import { fetchProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { followingRelays, sharedFollowingPlan } from "../net/feed-outbox-plan.js"
import { syncedRecently } from "../net/feed-synced.js"
import { loadLayout } from "../net/feed-layout.js"
import { freshenFeed } from "../net/by-person-sync.js"
import { watchFollowing } from "../net/feed-live.js"
import { loadFilters, onFilters } from "../net/feed-filters.js"
import { isBlockedNote } from "../net/blocks.js"
import { PERSON_PAGE, loadSeen, markSeen, personRows, preview, readByPerson, readPerson } from "../net/by-person.js"

if (import.meta.env) import("../styles/by-person.css")

const nowS = () => Math.floor(Date.now() / 1000)
const nameOf = (p, pk) => p?.display_name || p?.name || npubEncode(pk).slice(0, 12) + "…"

export function ByPersonScreen({ ctx }) {
  const { vault, account } = ctx
  const me = ctx.session?.pubkey
  const follows = account.follows
  const { blocked } = useBlocks(ctx)
  const [rows, setRows] = useState(null)
  const [person, setPerson] = useState(null) // the pubkey open, or null for the list
  const [line, setLine] = useState("")
  // The Feed's Reposts switch (issue #3977): on, a follow's reposts sit under them; flipped, the list is read again.
  const [reposts, setReposts] = useState(() => loadFilters().reposts)
  useEffect(() => onFilters(() => setReposts(loadFilters().reposts)), [])
  const personNow = useRef(null)
  personNow.current = person
  const repostsNow = useRef(reposts)
  repostsNow.current = reposts
  // Blocked people and muted words, on the reposted note too (a follow can repost a blocked person).
  const blockedNow = useRef(blocked)
  blockedNow.current = blocked
  const hide = ev => isBlockedNote(ev, blockedNow.current)

  const readRows = async () => {
    const now = nowS(), withReposts = repostsNow.current
    const got = personRows(await readByPerson(vault, follows, now, { reposts: withReposts }).catch(() => []), follows, loadSeen(me), now, { reposts: withReposts, hide })
    setRows(got)
    if (got.length) fetchProfiles(vault, got.map(r => r.pubkey), uniq([...account.relays.read, ...DEFAULT_RELAYS])).catch(() => {})
  }
  // The Following feed's own refresh: its sync when none ran lately, then its live watch, saving into /feed.
  useEffect(() => {
    if (!follows.length) return
    let live = true
    const relays = followingRelays(account)
    const outboxes = sharedFollowingPlan({ me, vault, follows, relays })
    readRows()
    if (!syncedRecently(me, follows) && navigator.onLine) setLine("Checking for new notes…")
    freshenFeed({ vault, me, account }).then(ran => { if (live && ran) readRows() }).finally(() => live && setLine(""))
    const close = watchFollowing({ vault, follows, relays, outboxes, since: nowS() - 60, onNotes: () => { if (live && !personNow.current) readRows() } })
    return () => { live = false; close() }
  }, [follows.length, me])
  const firstReposts = useRef(true)
  useEffect(() => { if (firstReposts.current) firstReposts.current = false; else if (follows.length) readRows() }, [reposts, blocked])

  const open = pk => { markSeen(me, pk, nowS()); setPerson(pk) }
  const back = () => { setPerson(null); readRows() }

  if (person) return <PersonNotes ctx={ctx} pubkey={person} reposts={reposts} onBack={back} />
  const shown = rows?.filter(r => !blocked.has(r.pubkey))
  return (
    <div class="reader-feed by-person">
      {line && <div class="status-line">{line}</div>}
      {!follows.length ? <p class="empty">{account.loaded ? "By person shows the people you follow who posted this week. Follow someone first." : "Loading your follows…"}</p>
        : rows === null ? <SkeletonRows count={4} label="Reading your feed…" />
        : !shown.length ? <EmptyState title="No posts this week" detail="People you follow show up here when they post something." />
        : <ul class="bp-list" aria-label="People you follow">
          {shown.map(r => <PersonRow key={r.pubkey} row={r} onOpen={() => open(r.pubkey)} />)}
        </ul>}
    </div>
  )
}

function PersonRow({ row, onOpen }) {
  const p = useProfile(row.pubkey)
  const name = nameOf(p, row.pubkey)
  const text = preview(row.latest)
  return (
    <li>
      <button type="button" class={row.count > 0 ? "bp-row bp-new" : "bp-row"} onClick={onOpen}
        aria-label={row.count > 0 ? `${name}, ${row.count} new` : name}>
        <Avatar pubkey={row.pubkey} size={44} liveTap={false} />
        <span class="bp-main">
          <span class="bp-top"><span class="bp-name">{name}</span><span class="bp-when">{ago(row.latest.created_at)}</span></span>
          <span class="bp-preview">{text || "…"}</span>
        </span>
        {row.count > 0 && <span class="bp-count" aria-hidden="true">{row.count > 99 ? "99+" : row.count}</span>}
      </button>
    </li>
  )
}

/** One person's notes from /feed, with Older from /feed too. In Following's layout (Logen 2026-12-10, fa5006a0): with
 *  Threaded View on, their replies too, each under the start of its thread (fetched as Following fetches it). Every
 *  note of theirs carries the full action bar, as a Following card does (Logen 2026-12-14 c1bef998 "needs all
 *  actions"): in Threaded View their lines are drawn open (FeedRows fullBy), not lines to tap open first. */
function PersonNotes({ ctx, pubkey, reposts, onBack }) {
  const p = useProfile(pubkey)
  const { blocked } = useBlocks(ctx)
  const [notes, setNotes] = useState(null)
  const [more, setMore] = useState(false)
  const [layout] = useState(() => loadLayout("following"))
  const threaded = layout === "threaded"
  const fetchRoots = useMemo(() => rootFetcher(ctx.vault, uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS])), [ctx.vault])
  const load = async until => {
    const got = await readPerson(ctx.vault, pubkey, { until, replies: threaded, reposts, hide: ev => isBlockedNote(ev, blocked) }).catch(() => [])
    setNotes(have => (until ? [...(have ?? []), ...got.filter(g => !have?.some(h => h.id === g.id))] : got))
    setMore(got.length >= PERSON_PAGE / 2)
  }
  useEffect(() => { load(); globalThis.scrollTo?.(0, 0) }, [pubkey])
  const firstReposts = useRef(true)
  useEffect(() => { if (firstReposts.current) firstReposts.current = false; else load() }, [reposts, blocked])
  return (
    <div class="reader-feed by-person">
      <div class="bp-head">
        <button type="button" class="bp-back" onClick={onBack} aria-label="Back to people">‹ People</button>
        <a class="bp-who" href={`#/profile/${pubkey}`}><Avatar pubkey={pubkey} size={28} liveTap={false} /><span>{nameOf(p, pubkey)}</span></a>
      </div>
      {notes === null ? <SkeletonRows count={3} />
        : !notes.length ? <p class="empty">No notes from them saved yet.</p>
        : <>
          <FeedRows notes={notes} layout={layout} fetchRoots={fetchRoots} fullBy={pubkey} />
          {more && <button class="more" onClick={() => load(notes.at(-1).created_at - 1)}>Older notes</button>}
        </>}
    </div>
  )
}
