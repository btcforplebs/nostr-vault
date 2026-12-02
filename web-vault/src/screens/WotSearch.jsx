// The Web of Trust page's search: the full global search (net/search.js: this browser's Haven and every search relay
// at once, Users / Notes / Hashtags / Links, Who and When, the outside-your-web fold), with your web's own names
// found as you type. Picking a person turns the globe to them and opens their card; a note opens its thread, a tag its
// feed. Before anything is typed it shows Recent searches and Trending tags (Logen 12-02: For you and Active are gone).
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { filterCaption, clearRecent, trendingTags } from "../net/search.js"
import { localMatches } from "../net/wot-local-matches.js"
import { ownPubkeys } from "../session.js"
import { useSearch } from "./useSearch.js"
import { SearchTabs, SearchResults } from "./SearchResults.jsx"
import { WotIcon } from "./WotTopBar.jsx"
if (import.meta.env) import("../styles/search-for-you.css")

const FEED_SAMPLE = 300 // the newest notes on hand that Trending is counted from (SearchStart's sample)
const storage = () => globalThis.localStorage

export function WotSearch({ ctx, web, me, onPick, onClose, profilesIn = 0 }) {
  const field = useRef(null)
  useEffect(() => { field.current?.focus() }, [])
  // Built once per web: two 150k lists folded each render was ~10x the cost (Tron, #2689 read).
  const everyone = useMemo(() => [...new Set([me, ...ownPubkeys(), ...(web?.follows ?? []), ...(web?.extended ?? []), ...(web?.further ?? [])])], [web, me])
  const localFor = useMemo(() => text => localMatches(everyone, text), [everyone, profilesIn])
  const search = useSearch(ctx, { localFor })
  const { text, setText, filter, setFilter, recent, setRecent, submit: go, clear: wipe } = search
  const [tab, setTab] = useState("all")
  useEffect(() => { if (!text.trim()) setTab("all") }, [text])
  const caption = filterCaption(filter)
  const submit = e => { e.preventDefault(); go(onPick) }
  const clear = () => { wipe(); setTab("all"); field.current?.focus() }
  return (
    <div class="wot-search search">
      <form class="wot-search-row" onSubmit={submit}>
        <label class="wot-search-field">
          <WotIcon name="search" size={16} />
          <input ref={field} type="search" value={text} onInput={e => setText(e.currentTarget.value)} placeholder="Search people, notes, hashtags..."
            aria-label="Search people, notes, hashtags and links, or paste an npub" enterkeyhint="search" autocapitalize="off" autocorrect="off" spellcheck={false}
            onKeyDown={e => { if (e.key === "Escape") { e.preventDefault(); text ? clear() : onClose() } }} />
          {text && <button type="button" class="wot-search-clear" aria-label="Clear" onClick={clear}><WotIcon name="clear" size={14} /></button>}
        </label>
      </form>
      {text.trim() && <div class="wot-search-tabs"><SearchTabs tab={tab} setTab={setTab} filter={filter} setFilter={setFilter} caption={caption} /></div>}
      <div class="wot-results">
        {!text.trim()
          ? <WotSearchStart ctx={ctx} recent={recent} onPick={setText} onClearRecent={() => setRecent(clearRecent(storage()))} />
          : <SearchResults {...search} caption={caption} tab={tab} setTab={setTab} onProfile={onPick} />}
      </div>
    </div>
  )
}

/** The newest feed notes' tags, as Search's Trending counts them. */
function useTrending(ctx) {
  const [tags, setTags] = useState([])
  useEffect(() => {
    let live = true
    ctx.vault.feed.query({ kinds: [1], limit: FEED_SAMPLE }).then(evs => live && setTags(trendingTags(evs))).catch(() => {})
    return () => { live = false }
  }, [])
  return tags
}

/** Before anything is typed: Recent searches (with Clear) and Trending tags; a hint when there is neither. */
export function WotSearchStart({ ctx, recent, onPick, onClearRecent }) {
  const trending = useTrending(ctx)
  if (!recent.length && !trending.length) return <p class="wot-results-note">Find people, notes, hashtags and links, or paste an npub or note ID.</p>
  return <>
    {recent.length > 0 && <>
      <div class="vault-search-head section-label"><span>Recent</span><button type="button" class="link" onClick={onClearRecent}>Clear</button></div>
      <div class="chips">{recent.map(q => <button key={q} type="button" class="chip recent" onClick={() => onPick(q)}><svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M3 12a9 9 0 1 0 3-6.7L3 8M3 3v5h5M12 7v5l3 2" /></svg>{q}</button>)}</div>
    </>}
    {trending.length > 0 && <>
      <div class="section-label">Trending</div>
      <div class="chips">{trending.map(t => <button key={t} type="button" class="chip topic" onClick={() => onPick(`#${t}`)}>#{t}</button>)}</div>
    </>}
  </>
}
