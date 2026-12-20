// Plain text with links, inline images and video, named @mentions and quoted notes.
// nostr:npub / nprofile -> the person's name, linking to their profile. nostr:nevent / note / naddr -> the quoted
// note as a card (QuotedNote). A quote inside a quoted note stays a short reference, so cards don't nest forever.
import { useOutside } from "./outside-web.js"
import { wantProfile } from "../net/profile-batch.js"
import { npubEncode } from "nostr-tools/nip19"
import { useEffect, useState } from "preact/hooks"
import { useProfile } from "./useProfile.js"
import { fetchQuote, getQuote, onQuotes, parseRef, quoteHash, quoteKey, quoteSource } from "../net/quotes.js"
import { QuoteCard, QuotedNote } from "./QuotedNote.jsx"
import { dmNoteLink } from "../net/dm-note-link.js"
import { rememberNoteRef } from "../net/note-lookup.js"
import { GROUP_KINDS, canonicalId, parseGroupRef } from "../net/group-ref.js"
import { groupPageHash, postGroupLink } from "../net/group-link.js"
import { groupRefOptions } from "../net/groups.js"
import { splitHashtags } from "../net/hashtags.js"
import { mediaType } from "../net/media.js"
import { meshHost } from "../net/mesh-host.js"
import { noteMedia } from "../net/note-media.js"
import { NoteMedia } from "./NoteMedia.jsx"
import { inlineMarks } from "../net/inline-md.js"
import { LinkCard } from "./LinkCard.jsx"
import { BlossomMedia } from "./BlossomMedia.jsx"
import { DmPhoto } from "./DmPhoto.jsx"
import { EngineVideo } from "./EngineVideo.jsx"
import { EnginePhoto } from "./EnginePhoto.jsx"
import { isFileLink } from "../net/dm-file.js"
import { parseBlossomUri } from "../net/blossom-uri.js"
import { HtreeMedia } from "./HtreeMedia.jsx"
import { parseHtree } from "../net/htree.js"
import { liveDrops, liveRefs, trimAroundLive } from "../net/live-note.js"
import { emojiMap } from "../net/custom-emoji.js"
import { emojiNodes } from "./CustomEmoji.jsx"
import { clean } from "../net/clean-mode.js"

// A BUD-10 blossom:<sha256>.<ext>?… link is one token too, so its query never reads as text (BlossomMedia).
// An htree://nhash1…/<name> link (Iris hashtree) is one token as well (HtreeMedia).
// A group's app link (nostrvault://group?ref=…) is one token too, so it opens the group (postGroupLink).
const TOKEN = /(https?:\/\/[^\s<>"]+|nostrvault:\/\/group\?[^\s<>"]+|nostr:[a-z0-9]+|blossom:[0-9a-fA-F]{64}\.[A-Za-z0-9]{1,10}(?:\?[^\s<>"]*)?|htree:\/\/nhash1[02-9ac-hj-np-z]{20,}(?:\/[^\s<>"]*)?)/gi
const MAX_QUOTE_DEPTH = 1

/** `dm`: the text is a private message, so nothing in it reaches the network on its own: video links stay links
 *  (no preload), nostr:npub / nprofile show a name only for someone already in memory (KnownMention: no profile
 *  fetch, a stranger stays a short stub), and an image waits for a tap unless
 *  `images` says the sender is trusted (a follow, or you). Otherwise any stranger's DM would be a tracking pixel:
 *  opening it would tell their server your IP and when you read it.
 *  `memoryOnly`: a stranger's note (Global, Hashtag): quotes and @names it loads aren't written to Haven /feed.
 *  `tags`: the note's tags, for its NIP-92 imeta media. Outside a DM, with images on, the note's media (text links
 *  and imeta, noteMedia) go under the text as one picture or a carousel (NoteMedia) and their links leave the text,
 *  as iOS FeedNoteRow does. `author`: the note's pubkey. */
/*  `linkCards`: a feed card's links (not media, not nostr:) become up to three link cards under the text and leave it,
 *  as iOS LinkCards does. */
/*  `trusted(pubkey)`: given (the Vault lists), a quoted note's avatar and pictures load only for its author in it
 *  (QuotedNote). With images off, link cards stay plain links: their preview is this browser fetching the page. */
