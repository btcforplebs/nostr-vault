// Your subscriptions as the Podcasts page draws them (Podcasts page plan 2026-12-01): each show's ref, title, art and
// newest episodes, from the kind 10054 store and the feed loader (titles and art held for half an hour, one fetch per
// feed). Your shows and New episodes both read this, so the feeds are asked once.
import { useEffect, useState } from "preact/hooks"
import { hostLabel, episodeFromFeed, episodeFromNostr } from "./podcast-episode-ref.js"
import { playableEpisodes } from "./podcast-feed.js"
import { loadShow, onShows, showState } from "./podcast-feed-loader.js"
import { loadSubscriptions, onSubscriptions, subscriptionsState } from "./podcast-subscription-store.js"
import { allSubs, subKey } from "./podcast-subscriptions.js"

/** -> { s (store state), rows: [{ key, ref, nostr, title, author, host, art, failed, episodes: [episode ref] }] } */
export function usePodcastSubscriptions(ctx) {
  const [s, setS] = useState(subscriptionsState)
  const [, setTick] = useState(0)
  useEffect(() => { loadSubscriptions(ctx); return onSubscriptions(setS) }, [ctx?.session?.pubkey])
  useEffect(() => onShows(() => setTick(t => t + 1)), [])
  const subs = allSubs(s.list)
  useEffect(() => { for (const sub of subs) loadShow(refOf(sub), { relays: ctx?.account?.relays?.read ?? [] }) }, [subs.map(subKey).join(",")])
  return { s, rows: subs.map(subscribedRow) }
}

const refOf = sub => (sub.type === "feed" ? { type: "feed", url: sub.url } : { type: "nostr", pubkey: sub.pubkey })

export function subscribedRow(sub) {
  const ref = refOf(sub)
  const held = showState(ref)
  const feed = held?.feed, show = held?.show
  return {
    key: subKey(sub), ref, nostr: sub.type === "show",
    title: feed?.title || show?.title || (sub.type === "feed" ? hostLabel(sub.url) : "Podcast on Nostr"),
    author: feed?.author ?? null, host: sub.type === "feed" ? hostLabel(sub.url) : "",
    art: feed?.imageUrl ?? show?.imageUrl ?? null, failed: held?.state === "failed",
    episodes: feed ? playableEpisodes(feed).slice(0, 10).map(e => episodeFromFeed(e, feed, sub.url)).filter(Boolean)
      : show ? show.episodes.slice(0, 10).map(e => episodeFromNostr(e, show)).filter(Boolean) : [],
  }
}
