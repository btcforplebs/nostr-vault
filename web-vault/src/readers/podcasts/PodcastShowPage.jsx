// One show's page (Audio plan B6; iPhone PodcastShowPage, Android PodcastShowPage.kt): art, title, Subscribe, the
// notes and the episodes. An RSS show loads from its own host; one whose host doesn't allow browsers says so plainly
// (plan §8, no proxy). A Nostr show loads from your relays and its own. A zap for the podcaster (B8, AudioZap: the
// npub a feed names is linked by the feed, never verified), and comments and likes on an RSS show with a guid (B7).
import { useEffect, useState } from "preact/hooks"
import { DEFAULT_RELAYS } from "../../net/pool.js"
import { followOutboxes } from "../../net/relay-suggestions.js"
import { Waiting } from "../../components/Loading.jsx"
import { meshHost } from "../../net/mesh-host.js"
import { AudioComments } from "../AudioComments.jsx"
import { AudioZap } from "../AudioZap.jsx"
import { podcastTarget } from "../audio-comments.js"
import { PodcastHosts } from "./PodcastHosts.jsx"
import { Cover, EpisodeList } from "./PodcastRows.jsx"
import { SubscribeButton } from "./SubscribeButton.jsx"
import { episodeFromFeed, episodeFromNostr, feedPodcaster, feedWebsite, plainText } from "./podcast-episode-ref.js"
import { playableEpisodes } from "./podcast-feed.js"
import { loadShow, onShows, showKey, showState } from "./podcast-feed-loader.js"
import { feedSub, showSub } from "./podcast-subscriptions.js"

export function PodcastShowPage({ ctx, show, onBack, onOpenEpisode }) {
  const [st, setSt] = useState(() => showState(show))
  const key = showKey(show)
  const load = async (force = false) => {
    let relays = []
    if (show.type === "nostr") {
      const read = ctx?.account?.relays?.read?.length ? ctx.account.relays.read : DEFAULT_RELAYS
      const lists = await followOutboxes({ vault: ctx?.vault, follows: [show.pubkey], relays: read }).catch(() => new Map())
      relays = [...read, ...(lists.get(show.pubkey) ?? [])]
    }
    loadShow(show, { force, relays })
  }
  useEffect(() => {
    setSt(showState(show))
    const off = onShows(k => k === key && setSt(showState(show)))
    load()
    return off
  }, [key])

  const sub = show.type === "feed" ? feedSub(show.url) : showSub(show.pubkey)
  const c = st?.feed
    ? { title: st.feed.title, author: st.feed.author, art: st.feed.imageUrl, summary: st.feed.summary, license: st.feed.license, blocked: st.feed.isBlocked, link: feedWebsite(st.feed), guid: st.feed.guid, podcaster: feedPodcaster(st.feed), linkedByFeed: true,
        episodes: playableEpisodes(st.feed).map(e => episodeFromFeed(e, st.feed, show.url)).filter(Boolean) }
    : st?.show
      ? { title: st.show.title ?? "Podcast on Nostr", author: null, art: st.show.imageUrl, summary: st.show.summary, license: null, blocked: false, link: st.show.website, guid: null, podcaster: st.show.pubkey, linkedByFeed: false, hosts: st.show.hosts ?? [], claimedHosts: st.show.claimedHosts ?? [],
          episodes: st.show.episodes.map(e => episodeFromNostr(e, st.show)).filter(Boolean) }
      : null

  return (
    <div class="music-page podcast-page">
      <div class="reader-bar"><button type="button" class="link" onClick={onBack}>‹ Back</button></div>
      {!c && (!st || st.state === "loading") && <Waiting>Loading the show…</Waiting>}
      {!c && st?.state === "failed" && (
        <div class="podcast-unavailable">
          <p>{st.error}</p>
          {show.type === "feed" && <p class="muted small podcast-url">{show.url}</p>}
          <button type="button" class="link" onClick={() => load(true)}>Try again</button>
        </div>
      )}
      {c && <>
        <div class="music-hero">
          <Cover src={c.art} />
          <div>
            <h2>{c.title}</h2>
            {c.author && <p class="muted small">{c.author}</p>}
            {c.hosts && <PodcastHosts ctx={ctx} hosts={c.hosts} claimed={c.claimedHosts} />}
            {c.link && (meshHost(c.link) ? <span class="muted small">{c.link}</span> : <a class="small" href={c.link} target="_blank" rel="noopener noreferrer">Show website</a>)}
          </div>
        </div>
        <div class="music-actions podcast-episode-actions">
          <SubscribeButton ctx={ctx} sub={sub} />
          {c.podcaster && <AudioZap pubkey={c.podcaster} target={c.guid ? podcastTarget("show", c.guid, c.link) : null} linkedByFeed={c.linkedByFeed} />}
        </div>
        {c.blocked && <p class="muted small podcast-note">The publisher asked apps not to list this show.</p>}
        {c.summary && <p class="podcast-summary">{plainText(c.summary)}</p>}
        {c.license && <p class="muted small podcast-note">License: {c.license}</p>}
        <h3 class="music-head">Episodes</h3>
        {c.episodes.length ? <EpisodeList episodes={c.episodes} onOpen={onOpenEpisode} /> : <p class="empty">No episodes to play yet.</p>}
        {c.guid && <div class="podcast-comments"><AudioComments target={podcastTarget("show", c.guid, c.link)} /></div>}
      </>}
    </div>
  )
}
