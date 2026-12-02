// Search, as the iPhone's Search tab (Views/Search): an icon pill of result tabs and a filter circle (Who and When,
// SearchFilterMenu) over the field. Results come as you type (300 ms after the last key, 2
// characters or more) in Users / Notes / Hashtags / Links, narrowed by Who and When without asking again, ranked you ->
// people you follow -> your web of trust -> everyone. Before anything is typed it shows Recent, For you, Trending and
// Active (SearchStart.jsx). A pasted npub / nprofile / hex pubkey shows that one profile (Return opens it); a note1 /
// nevent opens the note; "#tag" + Return opens the tag's feed. People and notes come from this browser's Haven and
// every search relay at once, each with a chip saying how it went, as the iPhone's Global search (net/search.js).
import { useEffect, useState } from "preact/hooks"
import { SearchStart } from "./SearchStart.jsx"
import { filterCaption, clearRecent } from "../net/search.js"
import { useSearch } from "./useSearch.js"
import { SearchTabs, SearchResults, Icon, GLASS } from "./SearchResults.jsx"

const storage = () => globalThis.localStorage

export function SearchScreen({ ctx, onProfile }) {
  const search = useSearch(ctx)
  const { text, setText, filter, setFilter, recent, setRecent, submit: go, clear: wipe, blocked } = search
  const [tab, setTab] = useState("all")
  useEffect(() => { if (!text.trim()) setTab("all") }, [text])
  const submit = e => { e.preventDefault(); go(onProfile) }
  const clear = () => { wipe(); setTab("all") }
  const caption = filterCaption(filter)
  return (
    <main class="screen search">
      <header class="screen-head search-head">
        <SearchTabs tab={tab} setTab={setTab} filter={filter} setFilter={setFilter} caption={caption} />
      </header>
      <form class="search-form" onSubmit={submit}>
        <label class="search-field">
          <Icon d={GLASS} />
          <input type="search" aria-label="Users, notes, hashtags and links, or paste an npub" value={text} onInput={e => setText(e.currentTarget.value)} onKeyDown={e => e.key === "Escape" && text && (e.preventDefault(), clear())}
            placeholder="Search users, notes, hashtags..." enterkeyhint="search" autocapitalize="off" autocorrect="off" spellcheck={false} />
        </label>
      </form>
      {!text.trim() && <SearchStart ctx={ctx} recent={recent} blocked={blocked} onPick={setText} onProfile={onProfile} onClearRecent={() => setRecent(clearRecent(storage()))} />}
      <SearchResults {...search} caption={caption} tab={tab} setTab={setTab} onProfile={onProfile} />
    </main>
  )
}
