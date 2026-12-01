// "Your shows" (NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2, last on the page like Music's Your artists; iPhone
// PodcastMyShowsSection, Android PodcastMyShowsSection.kt): your subscriptions as one row of covers, with "+ Add" (an
// RSS link) last. A show that can't load here stays and says so: it's yours, and its page is where you unsubscribe.
import { Waiting } from "../../components/Loading.jsx"
import { Cover } from "./PodcastRows.jsx"

export function PodcastMyShows({ s, rows, searching, readOnly, onOpenShow, onAdd }) {
  if (!s.at && !rows.length) return <><h3 class="music-head">Your shows</h3><Waiting>Reading your shows…</Waiting></>
  return <>
    <h3 class="music-head">Your shows</h3>
    {s.unreadable && <p class="muted small podcast-note">Some of your shows are private and can't be opened with this sign-in.</p>}
    <div class="music-row podcast-strip">
      {rows.map(r => (
        <button key={r.key} type="button" class="music-tile" onClick={() => onOpenShow(r.ref)} title={r.title}>
          <Cover src={r.art} />
          <span class="music-tile-title">{r.title}</span>
          <span class="muted small">{r.failed ? "Can't load on the web" : r.nostr ? "Nostr" : r.author || r.host}</span>
        </button>
      ))}
      {!readOnly && (
        <button type="button" class="music-tile podcast-add-tile" onClick={onAdd} aria-label="Add a show by its RSS link">
          <span class="music-art podcast-add-art" aria-hidden="true">+</span>
          <span class="music-tile-title">Add</span>
          <span class="muted small">RSS link</span>
        </button>
      )}
    </div>
    {!rows.length && <p class="muted small podcast-note">{searching ? "No matches." : readOnly ? "Shows you subscribe to in the app appear here." : "Subscribe from any show's page."}</p>}
  </>
}
