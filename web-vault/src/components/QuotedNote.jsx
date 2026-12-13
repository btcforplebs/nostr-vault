// A note quoted inside another (nostr:nevent / note / naddr): author, time and text in an inset card, read from
// Haven /feed first and the relays after. Tapping it opens that note's thread, not the note around it.
import { useEffect, useState } from "preact/hooks"
import { naddrEncode } from "nostr-tools/nip19"
import { Avatar } from "./Avatar.jsx"
import { AuthorName } from "./NoteCard.jsx"
import { NoteText } from "./NoteText.jsx"
import { SnoCard } from "./SnoObject.jsx"
import { SNO_KIND } from "../readers/sno.js"
import { embeddedStream } from "../readers/live.js"
import { lazyScreen } from "../screens/lazy.jsx"
import { SongQuoteCard } from "../readers/SongQuoteCard.jsx"
import { SONG_KINDS, parseSong } from "../readers/nostr-music.js"
import { ago } from "./time.js"
import { wantProfile } from "../net/profile-batch.js"
import { getBlocks, hiddenWhy, onBlocks } from "../net/blocks.js"
import { HiddenPost, useHidden } from "./HiddenPost.jsx"
import { fetchQuote, getQuote, hasQuote, onQuotes, quoteHash, quoteKey, quoteSource } from "../net/quotes.js"
import { OUTSIDE_TEXT, useOutside } from "./outside-web.js"
import { rememberNoteRef } from "../net/note-lookup.js"

// A quoted live stream's tile and player: their own chunk (the Live screen's), fetched when a quote of one is drawn.
const LiveEmbed = lazyScreen("LiveEmbed", () => import("../readers/LiveEmbed.jsx"), { fallback: () => null, failed: () => null })

/** The cached event for a parsed reference (undefined while loading, null when not found), fetching it once.
 *  `memoryOnly`: the card is a stranger's, so what the relays return isn't written to Haven /feed. */
/** The blocked set, kept current. */
export function useBlocked() {
  const [blocked, setBlocked] = useState(() => getBlocks().blocked)
  useEffect(() => onBlocks(() => setBlocked(getBlocks().blocked)), [])
  return blocked
}

export function useQuote(q, memoryOnly = false, skip = false) {
  const key = quoteKey(q)
  const outside = useOutside()
  const [ev, setEv] = useState(() => getQuote(key))
  useEffect(() => {
    setEv(getQuote(key))
    // Runs now and whenever a quote lands or the vault is registered (main.jsx may do that after the first render).
    const load = () => {
      if (skip) return
      if (hasQuote(key)) return setEv(getQuote(key))
      const src = quoteSource()
      if (src) fetchQuote(q, { ...src, save: !memoryOnly }).catch(() => {})
    }
    load()
    return onQuotes(load)
  }, [key, skip])
  // Its author is named too: a quoted, reposted or replied-to note is often by someone the feed hasn't asked about.
  useEffect(() => {
    const src = quoteSource()
    // Not on a profile page for someone outside your web: their card is a short line with no name (outside-web.js).
    if (ev && src && !outside?.(ev.pubkey)) wantProfile(ev.pubkey, quoteSource, { save: !memoryOnly })
  }, [ev?.pubkey])
  return ev
}