/*  `streams`: the kind 30311 events of the live streams the text embeds (live-note.js), filled in by LiveNoteText. */
export function NoteText(props) {
  const { content, tags, author, depth = 0, dm = false, memoryOnly = false, images = !dm, linkCards = false, streams, trusted } = props
  const lives = depth < MAX_QUOTE_DEPTH ? liveRefs(content) : []
  if (lives.length && !streams) return <LiveNoteText {...props} refs={lives} />
  let parts = String(content).split(TOKEN)
  // Punctuation that ends a sentence goes back into the text after the link.
  for (let i = 1; i < parts.length; i += 2) {
    const url = trimUrl(parts[i])
    parts[i + 1] = parts[i].slice(url.length) + parts[i + 1]
    parts[i] = url
  }
  // A live stream's card is the post: its playlist and picture links leave the text, and so do the blank lines.
  if (lives.length) {
    const drop = liveDrops(parts.filter((p, i) => i % 2 && /^https?:\/\//i.test(p)), true, streams)
    if (drop.size) parts = withoutLinks(parts, drop)
  }
  // blossom: links are drawn where they stand (BlossomMedia), never as an https picture in the carousel.
  const media = !dm && images ? noteMedia(parts.filter((p, i) => i % 2 && /^https?:\/\//i.test(p)), tags) : []
  if (media.length) parts = withoutLinks(parts, new Set(media.map(m => m.url)))
  const cards = linkCards && !dm ? cardLinks(parts) : []
  if (cards.length) parts = withoutLinks(parts, new Set(cards))
  if (lives.length) {
    const keys = new Set(lives.map(r => r.ref.toLowerCase()))
    parts = trimAroundLive(parts, s => /^nostr:/i.test(s) && keys.has(s.slice(6).toLowerCase()))
  }
  // NIP-30: a :shortcode: the note's emoji tags give a picture for is drawn as it, unless pictures wait (images off).
  const emoji = images ? emojiMap(tags) : null
  return (
    <div class="note-text">
      {parts.map((s, i) => {
        if (i % 2 === 0) return withMarks(s, i, emoji)
        if (s.startsWith("nostr:")) return nostrRef(s.slice(6), i, depth, dm, memoryOnly, trusted, images)
        // A group link (the site's /g/ page or the app link): this page's group preview, whose one Join opens the chat.
        const gl = postGroupLink(s, groupRefOptions())
        if (gl) return groupLinkNode(gl, i)
        if (/^nostrvault:/i.test(s)) return <span key={i}>{s}</span>
        if (/^htree:/i.test(s)) { const h = parseHtree(s); return h ? <HtreeMedia key={i} h={h} author={author} images={images} /> : <span key={i}>{s}</span> }
        if (/^blossom:/i.test(s)) { const b = parseBlossomUri(s); return b ? <BlossomMedia key={i} b={b} author={author} images={images} dm={dm} /> : <span key={i}>{s}</span> }
        // A .fips link left in the text (a DM, or images off) stays plain text: as an <img>, <video> or <a> it would
        // send the name to DNS.
        if (meshHost(s)) return <span key={i}>{s}</span>
        // An encrypted DM photo (kind 15, net/dm-file.js): decrypted in the page, never drawn from its link.
        if (dm && isFileLink(s)) return <DmPhoto key={i} link={s} load={images} />
        const type = mediaType(s)
        // Through the media engine's rules (Low data: a 5 MB cap; videos a still until tapped): EnginePhoto, EngineVideo.
        if (type === "image") return images ? <EnginePhoto key={i} url={s} class="note-media" /> : <TapImage key={i} src={s} />
        if (type === "video" && !dm && images) return <EngineVideo key={i} url={s} minimize={{ meta: { author } }} />
        const label = s.replace(/^https?:\/\//, "")
        return <a key={i} href={s} target="_blank" rel="noopener noreferrer">{label.slice(0, 48)}{label.length > 48 ? "…" : ""}</a>
      })}
      {media.length > 0 && <NoteMedia items={media} author={author} tags={tags} />}
      {cards.map(url => <LinkCard key={url} url={url} load={images} />)}
    </div>
  )
}

/** NoteText for a note embedding a live stream: draws again once each stream's event is loaded (QuotedNote fetches
 *  it into the quote cache), so that stream's own picture and links leave the text too. */
function LiveNoteText({ refs, ...props }) {
  const [, setTick] = useState(0)
  useEffect(() => onQuotes(() => setTick(t => t + 1)), [])
  return <NoteText {...props} streams={refs.map(r => getQuote(r.key) ?? null)} />
}

/** The web links in [text, link, text, …] that get a card: not media, once each, at most MAX_LINK_CARDS. */
export const MAX_LINK_CARDS = 3
export function cardLinks(parts) {
  const out = []
  for (let i = 1; i < parts.length; i += 2) {
    const s = parts[i]
    if (/^https?:\/\//i.test(s) && !mediaType(s) && !meshHost(s) && !postGroupLink(s, groupRefOptions()) && !out.includes(s)) out.push(s)
  }
  return out.slice(0, MAX_LINK_CARDS)
}

/** [text, link, text, …] with the `drop` links taken out (their text either side joined) and the whitespace left at
 *  either end trimmed, as NostrContentFormatter strips media URLs and trims. */
export function withoutLinks(parts, drop) {
  const out = [parts[0]]
  for (let i = 1; i < parts.length; i += 2) {
    if (drop.has(parts[i])) out[out.length - 1] += parts[i + 1]
    else out.push(parts[i], parts[i + 1])
  }
  out[0] = out[0].trimStart()
  out[out.length - 1] = out.at(-1).trimEnd()
  return out
}

/** Plain text with its inline markdown drawn (bold, italic, strike, code), and #tags linked inside it. */
function withMarks(text, key, emoji) {
  const marks = inlineMarks(text)
  if (marks.length === 1 && marks[0].type === "text") return withHashtags(text, key, emoji)
  return marks.map((m, j) => {
    const k = `${key}.${j}`
    if (m.type === "code") return <code key={k}>{clean(m.text)}</code>
    const body = withHashtags(m.text, k, emoji)
    return m.type === "strong" ? <strong key={k}>{body}</strong> : m.type === "em" ? <em key={k}>{body}</em>
      : m.type === "del" ? <del key={k}>{body}</del> : <span key={k}>{body}</span>
  })
}

/** Plain text with each #tag a link to that tag's feed (FeedNoteRow's hashtag links), spelled as the author wrote it,
 *  and its custom emoji drawn. */
function withHashtags(text, key, emoji) {
  const parts = splitHashtags(text)
  if (parts.length === 1) return emojiNodes(text, emoji, key)
  return parts.map((s, i) => i % 2 === 0 ? emojiNodes(s, emoji, `${key}-${i}`)
    : <a key={`${key}-${i}`} class="hashtag" href={`#/feed?tag=${encodeURIComponent(s.slice(1).toLowerCase())}`} onClick={e => e.stopPropagation()}>{clean(s)}</a>)
}

/** An image link in a stranger's DM: nothing is fetched until it is tapped. */
export function TapImage({ src }) {
  const [on, setOn] = useState(false)
  if (on) return <img class="note-media" src={src} alt="" referrerpolicy="no-referrer" />
  let host = ""
  try { host = new URL(src).host } catch {}
  return <button type="button" class="small tap-image" title={src} onClick={e => { e.stopPropagation(); setOn(true) }}>Show image{host ? ` from ${host}` : ""}</button>
}

function nostrRef(ref, key, depth, dm, memoryOnly, trusted, images) {
  const q = parseRef(ref)
  // A NIP-29 group's naddr (kind 39000, what other clients share): its page here, with Join (one-tap join).
  if (q?.type === "addr" && q.kind === GROUP_KINDS.metadata) { const g = parseGroupRef(ref, groupRefOptions()); if (g.ref) return groupLinkNode({ ref: g.ref, code: "" }, key) }
  if (q?.type === "profile") return dm ? <KnownMention key={key} pubkey={q.pubkey} /> : <Mention key={key} pubkey={q.pubkey} memoryOnly={memoryOnly} />
  // In a DM or group chat: the card only when the note is already here, else a "Note" link fetched on the tap.
  if (dm && depth <= MAX_QUOTE_DEPTH) { const link = dmNoteLink(ref); if (link) return <DmNoteRef key={key} link={link} images={images} /> }
  if (q && depth < MAX_QUOTE_DEPTH) return <QuotedNote key={key} q={q} short={shortRef(ref)} depth={depth} memoryOnly={memoryOnly} trusted={trusted} />
  return <span key={key} class="mention">{shortRef(ref)}</span>
}

/** A note named in a private message (dmNoteLink): its card when it is already in memory, with its avatar and
 *  pictures only when the chat's pictures load (`images`), else a "Note" link. Nothing is fetched until the tap: a
 *  note opens its thread page, which looks it up; an addressable event is looked up here (kept out of /feed, as a
 *  stranger's is), then its thread opens. */
function DmNoteRef({ link, images }) {
  const [state, setState] = useState("")
  const ev = getQuote(quoteKey(link.q))
  if (ev) return <QuoteCard ev={ev} depth={1} memoryOnly trusted={() => images} />
  const open = e => {
    e.preventDefault()
    e.stopPropagation()
    const { q, hash } = link
    if (hash) {
      rememberNoteRef(q.id, { relays: q.relays, author: q.author ?? null })
      location.hash = hash
      return
    }
    const src = quoteSource()
    if (!src || state === "Loading…") return
    setState("Loading…")
    fetchQuote(q, { ...src, save: false }).then(found => {
      if (!found) return setState("Note not found")
      setState("")
      rememberNoteRef(found.id, { author: found.pubkey, event: found })
      location.hash = quoteHash(found)
    }).catch(() => setState("Note not found"))
  }
  return <a class="mention note-link" href={link.hash ?? "#"} onClick={open}>{state || "Note"}</a>
}

/** A group link in a post: the group's page here (its preview with Join, or the chat once you're in), code kept. */
function groupLinkNode({ ref, code }, key) {
  return <a key={key} class="mention group-link" href={groupPageHash(ref, code)} onClick={e => e.stopPropagation()}>Group {canonicalId(ref)}</a>
}

/** @name for a pubkey, linking to their profile. Unknown names are fetched once the vault is registered. On a
 *  profile page (outside-web.js), someone outside your web stays a short npub and nothing is fetched for them. */
export function Mention({ pubkey, memoryOnly = false }) {
  const outside = useOutside()
  if (outside?.(pubkey)) return <a class="mention mention-outside" href={`#/profile/${pubkey}`} onClick={e => e.stopPropagation()}>@{npubEncode(pubkey).slice(0, 12)}…</a>
  return <NamedMention pubkey={pubkey} memoryOnly={memoryOnly} />
}

function NamedMention({ pubkey, memoryOnly }) {
  const p = useProfile(pubkey)
  useEffect(() => {
    // Queued with every other name asked for in the same moment: one REQ per relay, not one per card (profile-batch.js).
    const load = () => { if (quoteSource()) wantProfile(pubkey, quoteSource, { save: !memoryOnly }) }
    load()
    return onQuotes(load) // again once main.jsx registers the vault
  }, [pubkey, memoryOnly])
  return <a class="mention" href={`#/profile/${pubkey}`} onClick={e => e.stopPropagation()}>@{emojiNodes(p?.name || npubEncode(pubkey).slice(0, 12) + "…", p?.emoji)}</a>
}

/** A mention inside a private message (DM or group chat): @name, tappable to the profile, when that person's kind 0
 *  is already in memory (useProfile reads only the cache). Nothing is fetched for it, so a stranger named in a
 *  message stays a short npub stub and opening the chat tells nobody's relay anything. */
export function KnownMention({ pubkey }) {
  return knownMention(pubkey, useProfile(pubkey))
}

/** KnownMention's drawing, for a known profile `p` or none. */
export function knownMention(pubkey, p) {
  if (!p?.name) return <span class="mention mention-stub">{npubEncode(pubkey).slice(0, 12)}…</span>
  return <a class="mention" href={`#/profile/${pubkey}`} onClick={e => e.stopPropagation()}>@{emojiNodes(p.name, p.emoji)}</a>
}

// Drops trailing .,;:!? and any ")" without a matching "(" in the link, so "(see https://x.com/a)." links to https://x.com/a.
function trimUrl(s) {
  for (;;) {
    const last = s.at(-1)
    if (".,;:!?".includes(last)) s = s.slice(0, -1)
    else if (last === ")" && s.split(")").length > s.split("(").length) s = s.slice(0, -1)
    else return s
  }
}

function shortRef(ref) {
  if (/^[0-9a-f]{64}$/.test(ref)) ref = npubEncode(ref)
  return ref.slice(0, 12) + "…"
}
