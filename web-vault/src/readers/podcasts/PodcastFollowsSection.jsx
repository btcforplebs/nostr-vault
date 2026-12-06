// The Podcasts page's discovery shelves, Music-style (NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2; iPhone
// PodcastFollowsSection, Android PodcastFollowsSection.kt): "Shared by your follows" (square covers, ring web),
// "Boosted by people you follow" (PodcastBoostedSection.jsx),
// "Podcasters to follow" (round faces, PodcastPeople.jsx) and "New shows to try" (square covers, ring circle). Shows
// your follows and Hop 2 list or publish on Nostr (B5). A feed this browser can't load is left off the shelves.
// Mentioned is gone (Logen 2026-12-01). Search comes from the page.
import { useEffect, useState } from "preact/hooks"
import { fetchProfiles, getProfile, onProfiles } from "../../net/profiles.js"
import { Waiting } from "../../components/Loading.jsx"
import { Row } from "../MusicScreen.jsx"
import { PodcastBoostedSection } from "./PodcastBoostedSection.jsx"
import { PodcastPeople } from "./PodcastPeople.jsx"
import { ShowRow } from "./PodcastRows.jsx"
import { hostLabel, peopleLine } from "./podcast-episode-ref.js"
import { podcastPeople } from "./podcast-people.js"
import { playableEpisodes } from "./podcast-feed.js"
import { loadShow, onShows, showState } from "./podcast-feed-loader.js"
import { CAPS, byRing, loadable, matchesQuery, mergeRanked } from "./podcasts-page-model.js"

/** One discovered show or feed as the page draws it. */
function discoveredRow(r, nameOf) {
  if (r.url) {
    const held = showState({ type: "feed", url: r.url })
    const newest = held?.feed ? playableEpisodes(held.feed)[0]?.published ?? null : null
    return { key: `url:${r.url}`, people: r.people, ref: { type: "feed", url: r.url }, title: held?.feed?.title || hostLabel(r.url),
      author: held?.feed?.author ?? "", host: hostLabel(r.url), art: held?.feed?.imageUrl, failed: held?.state === "failed", newest,
      verb: r.sources?.has("favorites") ? "Listed" : "Linked", signer: null, hosts: [] }
  }
  return { key: `p:${r.pubkey}`, people: r.people, ref: { type: "nostr", pubkey: r.pubkey }, title: r.title ?? (nameOf(r.pubkey) || "Podcast on Nostr"),
    author: nameOf(r.pubkey), host: "", art: r.imageUrl, nostr: true, newest: r.episodes?.[0]?.published ?? null, verb: "Shared",
    signer: r.pubkey, hosts: r.hosts ?? [] }
}

export function PodcastDiscoverySections({ ctx, discovery, query, onOpenShow, onOpenEpisode = () => {}, myFeeds = [] }) {
  const { result, boosted = [], loading, gate } = discovery
  const [, setTick] = useState(0)
  const [open, setOpen] = useState({})
  const toggle = id => setOpen(o => ({ ...o, [id]: !o[id] }))
  const nameOf = pk => getProfile(pk)?.name ?? ""
  const searching = !!query.trim()

  const rows = result ? mergeRanked(result.shows, result.feeds).map(r => discoveredRow(r, nameOf)) : []
  const hit = rows.filter(r => matchesQuery(query, [r.title, r.author, r.host]))
  const ring = byRing(loadable(hit))
  const people = podcastPeople(hit.map(r => ({ sharers: r.people.pubkeys, signer: r.signer, hosts: r.hosts })),
    { me: ctx?.session?.pubkey, follows: ctx?.account?.follows ?? [], blocked: [...(gate?.blocked ?? [])] })
  const cut = (id, list) => (open[id] || searching ? list : list.slice(0, CAPS.shelf))
  const follows = cut("follows", ring.follows), hop2 = cut("hop2", ring.hop2)

  // Names for each row's first person, Nostr shows with no title of their own, and the people shelf.
  const named = result ? [...new Set(rows.flatMap(r => r.people.pubkeys.slice(0, 1)).concat(result.shows.map(s => s.pubkey), people.map(p => p.pubkey), boosted.flatMap(b => b.boosters.slice(0, 1))))] : []
  useEffect(() => {
    if (named.length) fetchProfiles(ctx?.vault, named, ctx?.account?.relays?.read ?? [], { save: false }).catch(() => {})
    return onProfiles(() => setTick(t => t + 1))
  }, [named.join(",")])
  useEffect(() => onShows(() => setTick(t => t + 1)), [])
  // Titles and art for the RSS covers on screen. One that fails drops off its shelf, and the next one moves up and loads.
  const onScreen = [...follows, ...hop2].filter(r => r.ref.type === "feed").map(r => r.ref.url)
  useEffect(() => { for (const url of onScreen) loadShow({ type: "feed", url }) }, [onScreen.join(",")])

  if (!result) return loading ? <Waiting>Looking for shows…</Waiting> : null
  const boostedShelf = <PodcastBoostedSection boosted={boosted} shows={result.shows} query={query} nameOf={nameOf} onOpenShow={onOpenShow}
    onOpenEpisode={onOpenEpisode} knownFeeds={[...myFeeds, ...result.feeds.map(f => f.url)]} />
  if (!ring.follows.length && !ring.hop2.length && !people.length) {
    if (boosted.length) return boostedShelf
    return <p class="muted small podcast-note">{searching ? "No shows people share match." : "Shows the people you follow share appear here."}</p>
  }
  const shelf = (id, title, all, shown) => all.length > 0 && (
    <section class="podcast-section" aria-label={title}>
      <h3 class="music-head music-head-row">{title}
        {all.length > CAPS.shelf && !searching && (
          <button type="button" class="link small" aria-expanded={!!open[id]} onClick={() => toggle(id)}>{open[id] ? "Show less" : `Show all ${all.length}`}</button>
        )}
      </h3>
      {open[id] ? <ol class="music-tracks">{shown.map(r => (
        <ShowRow key={r.key} title={r.title} art={r.art} badge={r.nostr ? "Nostr" : null} onOpen={() => onOpenShow(r.ref)} subtitle={peopleLine(r.people, r.verb, nameOf)} />
      ))}</ol>
        : <Row items={shown.map(r => ({ key: r.key, art: r.art, title: r.title, sub: peopleLine(r.people, r.verb, nameOf), open: () => onOpenShow(r.ref) }))} />}
    </section>
  )
  return <>
    {shelf("follows", "Shared by your follows", ring.follows, follows)}
    {boostedShelf}
    <PodcastPeople people={people} nameOf={nameOf} />
    {shelf("hop2", "New shows to try", ring.hop2, hop2)}
  </>
}
