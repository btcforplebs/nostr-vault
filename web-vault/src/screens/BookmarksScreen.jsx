// Vault › Bookmarks (iPhone BookmarksView; parity N1): your kind 10003 bookmarks, newest first: notes by id (this
// browser's vault first, then your relays) and articles by their address. Private bookmarks are listed apart, as
// encrypted in your list. A row's ••• menu moves or removes the bookmark, also when its post can't be found.
import { useEffect, useState } from "preact/hooks"
import { NoteCard } from "../components/NoteCard.jsx"
import { MissingBookmark } from "../components/BookmarkMenuItem.jsx"
import { SkeletonList } from "../components/Loading.jsx"
import { loadBookmarks, bookmarksState, onBookmarks } from "../net/bookmarks.js"
import { entries } from "../net/bookmark-entries.js"
import { fetchEntries, fetchPrivateEntries } from "../net/bookmark-notes.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { VaultPagesMenu } from "./VaultPagesMenu.jsx"

export function BookmarksScreen({ ctx }) {
  const [, bump] = useState(0)
  const [notes, setNotes] = useState(() => new Map()) // entry -> its event, null where none was found
  const [asking, setAsking] = useState(false)
  const read = () => { setAsking(true); return loadBookmarks(ctx, { retry: true }).catch(() => {}).finally(() => setAsking(false)) }
  useEffect(() => {
    read()
    const off = onBookmarks(() => bump(n => n + 1)), online = () => { if (!bookmarksState().checked) read() }
    globalThis.addEventListener?.("online", online)
    return () => { off(); globalThis.removeEventListener?.("online", online) }
  }, [])
  const s = bookmarksState()
  const loaded = s.pubkey === ctx.session.pubkey && s.event !== undefined
  const pub = loaded ? entries(s.event?.tags ?? []) : []
  const priv = loaded ? [...s.privateSet] : []
  const key = `${pub.join()}|${priv.join()}`
  useEffect(() => {
    if (!loaded) return
    let live = true
    const relays = uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS])
    const lacks = e => !notes.get(e), open = pub.filter(lacks), hidden = priv.filter(lacks)
    Promise.all([fetchEntries(ctx, open, relays), fetchPrivateEntries(ctx, hidden)]).then(([a, b]) => {
      if (live) setNotes(held => new Map([...held, ...open.map((e, i) => [e, a[i]]), ...hidden.map((e, i) => [e, b[i]])]))
    })
    return () => { live = false }
  }, [loaded, key])
  // By the entry itself, so a row's menu can never act on another bookmark while the list changes.
  const row = e => { const ev = notes.get(e); return ev ? <NoteCard key={e} event={ev} memoryOnly /> : <MissingBookmark key={e} ctx={ctx} entry={e} loading={ev === undefined} /> }
  return (
    <main class="screen bookmarks">
      <header class="screen-head"><VaultPagesMenu ctx={ctx} current="bookmarks" /><h2 class="sr-only">Bookmarks</h2></header>
      {!loaded ? <p class="status-line" role="status">Reading your bookmarks…</p>
        : !pub.length && !priv.length && !s.checked && !s.privateNote ? <p class="empty" role="status">{asking ? "Reading your bookmarks…" : <>Your relays couldn't be asked for your bookmarks. <button type="button" class="small" onClick={read}>Try again</button></>}</p>
        : !pub.length && !priv.length ? <p class="empty">No bookmarks yet. Use Bookmark in a note's ••• menu to keep it here.</p>
        : !notes.size ? <SkeletonList rowClass="note" avatar={36} label="Reading your bookmarks…" />
        : <>
          {pub.map(row)}
          {priv.length > 0 && <section class="bookmarks-private">
            <div class="section-label">Private bookmarks</div>
            <p class="status-line muted small">Only you can see these. They are encrypted in your bookmarks list.</p>
            {priv.map(row)}
          </section>}
        </>}
      {loaded && s.privateNote && <p class="status-line muted small">Your private bookmarks weren't read ({s.privateNote}).</p>}
    </main>
  )
}
