// Search's results as drawn (moved out of SearchScreen.jsx): the icon pill of result tabs, the Who and When filter
// circle, the per-source chips, and Users / Notes / Hashtags / Links with the outside-your-web fold.
import { useEffect, useRef, useState } from "preact/hooks"
import { NoteCard } from "../components/NoteCard.jsx"
import { OutsideFold } from "../components/OutsideFold.jsx"
import { PersonRow } from "../components/PersonRow.jsx"
import { NO_FILTER, WHO, WHEN } from "../net/search.js"
import { meshHost } from "../net/mesh-host.js"
import { SkeletonList, Spinner } from "../components/Loading.jsx"
import { inYourVault, openVaultSearch } from "../net/vault-search-open.js"

const SEARCHING = "Searching…"
const ANTENNA = "M12 12v9M8.5 8.5a5 5 0 0 1 7 0M5.6 5.6a9 9 0 0 1 12.8 0M12 12h.01"
const DEVICE = "M7 3h10v18H7zM11 18h2"
const ALL_TAB_PEOPLE = 5 // All shows the best few people, so the notes are not a hundred rows down; Users has them all
export const TABS = [ // SearchView's tab symbols: square.grid.2x2, person.2, doc.text, number, link
  { id: "all", label: "All", icon: "M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z" },
  { id: "users", label: "Users", icon: "M9 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7zM2.5 20a6.5 6.5 0 0 1 13 0M16 4.3a3.5 3.5 0 0 1 0 6.4M18 14.2a6.5 6.5 0 0 1 3.5 5.8" },
  { id: "notes", label: "Notes", icon: "M4 4h16v16H4zM8 9h8M8 13h8M8 17h5" },
  { id: "hashtags", label: "Hashtags", icon: "M10 3L8 21M16 3l-2 18M4 8.5h16M3.5 15.5h16" },
  { id: "links", label: "Links", icon: "M10 14a4.5 4.5 0 0 0 6.4 0l3-3a4.5 4.5 0 0 0-6.4-6.4l-1 1M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 0 0 6.4 6.4l1-1" },
]
const FUNNEL = "M4 6h16M7 12h10M10 18h4"
export const GLASS = "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM21 21l-5-5"
export const Icon = ({ d, size = 18 }) => <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={d} /></svg>
const hostOf = url => { try { return new URL(url).hostname } catch { return "" } }

/** The result tabs and the filter circle, as Search's header holds them. */
export function SearchTabs({ tab, setTab, filter, setFilter, caption }) {
  return <>
    <div class="search-tabs" role="tablist" aria-label="Results">
      {TABS.map(t => <button key={t.id} type="button" role="tab" aria-selected={tab === t.id} class={tab === t.id ? "on" : ""} aria-label={t.label} title={t.label} onClick={() => setTab(t.id)}><Icon d={t.icon} /></button>)}
    </div>
    <FilterMenu filter={filter} setFilter={setFilter} caption={caption} />
  </>
}

