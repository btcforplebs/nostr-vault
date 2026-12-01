// "Subscribed" (Audio plan B6; iPhone PodcastSubscribedSection, Android PodcastSubscribedSection.kt): the shows in
// your kind 10054 and the "Share my shows" switch, off by default (Logen 2026-12-01, call C).
import { useEffect, useState } from "preact/hooks"
import { Waiting } from "../../components/Loading.jsx"
import { ShowRow } from "./PodcastRows.jsx"
import { hostLabel } from "./podcast-episode-ref.js"
import { loadShow, onShows, showState } from "./podcast-feed-loader.js"
import { canEditSubscriptions, loadSubscriptions, onSubscriptions, setShared, subscriptionsState } from "./podcast-subscription-store.js"
import { allSubs, subKey } from "./podcast-subscriptions.js"

export function PodcastSubscribedSection({ ctx, onOpenShow, onAdd }) {
  const [s, setS] = useState(subscriptionsState)
  const [, setTick] = useState(0)
  const [error, setError] = useState("")
  useEffect(() => { loadSubscriptions(ctx); return onSubscriptions(setS) }, [ctx?.session?.pubkey])
  useEffect(() => onShows(() => setTick(t => t + 1)), [])
  const subs = allSubs(s.list)
  // Titles and art for the RSS shows (held for half an hour, one fetch per feed).
  useEffect(() => { for (const sub of subs) if (sub.type === "feed") loadShow({ type: "feed", url: sub.url }) }, [subs.map(subKey).join(",")])
  const readOnly = !!ctx?.signer?.readOnly
  const flip = async on => {
    setError("")
    try { await setShared(ctx, on) } catch (e) { setError(String(e?.message ?? e)) }
  }
  return <>
    <div class="podcast-share">
      <label class="podcast-share-row">
        <span>Share my shows</span>
        <input type="checkbox" role="switch" checked={s.shared} disabled={readOnly || s.saving || !canEditSubscriptions(ctx, s)} onChange={e => flip(e.currentTarget.checked)} />
      </label>
      <p class="muted small">{s.shared ? "Anyone can see the shows you subscribe to, and your followers' apps can suggest them."
        : "Your shows are encrypted to your key. Only your sign-ins can read them."}</p>
      {s.unreadable && <p class="muted small">Some of your shows are private and can't be opened with this sign-in.</p>}
      {error && <p class="status-line small">{error}</p>}
    </div>
    {!s.at && !subs.length ? <Waiting>Reading your shows…</Waiting>
      : !subs.length ? (
        <p class="empty"><strong>No subscriptions yet</strong><br />{readOnly ? "Shows you subscribe to in the app appear here." : "Subscribe from a show's page, or add a show by its RSS link."}
          {!readOnly && <><br /><button type="button" class="link" onClick={onAdd}>Add RSS link</button></>}</p>
      ) : (
        <ol class="music-tracks">{subs.map(sub => {
          const ref = sub.type === "feed" ? { type: "feed", url: sub.url } : { type: "nostr", pubkey: sub.pubkey }
          const held = showState(ref)
          const title = held?.feed?.title ?? held?.show?.title ?? (sub.type === "feed" ? hostLabel(sub.url) : "Podcast on Nostr")
          const art = held?.feed?.imageUrl ?? held?.show?.imageUrl
          const subtitle = held?.state === "failed" ? "Can't load on the web" : held?.show ? `${held.show.episodes.length} episodes` : sub.type === "feed" ? hostLabel(sub.url) : "Nostr show"
          return <ShowRow key={subKey(sub)} title={title} subtitle={subtitle} art={art} badge={sub.type === "show" ? "Nostr" : null} onOpen={() => onOpenShow(ref)} />
        })}</ol>
      )}
  </>
}