export function QuotedNote({ q, short, depth = 0, memoryOnly = false, trusted }) {
  // On a profile page, a quote whose reference names an author outside your web isn't fetched at all (outside-web.js).
  const outside = useOutside()
  const skip = !!(q?.author && outside?.(q.author))
  const ev = useQuote(q, memoryOnly, skip)
  // Someone you blocked says nothing inside another's note either (QuotedNoteView's blocked placeholder).
  const blocked = useBlocked()
  // Muted words, hashtags and threads hide a quote too, worded for what hid it, with Show for a muted one.
  const [why, show] = useHidden(ev ? hiddenWhy(ev, blocked) : null)
  // A quote no relay answers for gives up after 12 s, as the iPhone's does, instead of loading forever.
  const [late, setLate] = useState(false)
  useEffect(() => { const t = setTimeout(() => setLate(true), 12_000); return () => clearTimeout(t) }, [quoteKey(q)])

  if (skip) return <div class="quote quote-missing">{OUTSIDE_TEXT.quote}</div>
  if (ev === undefined && late) return <MissingQuote q={q} text={isArticleRef(q) ? "Article unavailable" : "Quoted note unavailable"} />
  // Sized like a loaded two-line quote (24px avatar head + two text lines) so the card doesn't jump when the note lands.
  if (ev === undefined) return (
    <div class="quote quote-pending" aria-label="Loading quoted note">
      <div class="note-head"><span class="quote-pending-avatar" /><span class="quote-ref">{short}</span> Loading…</div>
      <div class="quote-pending-lines" aria-hidden="true"><span /><span /></div>
    </div>
  )
  if (ev === null) return isArticleRef(q)
    ? <MissingQuote q={q} text="Article not found" />
    : <div class="quote quote-missing"><span class="quote-ref">{short}</span> Note not found</div>
  if (why) return <HiddenPost why={why} onShow={show} quote class="quote quote-missing" />
  if (outside?.(ev.pubkey)) return <div class="quote quote-missing">{OUTSIDE_TEXT.quote}</div>

  // A live stream is its Live tile, ENDED once it is off air (LiveStreamEmbedView). A stranger's, in the Vault lists,
  // draws without its picture: the tile's <img> would tell their image host your IP.
  const stream = embeddedStream(ev)
  if (stream) return <LiveEmbed stream={stream} load={trusted ? !!trusted(ev.pubkey) : true} />

  // A song is a playable card (art, title, artist, play), not its lyrics as text.
  const song = SONG_KINDS.includes(ev.kind) ? parseSong(ev) : null
  if (song && !song.deleted) return <SongQuoteCard song={song} load={trusted ? !!trusted(ev.pubkey) : true} />

  return <QuoteCard ev={ev} depth={depth} memoryOnly={memoryOnly} trusted={trusted} />
}

const ARTICLE_KIND = 30023 // FeedKinds.jsx imports this file, so its constant is not imported back
const isArticleRef = q => q?.type === "addr" && q.kind === ARTICLE_KIND

/** A quote no relay has. A long-form article is named as one, with a link to read it on YakiHonne (the apps'
 *  "Open in YakiHonne"): the app it was shared from often still serves it from its own cache. */
function MissingQuote({ q, text }) {
  let href = ""
  if (isArticleRef(q)) {
    try { href = `https://yakihonne.com/article/${naddrEncode({ kind: q.kind, pubkey: q.pubkey, identifier: q.d })}` } catch {}
  }
  return (
    <div class="quote quote-missing">
      {text}
      {href && <> · <a href={href} target="_blank" rel="noopener noreferrer">Open in YakiHonne</a></>}
    </div>
  )
}

/** The quoted note, once loaded. `trusted(pubkey)` (the Vault lists): its avatar and pictures load only for a quoted
 *  author in it; not given (the feeds), they load. */
export function QuoteCard({ ev, depth = 0, memoryOnly = false, trusted }) {
  const ok = trusted ? !!trusted(ev.pubkey) : true
  const open = e => {
    if (e.target.closest("a, button, video, audio, .media-box :not(.media-one)")) return
    e.stopPropagation() // the card around this one opens its own thread on a tap
    rememberNoteRef(ev.id, { author: ev.pubkey, event: ev }) // a stranger's quote isn't in /feed: the thread starts from this copy
    location.hash = quoteHash(ev)
  }
  const title = ev.tags?.find(t => t[0] === "title")?.[1]
  return (
    <div class="quote" role="link" tabIndex={0} onClick={open} onKeyDown={e => e.key === "Enter" && open(e)}>
      <div class="note-head">
        <Avatar pubkey={ev.pubkey} size={24} load={ok} />
        <AuthorName pubkey={ev.pubkey} />
        <time class="note-time" datetime={new Date(ev.created_at * 1000).toISOString()}>{ago(ev.created_at)}</time>
      </div>
      {ev.kind === SNO_KIND ? <SnoCard event={ev} /> : <>
      {title && <strong class="quote-title">{title}</strong>}
      <NoteText content={title ? ev.tags.find(t => t[0] === "summary")?.[1] || ev.content : ev.content} tags={title ? undefined : ev.tags} author={ev.pubkey} depth={depth + 1} memoryOnly={memoryOnly} images={ok} trusted={trusted} />
      </>}
    </div>
  )
}
