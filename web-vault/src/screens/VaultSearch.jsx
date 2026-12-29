// The Vault's search (iPhone VaultSearchBar + VaultSearchResults): a field over the Vault's list that searches only your
// own things (Logen 12-02): All / Posts / Replies / Articles / Media / Reposts / Likes / Bookmarks / Hashtags / Links. "All" shows a few of each
// with "See all"; a hashtag opens its feed; a link opens, and its note is a tap away.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { NoteCard } from "../components/NoteCard.jsx"
import { ArticleCard } from "../components/ArticleCard.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { DEFAULT_RELAYS, pool, uniq } from "../net/pool.js"
import { ARTICLE_KIND, SECTIONS, sectionsOf, terms } from "../net/vault-search.js"
import { meshHost } from "../net/mesh-host.js"
import { VAULT_FIND, takeVaultSearch } from "../net/vault-search-open.js"
import { vaultSearchSession } from "../net/vault-search-session.js"
import { storesOf } from "../net/vault-other-accounts.js"
import { BOOKMARKS_KIND, bookmarksState, onBookmarks } from "../net/bookmarks.js"
import { latestList } from "../net/list-edit.js"
import { ownPubkeys } from "../session.js"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { fetchEntries, fetchPrivateEntries } from "../net/bookmark-notes.js"
import { Spinner } from "../components/Loading.jsx"
import { SearchBar } from "../components/SearchBar.jsx"
import { AT_TOP_PX, holdSpot, readingSpot } from "../components/feed-stay.js"

/** Rows per section under "All", and rows in one section: the relay walk keeps every match, and the cap keeps a
 *  common word from building thousands of rows (VaultSearchResults.preview / sectionCap). */
export const PREVIEW = 5
export const SECTION_CAP = 200

/** The Vault search's data (shared with the Reader, reader-vault.js): what is typed, what was found, busy. Typing waits
 *  300 ms; `now` (Return) searches at once, and the pause after it doesn't walk the stores a second time. Every account
 *  signed in on this browser is searched; your reposts, likes and bookmarks fill in after your posts
 *  (net/vault-search-session.js), with `found.pending` until they are all in. Your own posts still coming into this
 *  browser show as they land, with `found.loading` until then. `root`: the results' element, so a row being read keeps
 *  its height when others land above it (none: nothing to hold). */
export function useVaultSearch(ctx, root = null) {
  const me = ctx.session.pubkey
  const [text, setText] = useState("")
  const [found, setFound] = useState(null) // { query, pending, loading, order, accounts, who, ...results }
  const [busy, setBusy] = useState(false)
  const { blocked } = useBlocks(ctx)
  const live = useRef("")
  const session = useRef(null)
  const ctxRef = useRef(ctx)
  ctxRef.current = ctx
  const stay = useRef(null)
  const holdRow = () => {
    const el = root?.current?.closest(".desk-list") ?? null
    if (root?.current && !stay.current && (el ? el.scrollTop : scrollY) >= AT_TOP_PX) stay.current = { el, spot: readingSpot(root.current, el, { attr: "data-row-id" }) }
  }
  useLayoutEffect(() => { const s = stay.current; stay.current = null; if (s?.spot) holdSpot(root.current, s.el, s.spot) }, [found])
  useEffect(() => {
    const accounts = uniq([me, ...ownPubkeys()]).map(pubkey => ({ pubkey, stores: storesOf(ctx.vault, me, pubkey) }))
    session.current = vaultSearchSession({ accounts, blocked, net: navigator.onLine ? background(ctxRef) : null,
      onUpdate: f => { if (f.query !== live.current) return; holdRow(); setFound(f); setBusy(false) } })
    return () => session.current.close()
  }, [me])
  useEffect(() => session.current?.blocked(blocked), [blocked])

  const run = q => {
    live.current = q
    if (!terms(q)) { setFound(null); setBusy(false) } else setBusy(true)
    session.current?.find(q).catch(() => { if (live.current === q) { setFound(null); setBusy(false) } })
  }
  // A short pause, so typing doesn't walk the stores per key; Return searches at once.
  useEffect(() => { const q = text.trim(); if (q === live.current) return; const t = setTimeout(() => run(q), 300); return () => clearTimeout(t) }, [text])
  const now = q => { setText(q); run(q.trim()) }
  // Words sent from the Web of Trust search ("3 in your Vault"): searched at once.
  const nowRef = useRef(now)
  nowRef.current = now
  useEffect(() => {
    const take = () => { const q = takeVaultSearch(); if (q) nowRef.current(q) }
    take()
    addEventListener(VAULT_FIND, take); return () => removeEventListener(VAULT_FIND, take)
  }, [])
  return { text, setText, now, found, busy }
}

/** What the search asks in the background for the account in use (vault-search-session.js `net`). Your signer is never
 *  asked: private bookmarks are the ones already opened, and are looked for only on the account's own relays. */
const background = ref => ({
  latestBookmarks: () => latestList(ref.current, BOOKMARKS_KIND).then(r => r.event ?? null),
  privateMarks: () => { const s = bookmarksState(); return s.pubkey === ref.current.session.pubkey ? s.privateSet : new Set() },
  onPrivate: onBookmarks,
  marks: async (pub, priv) => {
    const ctx = ref.current
    const [a, b] = await Promise.all([fetchEntries(ctx, pub, uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS])), fetchPrivateEntries(ctx, priv)])
    return new Map([...pub.map((e, i) => [e, a[i]]), ...priv.map((e, i) => [e, b[i]])].filter(([, ev]) => ev))
  },
  notes: ids => pool.querySync(uniq([...ref.current.account.relays.read, ...ref.current.account.relays.write, ...DEFAULT_RELAYS]), { ids }, { maxWait: 6000 }),
  save: ev => { ref.current.vault.feed.event(ev).catch(() => {}) },
})

