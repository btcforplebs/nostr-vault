// A boost note's episode or track as a small Play row: "Play · Sense Of Awe - Haleen" (iPhone BoostPlayCard.swift,
// Android BoostPlayCard.kt). A tap plays it and opens its show in Audio › Podcasts; tapped again while it plays, it
// pauses. Until its episode is found (boost-lookup.js), or when it can't be, `fallback` shows: the link's card.
import { useEffect, useState } from "preact/hooks"
import { actionContext } from "../../net/actions.js"
import { cachedPreview, loadPreview } from "../../components/link-preview.js"
import { mayFetchPreview } from "../../components/LinkCard.jsx"
import { clean } from "../../net/clean-mode.js"
import { revealEpisode } from "../audio-tabs.js"
import { current, onPlayer, playList, playerState, toggle } from "../player.js"
import { findEpisode, readEpisode } from "./boost-lookup.js"
import { episodeItem } from "./podcast-episode-ref.js"
import { onShows } from "./podcast-feed-loader.js"
import { loadSubscriptions, onSubscriptions, subscriptionsState } from "./podcast-subscription-store.js"
import { foundPodcasts } from "./usePodcastDiscovery.js"

if (import.meta.env) import("../../styles/boost-play.css")

let asked = null // whose subscriptions were read for a boost: once a page load

/** `load` false (a stranger's note in the Vault lists): nothing is asked of the page or its picture. */
export function BoostPlayCard({ boost, url = null, load = true, fallback = null }) {
  const [, setTick] = useState(0)
  const [s, setS] = useState(playerState)
  const [busy, setBusy] = useState(false)
  useEffect(() => {
    let live = true
    const again = () => live && setTick(t => t + 1)
    const offs = [onShows(again), onSubscriptions(again), onPlayer(setS)]
    const ctx = actionContext()
    if (boost.showGuid && ctx && asked !== ctx.session?.pubkey) { asked = ctx.session?.pubkey; loadSubscriptions(ctx) }
    if (boost.pageUrl && mayFetchPreview(boost.pageUrl, load)) loadPreview(boost.pageUrl).then(again)
    return () => { live = false; for (const off of offs) off() }
  }, [boost.showGuid, boost.pageUrl, load])

  const known = () => {
    const subs = subscriptionsState()
    return { subs: subs.pubkey && subs.pubkey === actionContext()?.session?.pubkey ? subs.list : null, found: foundPodcasts(), page: load && boost.pageUrl ? cachedPreview(boost.pageUrl) : null }
  }
  const at = findEpisode(boost, known())
  if (!at) return fallback
  const item = at.episode && episodeItem(at.episode), on = !!item && current(s)?.id === item.id, playing = on && s.playing
  const title = clean(boost.label ?? at.episode?.title ?? "Boosted episode")
  const sub = [at.episode?.showTitle ?? boost.showTitle, at.place].filter(Boolean).map(clean).join(" · ")
  const web = url ?? boost.pageUrl
  const tap = async e => {
    e.stopPropagation()
    if (busy) return
    if (on) return toggle()
    setBusy(true)
    try {
      const episode = await readEpisode(boost, at, known())
      if (!episode) return // its feed couldn't be read, or doesn't have it: the row gives way to the link
      playList([episodeItem(episode)], 0)
      revealEpisode(episode)
    } finally { setBusy(false) }
  }
  return (
    <div class="boost-play">
      <button type="button" class="boost-play-main" onClick={tap} aria-busy={busy || undefined} aria-label={`${playing ? "Pause" : "Play"} ${title}, ${sub}`}>
        <span class="boost-play-art">
          {load && at.art && <img src={at.art} alt="" loading="lazy" referrerpolicy="no-referrer" onError={e => { e.currentTarget.hidden = true }} />}
          <svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor" aria-hidden="true"><path d={playing ? "M6 4h4v16H6zM14 4h4v16h-4z" : "M7 4v16l13-8z"} /></svg>
        </span>
        <span class="boost-play-text">
          <span class="boost-play-title"><b>{playing ? "Pause" : "Play"}</b> · {title}</span>
          <span class="boost-play-sub">{busy ? "Loading…" : sub}</span>
        </span>
      </button>
      {web && <a class="boost-play-web" href={web} target="_blank" rel="noopener noreferrer" onClick={e => e.stopPropagation()} title="Open web page" aria-label="Open web page">
        <svg viewBox="0 0 24 24" width="14" height="14" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M7 17 17 7M8 7h9v9" /></svg>
      </a>}
    </div>
  )
}
