// The Vault's search (iPhone VaultSearchBar + VaultSearchResults): a field over the Vault's list that searches only your
// own things (Logen 12-02): All / Posts / Replies / Articles / Media / Reposts / Likes / Bookmarks / Hashtags / Links. "All" shows a few of each
// with "See all"; a hashtag opens its feed; a link opens, and its note is a tap away.
import { useEffect, useRef, useState } from "preact/hooks"
import { NoteCard } from "../components/NoteCard.jsx"
import { ArticleCard } from "../components/ArticleCard.jsx"
import { useBlocks } from "../components/useBlocks.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { ARTICLE_KIND, SECTIONS, searchVault, terms } from "../net/vault-search.js"
import { VAULT_FIND, takeVaultSearch } from "../net/vault-search-open.js"
import { loadMine } from "../net/vault-mine.js"
import { loadBookmarks } from "../net/bookmarks.js"
import { entries as bookmarkEntries } from "../net/bookmark-entries.js"
import { fetchEntries, fetchPrivateEntries } from "../net/bookmark-notes.js"
import { Spinner } from "../components/Loading.jsx"
import { SearchBar } from "../components/SearchBar.jsx"

/** Rows per section under "All", and rows in one section: the relay walk keeps every match, and the cap keeps a
 *  common word from building thousands of rows (VaultSearchResults.preview / sectionCap). */
export const PREVIEW = 5
export const SECTION_CAP = 200

/** The Vault search's data (shared with the Reader, reader-vault.js): what is typed, what was found, busy. Typing waits
 *  300 ms; `now` (Return) searches at once, and the pause after it doesn't walk the stores a second time. Your reposts,
 *  likes and bookmarks are read once per account (vault-mine.js) and matched per query. */
export function useVaultSearch(ctx) {
  const { vault, account, session } = ctx
  const [text, setText] = useState("")
  const [found, setFound] = useState(null) // { query, ...results }
  const [busy, setBusy] = useState(false)
  const { blocked } = useBlocks(ctx)
  const live = useRef("")
  const mine = useRef(null) // { pubkey, loaded: Promise }
  const stores = [vault.outbox, vault.inbox, vault.feed]
  const mineFor = me => {
    if (mine.current?.pubkey !== me) mine.current = { pubkey: me, loaded: loadMine(stores, me, { bookmarked: () => bookmarkedNotes(ctx) }).catch(() => null) }
    return mine.current.loaded
  }

  const run = async q => {
    live.current = q
    if (!terms(q)) { setFound(null); setBusy(false); return }
    setBusy(true)
    const me = session.pubkey
    const r = await searchVault(stores, q, { me, blocked, mine: await mineFor(me) }).catch(() => null)
    if (live.current !== q) return // the field has moved on
    setFound(r && { query: q, ...r }); setBusy(false)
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

/** Your bookmark list's notes, public and private, as Vault › Bookmarks reads them (the private ones only from the
 *  vault and the account's own relays). */
async function bookmarkedNotes(ctx) {
  const s = await loadBookmarks(ctx)
  const pub = [...new Set(bookmarkEntries(s.event?.tags ?? []))]
  const priv = [...s.privateSet].filter(e => !pub.includes(e))
  const [a, b] = await Promise.all([fetchEntries(ctx, pub, uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS])), fetchPrivateEntries(ctx, priv)])
  return [...a, ...b]
}

export function VaultSearch({ ctx, onClose }) {
  const { text, setText, now, found, busy } = useVaultSearch(ctx)
  const [section, setSection] = useState("all")
  useEffect(() => setSection("all"), [found])

  const counts = found ? Object.fromEntries(SECTIONS.map(s => [s.id, found[s.id].length])) : {}
  const total = found ? SECTIONS.reduce((n, s) => n + counts[s.id], 0) : 0
  const shown = section === "all" ? SECTIONS.filter(s => counts[s.id]) : SECTIONS.filter(s => s.id === section)

  return (
    <div class="vault-search">
      <SearchBar text={text} setText={setText} onSubmit={now} onClose={onClose} placeholder="Search your Vault" />
      {found && total > 0 && (
        <div class="vault-search-chips" role="tablist" aria-label="Results">
          <Chip on={section === "all"} onClick={() => setSection("all")}>All {total}</Chip>
          {SECTIONS.filter(s => counts[s.id]).map(s => <Chip key={s.id} on={section === s.id} onClick={() => setSection(s.id)}>{s.title} {counts[s.id]}</Chip>)}
        </div>
      )}
      {busy && <div class="status-line"><Spinner /> Searching your Vault…</div>}
      {!busy && found?.cut && <div class="status-line">Your Vault has more matches than shown, so older items may be missing. Add a word to narrow it.</div>}
      {!found ? (text.trim().length === 1 ? <p class="empty">Type at least two letters.</p>
          : <Message title="Search your Vault" detail="Your posts, replies, reposts, likes and bookmarks." />)
        : total === 0 ? <Message title="Nothing in your Vault matches" detail={`“${found.query}”`} />
        : shown.map(s => {
          const all = found[s.id]
          const list = section === "all" ? all.slice(0, PREVIEW) : all.slice(0, SECTION_CAP)
          return (
            <section key={s.id} class="vault-search-section">
              <div class="section-label vault-search-head"><span>{s.title}</span>{section === "all" && all.length > PREVIEW && <button class="link" onClick={() => setSection(s.id)}>See all {all.length}</button>}</div>
              {list.map(item => <Row key={item.id ?? item.url ?? item} kind={s.id} item={item} />)}
              {section !== "all" && all.length > SECTION_CAP && <p class="muted small">Showing the newest {SECTION_CAP} of {all.length}.</p>}
            </section>
          )
        })}
    </div>
  )
}

const Message = ({ title, detail }) => <div class="empty"><p><strong>{title}</strong></p><p class="muted small">{detail}</p></div>

const Chip = ({ on, onClick, children, role = "tab" }) => <button role={role} aria-selected={role === "tab" ? on : undefined} aria-checked={role === "radio" ? on : undefined} class={`chip ${on ? "on" : ""}`} onClick={onClick}>{children}</button>

/** A hashtag opens that tag's feed, as a #tag in a note does (NoteText). */
export const hashtagHref = tag => `#/feed?tag=${encodeURIComponent(String(tag).toLowerCase())}`

/** One result: a hashtag opens its feed, a link opens (its note a tap away), anything else is the note or article. */
export function Row({ kind, item }) {
  switch (kind) {
    case "hashtags": return <a class="settings-row vault-search-row" href={hashtagHref(item)}><span class="settings-title">#{item}</span></a>
    case "links": return (
      <div class="settings-row vault-search-row">
        <a class="settings-title" href={item.url} target="_blank" rel="noopener noreferrer" title={item.url}>{item.title}</a>
        <a class="small" href={`#/thread/${item.noteId}`}>Note</a>
      </div>
    )
    default: return item?.kind === ARTICLE_KIND ? <ArticleCard event={item} /> : <NoteCard event={item} />
  }
}