export function VaultSearch({ ctx, onClose }) {
  const root = useRef(null)
  const { text, setText, now, found, busy } = useVaultSearch(ctx, root)
  const [section, setSection] = useState("all")
  useEffect(() => setSection("all"), [found?.query]) // not when more of the same search lands

  const counts = found ? Object.fromEntries(SECTIONS.map(s => [s.id, found[s.id].length])) : {}
  const total = found ? SECTIONS.reduce((n, s) => n + counts[s.id], 0) : 0
  const sections = sectionsOf(found)
  const shown = section === "all" ? sections.filter(s => counts[s.id]) : SECTIONS.filter(s => s.id === section)

  return (
    <div class="vault-search" ref={root}>
      <SearchBar text={text} setText={setText} onSubmit={now} onClose={onClose} placeholder="Search your Vault" />
      {found && total > 0 && (
        <div class="vault-search-chips" role="tablist" aria-label="Results">
          <Chip on={section === "all"} onClick={() => setSection("all")}>All {total}</Chip>
          {sections.filter(s => counts[s.id]).map(s => <Chip key={s.id} on={section === s.id} onClick={() => setSection(s.id)}>{s.title} {counts[s.id]}</Chip>)}
        </div>
      )}
      {busy && <div class="status-line"><Spinner /> Searching your Vault…</div>}
      {!busy && found?.cut && <div class="status-line">Your Vault has more matches than shown, so older items may be missing. Add a word to narrow it.</div>}
      {!found ? (text.trim().length === 1 ? <p class="empty">Type at least two letters.</p>
          : <Message title="Search your Vault" detail="Your posts, replies, reposts, likes and bookmarks." />)
        : total === 0 && found.loading ? <Loading title="Your posts are still loading" detail="Nothing found so far. Matches show here as they arrive." />
        : total === 0 && found.pending ? <Message title="Nothing found so far" detail="Still looking through your reposts, likes and bookmarks." />
        : total === 0 ? <Message title="Nothing in your Vault matches" detail={`“${found.query}”`} />
        : shown.map(s => {
          const all = found[s.id]
          const list = section === "all" ? all.slice(0, PREVIEW) : all.slice(0, SECTION_CAP)
          return (
            <section key={s.id} class="vault-search-section">
              <div class="section-label vault-search-head"><span>{s.title}</span>{section === "all" && all.length > PREVIEW && <button class="link" onClick={() => setSection(s.id)}>See all {all.length}</button>}</div>
              {list.map(item => <Result key={item.id ?? item.url ?? item} row={`${s.id}:${item.id ?? item.url ?? item}`} kind={s.id} item={item} who={found.accounts > 1 ? found.who[s.id].get(item.id ?? item.url ?? item) : null} />)}
              {section !== "all" && all.length > SECTION_CAP && <p class="muted small">Showing the newest {SECTION_CAP} of {all.length}.</p>}
            </section>
          )
        })}
      {found && total > 0 && (found.loading || found.pending) && <div class="status-line" role="status">{found.loading ? <><Spinner /> Your posts are still loading. More may show up here.</> : "Still looking through your reposts, likes and bookmarks…"}</div>}
    </div>
  )
}

const DID = { reposts: "Reposted by", likes: "Liked by", bookmarks: "Bookmarked by" }
/** A result, under the account it is from when more than one is signed in here. */
export function Result({ kind, item, who, row }) {
  if (!who?.length || (!DID[kind] && who.includes(item?.pubkey))) return <div data-row-id={row}><Row kind={kind} item={item} /></div> // your own post's card names you already
  return (
    <div class="vault-search-result" data-row-id={row}>
      <div class="repost-line vault-search-who">{who.map(pk => <Avatar key={pk} pubkey={pk} size={16} liveTap={false} />)}<span>{DID[kind] ?? "From"} {who.map((pk, i) => <>{i > 0 && ", "}<AuthorName pubkey={pk} /></>)}</span></div>
      <Row kind={kind} item={item} />
    </div>
  )
}

const Message = ({ title, detail }) => <div class="empty"><p><strong>{title}</strong></p><p class="muted small">{detail}</p></div>

const Loading = ({ title, detail }) => <div class="empty" role="status"><p><Spinner /> <strong>{title}</strong></p><p class="muted small">{detail}</p></div>

const Chip = ({ on, onClick, children, role = "tab" }) => <button role={role} aria-selected={role === "tab" ? on : undefined} aria-checked={role === "radio" ? on : undefined} class={`chip ${on ? "on" : ""}`} onClick={onClick}>{children}</button>

/** A hashtag opens that tag's feed, as a #tag in a note does (NoteText). */
export const hashtagHref = tag => `#/feed?tag=${encodeURIComponent(String(tag).toLowerCase())}`

/** One result: a hashtag opens its feed, a link opens (its note a tap away), anything else is the note or article. */
export function Row({ kind, item }) {
  switch (kind) {
    case "hashtags": return <a class="settings-row vault-search-row" href={hashtagHref(item)}><span class="settings-title">#{item}</span></a>
    case "links": return (
      <div class="settings-row vault-search-row">
        {meshHost(item.url) ? <span class="settings-title" title={item.url}>{item.title}</span> // plain text, as in a note
          : <a class="settings-title" href={item.url} target="_blank" rel="noopener noreferrer" title={item.url}>{item.title}</a>}
        <a class="small" href={`#/thread/${item.noteId}`}>Note</a>
      </div>
    )
    default: return item?.kind === ARTICLE_KIND ? <ArticleCard event={item} /> : <NoteCard event={item} />
  }
}