/** Everything under the field once something is typed. `onProfile(pubkey)` is what a person row does. */
export function SearchResults({ text, found, sources, finished, slow, mine, setFilter, caption, shown, tab, setTab, onProfile }) {
  const count = shown && { users: shown.people.length + shown.bioPeople.length, notes: shown.notes.length, hashtags: shown.hashtags.length, links: shown.links.length }
  // People and notes from outside your web, folded under one line below the results (net/outside-fold.js).
  const outsideShown = shown ? (tab === "all" || tab === "users" ? shown.outsidePeople.length + shown.outsideBioPeople.length : 0) + (tab === "all" || tab === "notes" ? shown.outsideNotes.length : 0) : 0
  const any = count && (Object.values(count).some(Boolean) || shown.outsidePeople.length + shown.outsideBioPeople.length + shown.outsideNotes.length > 0)
  const show = id => (tab === "all" || tab === id) && count[id] > 0
  const filteredOut = found && !found.direct && (found.people.length || found.notes.length)
  const person = pk => <PersonRow key={pk} pubkey={pk} onClick={onProfile && (() => onProfile(pk))} />
  // People whose names match come first; the ones whose bio alone has the words come after the notes (net/search.js).
  const bio = shown?.bioPeople.length > 0 && (tab === "all" || tab === "users") && <>
    <div class="section-label">In their bio</div>
    {(tab === "all" ? shown.bioPeople.slice(0, ALL_TAB_PEOPLE) : shown.bioPeople).map(person)}
    {tab === "all" && shown.bioPeople.length > ALL_TAB_PEOPLE && <button type="button" class="link see-all" onClick={() => setTab("users")}>See all {count.users} users</button>}
  </>
  const waiting = !finished && !slow && !any
  return <>
    {text.trim() && found && !found.direct && caption && <div class="vault-search-head section-label"><span>{caption}</span><button type="button" class="link" onClick={() => setFilter(NO_FILTER)}>Clear filter</button></div>}
    {text.trim() && sources.length > 0 && <SourceStrip sources={sources} />}
    {!any && mine?.count > 0 && <button type="button" class="settings-row search-in-vault" onClick={() => openVaultSearch(text)}>
      <span class="settings-title">{inYourVault(mine)}</span><span class="muted small">See them</span>
    </button>}
    {!finished && slow && !any && <div class="empty" role="status"><p>Nothing found so far</p><p>Slower servers are still answering.</p></div>}
    {waiting && <SkeletonList count={5} rowClass="person-row" label={SEARCHING} />}
    {shown && !any && finished && <div class="empty">
      <p>No results found</p>
      {caption && filteredOut && <button type="button" class="small" onClick={() => setFilter(NO_FILTER)}>Clear filter</button>}
    </div>}
    {shown && any && <>
      {show("users") && shown.people.length > 0 && <>
        <div class="section-label">Users</div>
        {(tab === "all" ? shown.people.slice(0, ALL_TAB_PEOPLE) : shown.people).map(person)}
        {tab === "all" && shown.people.length > ALL_TAB_PEOPLE && <button type="button" class="link see-all" onClick={() => setTab("users")}>See all {count.users} users</button>}
      </>}
      {show("notes") && <>
        <div class="section-label">Notes</div>
        {shown.notes.map(n => <NoteCard key={n.id} event={n} />)}
      </>}
      {bio}
      {show("hashtags") && <>
        <div class="section-label">Hashtags</div>
        <div class="chips">{shown.hashtags.map(t => <a key={t} class="chip" href={`#/feed?tag=${encodeURIComponent(t)}`}>#{t}</a>)}</div>
      </>}
      {show("links") && <>
        <div class="section-label">Links</div>
        {shown.links.map(l => <LinkRow key={l.url} link={l} />)}
      </>}
      <OutsideFold count={outsideShown} resetKey={`${text.trim()}|${tab}`}>
        {(tab === "all" || tab === "users") && shown.outsidePeople.map(person)}
        {(tab === "all" || tab === "notes") && shown.outsideNotes.map(n => <NoteCard key={n.id} event={n} />)}
        {(tab === "all" || tab === "users") && shown.outsideBioPeople.map(person)}
      </OutsideFold>
      {tab !== "all" && !count[tab] && !outsideShown && <div class="empty">
        <p>No {TABS.find(t => t.id === tab).label.toLowerCase()} matched “{text.trim()}”</p>
        <p>Other tabs have results.</p>
      </div>}
    </>}
  </>
}

/** A link found in a note. A .fips one is plain text: a click would send its name to DNS (net/mesh-host.js). */
export function LinkRow({ link: l }) {
  if (meshHost(l.url)) return <div class="person-row"><span class="person-names"><span class="author-name">{l.title}</span></span></div>
  return <a class="person-row" href={l.url} target="_blank" rel="noopener noreferrer">
    <span class="person-names"><span class="author-name">{l.title}</span><span class="person-sub">{hostOf(l.url)}</span></span>
  </a>
}

/** One chip per source, as the iPhone's globalSourceStrip: searching / N so far / N found / no answer: why. */
function SourceStrip({ sources }) {
  return (
    <div class="src-strip" role="status" aria-label="Where the results come from">
      {sources.map(s => {
        const text = s.state === "searching" ? (s.count ? `${s.count} so far` : "searching") : s.state === "found" ? `${s.count} found` : `no answer: ${s.reason || "no answer"}`
        return (
          <span key={s.id} class={`src-chip ${s.state}${s.state === "found" && s.count ? " hit" : ""}`} title={`${s.label}: ${text}`}>
            {s.state === "searching" ? <Spinner /> : <Icon d={s.id === "haven" ? DEVICE : ANTENNA} size={12} />}
            <b>{s.label}</b><span>{text}</span>
          </span>
        )
      })}
    </div>
  )
}

/** The top-right filter circle: Who and When in one list that stays open while both are set (SearchFilterMenu).
 *  A filled accent funnel while anything is on; the caption under the field says what. */
function FilterMenu({ filter, setFilter, caption }) {
  const [open, setOpen] = useState(false)
  const ref = useRef()
  useEffect(() => {
    if (!open) return
    const away = e => { if (!ref.current?.contains(e.target)) setOpen(false) }
    const key = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", key)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", key) }
  }, [open])
  return (
    <div class="vault-menu right" ref={ref}>
      <button type="button" class={`vault-pill-btn search-filter-btn ${caption ? "on" : ""}`} aria-haspopup="true" aria-expanded={open} aria-label="Filter" title={caption || "Filter"} onClick={() => setOpen(!open)}><Icon d={FUNNEL} /></button>
      {open && <div class="vault-menu-list search-filter-list">
        <div class="section-label">Who</div>
        <div class="vault-search-chips" role="group" aria-label="Who">
          {WHO.map(w => <button key={w.id} type="button" class={filter.who === w.id ? "chip on" : "chip"} aria-pressed={filter.who === w.id} onClick={() => setFilter(f => ({ ...f, who: w.id }))}>{w.label}</button>)}
        </div>
        <div class="section-label">When</div>
        <div class="vault-search-chips" role="group" aria-label="When">
          {WHEN.map(w => <button key={w.id} type="button" class={filter.when === w.id ? "chip on" : "chip"} aria-pressed={filter.when === w.id} onClick={() => setFilter(f => ({ ...f, when: w.id }))}>{w.label}</button>)}
        </div>
        {caption && <button type="button" class="small" onClick={() => setFilter(NO_FILTER)}>Clear filter</button>}
      </div>}
    </div>
  )
}
