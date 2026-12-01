// "From your follows", "Hop 2" and "Mentioned" (Audio plan B6, split by ring by the Podcasts page plan 2026-12-01;
// iPhone PodcastFollowsSection, Android PodcastFollowsSection.kt): shows your follows and Hop 2 list, publish and talk
// about on Nostr (B5). Nostr shows and listed or linked RSS feeds open their page; a "mentioned" episode with no audio on
// Nostr links out to its page. Search and the Show / Sort choices come from the page.
import { useEffect, useState } from "preact/hooks"
import { fetchProfiles, getProfile, onProfiles } from "../../net/profiles.js"
import { Waiting } from "../../components/Loading.jsx"
import { ShowRow } from "./PodcastRows.jsx"
import { ShowAll } from "./ShowAll.jsx"
import { hostLabel, peopleLine } from "./podcast-episode-ref.js"
import { playableEpisodes } from "./podcast-feed.js"
import { loadShow, onShows, showState } from "./podcast-feed-loader.js"
import { CAPS, byRing, capped, matchesQuery, mergeRanked, sortRows } from "./podcasts-page-model.js"
import { usePodcastDiscovery } from "./usePodcastDiscovery.js"

/** One discovered show or feed as the page draws and sorts it. */
function discoveredRow(r, nameOf) {
  if (r.url) {
    const held = showState({ type: "feed", url: r.url })
    const newest = held?.feed ? playableEpisodes(held.feed)[0]?.published ?? null : null
    return { key: `url:${r.url}`, people: r.people, ref: { type: "feed", url: r.url }, title: held?.feed?.title || hostLabel(r.url),
      author: held?.feed?.author ?? "", host: hostLabel(r.url), art: held?.feed?.imageUrl, failed: held?.state === "failed", newest,
      verb: r.sources?.has("favorites") ? "Listed" : "Linked" }
  }
  return { key: `p:${r.pubkey}`, people: r.people, ref: { type: "nostr", pubkey: r.pubkey }, title: r.title ?? (nameOf(r.pubkey) || "Podcast on Nostr"),
    author: nameOf(r.pubkey), host: "", art: r.imageUrl, nostr: true, newest: r.episodes?.[0]?.published ?? null, verb: "Shared" }
}

export function PodcastDiscoverySections({ ctx, shown, query, sort, onOpenShow }) {
  const { result, loading } = usePodcastDiscovery(ctx)
  const [, setTick] = useState(0)
  const [open, setOpen] = useState({})
  const toggle = id => setOpen(o => ({ ...o, [id]: !o[id] }))
  // Names for each row's first person, and for Nostr shows with no title of their own (a podstr podcaster's key).
  const people = result ? [...new Set([...result.shows, ...result.feeds, ...result.mentions].flatMap(r => r.people.pubkeys.slice(0, 1)).concat(result.shows.map(s => s.pubkey)))] : []
  useEffect(() => {
    if (people.length) fetchProfiles(ctx?.vault, people, ctx?.account?.relays?.read ?? [], { save: false }).catch(() => {})
    return onProfiles(() => setTick(t => t + 1))
  }, [people.join(",")])
  useEffect(() => onShows(() => setTick(t => t + 1)), [])
  const nameOf = pk => getProfile(pk)?.name ?? ""

  const rows = result ? mergeRanked(result.shows, result.feeds).map(r => discoveredRow(r, nameOf)) : []
  const hit = rows.filter(r => matchesQuery(query, [r.title, r.author, r.host]))
  const ring = byRing(sortRows(hit, sort, r => r.newest))
  const follows = capped(ring.follows, CAPS.follows, open.follows || !!query.trim())
  const hop2 = capped(ring.hop2, CAPS.hop2, open.hop2 || !!query.trim())
  const mentions = result ? result.mentions.filter(m => matchesQuery(query, [m.hint && hostLabel(m.hint)])) : []
  const mentioned = capped(mentions, CAPS.mentioned, open.mentioned || !!query.trim())
  // Titles and art for the RSS rows on screen; a feed the browser may not read says so on its row.
  const onScreen = [...(shown.follows ? follows.shown : []), ...(shown.hop2 ? hop2.shown : [])].filter(r => r.ref.type === "feed").map(r => r.ref.url)
  useEffect(() => { for (const url of onScreen) loadShow({ type: "feed", url }) }, [onScreen.join(",")])

  if (!shown.follows && !shown.hop2 && !shown.mentioned) return null
  if (!result) return loading ? <Waiting>Looking for shows…</Waiting> : null
  if (!rows.length && !result.mentions.length) {
    return <p class="empty"><strong>No shows yet</strong><br />Shows people you follow list, publish or talk about on Nostr appear here.</p>
  }
  const list = (id, title, c, caption) => (
    <section class="podcast-section" aria-label={title}>
      <h3 class="music-head">{title}</h3>
      {caption && <p class="muted small podcast-note">{caption}</p>}
      {c.shown.length ? <ol class="music-tracks">{c.shown.map(r => (
        <ShowRow key={r.key} title={r.title} art={r.art} badge={r.nostr ? "Nostr" : null} onOpen={() => onOpenShow(r.ref)}
          subtitle={r.failed ? `Can't load on the web · ${peopleLine(r.people, r.verb, nameOf)}` : peopleLine(r.people, r.verb, nameOf)} />
      ))}</ol> : <p class="muted small podcast-note">{query.trim() ? "No matches." : "Nothing here yet."}</p>}
      <ShowAll more={c.more && !query.trim()} open={!!open[id]} onToggle={() => toggle(id)} />
    </section>
  )
  return <>
    {shown.follows && list("follows", "From your follows", follows)}
    {shown.hop2 && list("hop2", "Hop 2", hop2, "People your follows follow")}
    {shown.mentioned && mentions.length > 0 && (
      <section class="podcast-section" aria-label="Mentioned">
        <h3 class="music-head">Mentioned</h3>
        <ol class="music-tracks">{mentioned.shown.map(m => (
          <li key={`${m.podcastId.type}:${m.podcastId.guid}`}>
            {m.hint
              ? <a class="music-track podcast-mention" href={m.hint} target="_blank" rel="noopener noreferrer"><MentionText m={m} nameOf={nameOf} /></a>
              : <div class="music-track podcast-mention"><MentionText m={m} nameOf={nameOf} /></div>}
          </li>
        ))}</ol>
        <ShowAll more={mentioned.more && !query.trim()} open={!!open.mentioned} onToggle={() => toggle("mentioned")} />
      </section>
    )}
  </>
}

function MentionText({ m, nameOf }) {
  return (
    <span class="music-track-text">
      <span class="music-track-title">{(m.hint && hostLabel(m.hint)) || (m.podcastId.type === "episode" ? "An episode" : "A show")}</span>
      <span class="muted small">{peopleLine(m.people, "Mentioned", nameOf)}</span>
    </span>
  )
}
