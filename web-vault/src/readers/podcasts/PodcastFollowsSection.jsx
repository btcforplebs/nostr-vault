// "From your follows" (Audio plan B6; iPhone PodcastFollowsSection, Android PodcastFollowsSection.kt): shows your
// follows and Hop 2 list, publish and talk about on Nostr (B5). Nostr shows and listed or linked RSS feeds open their
// page; a "mentioned" episode with no audio on Nostr links out to its page.
import { useEffect, useState } from "preact/hooks"
import { fetchProfiles, getProfile, onProfiles } from "../../net/profiles.js"
import { Waiting } from "../../components/Loading.jsx"
import { ShowRow } from "./PodcastRows.jsx"
import { hostLabel, peopleLine } from "./podcast-episode-ref.js"
import { loadShow, onShows, showState } from "./podcast-feed-loader.js"
import { usePodcastDiscovery } from "./usePodcastDiscovery.js"

const SHORT = 12

export function PodcastFollowsSection({ ctx, onOpenShow }) {
  const { result, loading } = usePodcastDiscovery(ctx)
  const [, setTick] = useState(0)
  const [all, setAll] = useState(false)
  // Names for each row's first person, and for Nostr shows with no title of their own (a podstr podcaster's key).
  const people = result ? [...new Set([...result.shows, ...result.feeds, ...result.mentions].flatMap(r => r.people.pubkeys.slice(0, 1)).concat(result.shows.map(s => s.pubkey)))] : []
  useEffect(() => {
    if (people.length) fetchProfiles(ctx?.vault, people, ctx?.account?.relays?.read ?? [], { save: false }).catch(() => {})
    return onProfiles(() => setTick(t => t + 1))
  }, [people.join(",")])
  const nameOf = pk => getProfile(pk)?.name ?? ""
  // Titles and art for the RSS rows on screen; a feed the browser may not read says so on its row.
  const shownFeeds = result ? (all ? result.feeds : result.feeds.slice(0, SHORT)).map(f => f.url) : []
  useEffect(() => { for (const url of shownFeeds) loadShow({ type: "feed", url }) }, [shownFeeds.join(",")])
  useEffect(() => onShows(() => setTick(t => t + 1)), [])

  if (!result) return loading ? <Waiting>Looking for shows…</Waiting> : null
  if (!result.shows.length && !result.feeds.length && !result.mentions.length) {
    return <p class="empty"><strong>No shows yet</strong><br />Shows people you follow list, publish or talk about on Nostr appear here.</p>
  }
  const cut = list => (all ? list : list.slice(0, SHORT))
  const more = [result.shows, result.feeds, result.mentions].some(l => l.length > SHORT)
  return <>
    {result.shows.length > 0 && <>
      <h3 class="music-head">Shows on Nostr</h3>
      <ol class="music-tracks">{cut(result.shows).map(s => (
        <ShowRow key={s.pubkey} title={s.title ?? (nameOf(s.pubkey) || "Podcast on Nostr")} subtitle={peopleLine(s.people, "Shared", nameOf)} art={s.imageUrl} badge="Nostr"
          onOpen={() => onOpenShow({ type: "nostr", pubkey: s.pubkey })} />
      ))}</ol>
    </>}
    {result.feeds.length > 0 && <>
      <h3 class="music-head">Shows</h3>
      <ol class="music-tracks">{cut(result.feeds).map(f => {
        const held = showState({ type: "feed", url: f.url })
        const line = peopleLine(f.people, f.sources.has("favorites") ? "Listed" : "Linked", nameOf)
        return <ShowRow key={f.url} title={held?.feed?.title || hostLabel(f.url)} art={held?.feed?.imageUrl}
          subtitle={held?.state === "failed" ? `Can't load on the web · ${line}` : line} onOpen={() => onOpenShow({ type: "feed", url: f.url })} />
      })}</ol>
    </>}
    {result.mentions.length > 0 && <>
      <h3 class="music-head">Mentioned</h3>
      <ol class="music-tracks">{cut(result.mentions).map(m => (
        <li key={`${m.podcastId.type}:${m.podcastId.guid}`}>
          {m.hint
            ? <a class="music-track podcast-mention" href={m.hint} target="_blank" rel="noopener noreferrer"><MentionText m={m} nameOf={nameOf} /></a>
            : <div class="music-track podcast-mention"><MentionText m={m} nameOf={nameOf} /></div>}
        </li>
      ))}</ol>
    </>}
    {more && <button type="button" class="link small podcast-more" onClick={() => setAll(!all)}>{all ? "Show less" : "Show all"}</button>}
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
