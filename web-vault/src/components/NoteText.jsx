// Plain text with links, inline images and video, named @mentions and quoted notes.
// nostr:npub / nprofile -> the person's name, linking to their profile. nostr:nevent / note / naddr -> the quoted
// note as a card (QuotedNote); the same code without nostr: is a short link that fetches nothing (PlainRefLink). A quote inside a quoted note stays a short reference, so cards don't nest forever.
import { useOutside } from "./outside-web.js"
import { wantProfile } from "../net/profile-batch.js"
import { npubEncode } from "nostr-tools/nip19"
import { useEffect, useState } from "preact/hooks"
import { useProfile } from "./useProfile.js"
import { getQuote, onQuotes, parseRef, quoteKey, quoteSource } from "../net/quotes.js"
import { QuotedNote } from "./QuotedNote.jsx"
import { GROUP_KINDS, canonicalId, parseGroupRef } from "../net/group-ref.js"
import { groupPageHash, postGroupLink } from "../net/group-link.js"
import { groupRefOptions } from "../net/groups.js"
import { splitHashtags } from "../net/hashtags.js"
import { mediaType } from "../net/media.js"
import { meshAway, meshHost } from "../net/mesh-host.js"
import { noteMedia } from "../net/note-media.js"
import { NoteMedia } from "./NoteMedia.jsx"
import { inlineMarks } from "../net/inline-md.js"
import { LinkCard } from "./LinkCard.jsx"
import { BoostLink } from "./BoostLink.jsx"
import { findBoost, ownsLink } from "../readers/podcasts/boost-note.js"
import { BlossomMedia } from "./BlossomMedia.jsx"
import { DmPhoto } from "./DmPhoto.jsx"
import { EngineVideo } from "./EngineVideo.jsx"
import { EnginePhoto } from "./EnginePhoto.jsx"
import { hasFilePart, isFileLink } from "../net/dm-file.js"
import { parseBlossomUri } from "../net/blossom-uri.js"
import { HeldMedia } from "./HeldMedia.jsx"
import { HtreeMedia } from "./HtreeMedia.jsx"
import { parseHtree } from "../net/htree.js"
import { liveDrops, liveRefs, trimAroundLive } from "../net/live-note.js"
import { emojiMap } from "../net/custom-emoji.js"
import { emojiNodes, heldEmojiNodes } from "./CustomEmoji.jsx"
import { heldEmoji, heldPictures } from "../net/message-emoji.js"
import { clean } from "../net/clean-mode.js"
import { MAX_LINKS, NOTE_TOKEN, cardKey, messageParts, messageRef, takeCards } from "../net/message-refs.js"
import { isPlainPost } from "../net/plain-post.js"
import { linkWords } from "../net/message-line.js"
import { audioLink } from "../net/message-audio.js"
import { cashuToken, invoiceOf } from "../net/message-money.js"
import { PlainRefLink } from "./PlainRefLink.jsx"
import { MessageCard } from "./MessageCard.jsx"
import { MessageInvoice } from "./MessageInvoice.jsx"
import { MessageAudio } from "./MessageAudio.jsx"
import { CopyButton } from "./CopyButton.jsx"

const MAX_QUOTE_DEPTH = 1

/** `dm`: the text is a private message, so nothing in it reaches the network on its own: video links stay links
 *  (no preload), nostr:npub / nprofile show a name only for someone already in memory (KnownMention: no profile
 *  fetch, a stranger stays a short npub), a linked post is a card that waits for a tap (MessageCard), and an image waits
 *  for a tap unless `images` says the sender is trusted (a follow, or you). Otherwise any stranger's DM would be a tracking pixel:
 *  opening it would tell their server your IP and when you read it. Its invoices and audio are cards too, and its custom
 *  emoji are pictures only when they are already here (net/message-emoji.js). `pay`: its invoices may offer Pay.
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
  const { content, tags, author, depth = 0, dm = false, memoryOnly = false, images = !dm, pay = false, linkCards = false, streams, trusted } = props
  const lives = depth < MAX_QUOTE_DEPTH ? liveRefs(content) : []
  if (lives.length && !streams) return <LiveNoteText {...props} refs={lives} />
  let parts = dm ? messageParts(content) : String(content).split(NOTE_TOKEN)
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
  // A podcast boost's episode plays here: a Play row in place of its page's card, or under the text without one.
  const boost = linkCards && !dm ? findBoost(tags, content) : null
  if (cards.length) parts = withoutLinks(parts, new Set(cards))
  if (lives.length) {
    const keys = new Set(lives.map(r => r.ref.toLowerCase()))
    parts = trimAroundLive(parts, s => /^nostr:/i.test(s) && keys.has(s.slice(6).toLowerCase()))
  }
  // A linked post in a message leaves the text for a card under it.
  const refs = dm ? takeCards(parts, cardRef) : null
  if (refs) parts = refs.parts
  // NIP-30: a :shortcode: the note's emoji tags give a picture for is drawn as it, unless pictures wait (images off).
  const emoji = dm ? { held: heldEmoji(tags), links: MAX_LINKS - refs.cards.length } : images ? emojiMap(tags) : null
  return (
    <div class="note-text">
      {parts.map((s, i) => {
        if (i % 2 === 0) return withMarks(s, i, emoji)
        if (dm) {
          if (emoji.links-- <= 0) return <span key={i}>{linkWords(s) ?? s}</span>
          // An encrypted DM photo (kind 15, net/dm-file.js): decrypted in the page, never drawn from its link.
          if (hasFilePart(s)) return isFileLink(s) ? <DmPhoto key={i} link={s} load={images} /> : <span key={i}>{linkWords(s)}</span>
          const r = messageRef(s), token = cashuToken(s)
          if (token) return <CopyButton key={i} text={token} label="Copy the Cashu token" cls="msg-token" before="Cashu token" />
          if (/^(?:l|cashu)/i.test(s)) return <span key={i}>{s}</span> // looks like an invoice or a token and isn't one
          if (r && !isPlainPost(s)) return messageNode(r, i)
          if (/^@?nostr:/i.test(s)) return <span key={i} class="mention">{shortRef(s.replace(/^@?nostr:/i, ""))}</span>
        }
        if (isPlainPost(s)) return <PlainRefLink key={i} token={s} dm={dm} />
        if (/^nostr:/i.test(s)) return nostrRef(s.slice(6).toLowerCase(), i, depth, memoryOnly, trusted)
        // A group link (the site's /g/ page or the app link): this page's group preview, whose one Join opens the chat.
        const gl = postGroupLink(s, groupRefOptions())
        if (gl) return groupLinkNode(gl, i)
        if (/^nostrvault:/i.test(s)) return <span key={i}>{s}</span>
        if (/^htree:/i.test(s)) { const h = parseHtree(s); return h ? <HtreeMedia key={i} h={h} author={author} images={images} dm={dm} /> : <span key={i}>{s}</span> }
        if (/^blossom:/i.test(s)) { const b = parseBlossomUri(s); return b ? <BlossomMedia key={i} b={b} author={author} images={images} dm={dm} /> : <span key={i}>{s}</span> }
        // A .fips link left in the text (a DM, or images off) stays plain text: as an <img>, <video> or <a> it would
        // send the name to DNS.
        if (meshHost(s) && (meshAway(s) || !mediaType(s))) return <span key={i}>{s}</span>
        const type = mediaType(s)
        // Through the media engine's rules (Low data: a 5 MB cap; videos a still until tapped): EnginePhoto, EngineVideo.
        if (type === "image") return images ? <EnginePhoto key={i} url={s} class="note-media" /> : <TapImage key={i} src={s} dm={dm} />
        if (type === "video" && !dm && images) return <EngineVideo key={i} url={s} minimize={{ meta: { author } }} />
        const label = s.replace(/^https?:\/\//, "")
        return <a key={i} href={s} target="_blank" rel="noopener noreferrer">{label.slice(0, 48)}{label.length > 48 ? "…" : ""}</a>
      })}
      {media.length > 0 && <NoteMedia items={media} author={author} tags={tags} />}
      {refs ? refs.cards.map(r => messageCard(r, pay)) : cards.map(url => (boost && ownsLink(boost, url) ? <BoostLink key={url} boost={boost} url={url} load={images} /> : <LinkCard key={url} url={url} load={images} />))
        .concat(boost && !cards.some(url => ownsLink(boost, url)) ? <BoostLink key="boost" boost={boost} load={images} /> : [])}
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
  const parts = splitHashtags(text), message = emoji && "links" in emoji // a message's (NoteText): so many links, held pictures
  const draw = message ? (s, k) => heldEmojiNodes(s, emoji.held, k) : (s, k) => emojiNodes(s, emoji, k)
  if (parts.length === 1) return draw(text, key)
  return parts.map((s, i) => i % 2 === 0 ? draw(s, `${key}-${i}`) : message && emoji.links-- <= 0 ? clean(s)
    : <a key={`${key}-${i}`} class="hashtag" href={`#/feed?tag=${encodeURIComponent(s.slice(1).toLowerCase())}`} onClick={e => e.stopPropagation()}>{clean(s)}</a>)
}

/** An image link in a stranger's DM: nothing is fetched until it is tapped. */
export function TapImage({ src, dm = false }) {
  const [on, setOn] = useState(false)
  if (on) return dm ? <img class="note-media" src={src} alt="" referrerpolicy="no-referrer" />
    : <HeldMedia url={src} cls="text"><img src={src} alt="" referrerpolicy="no-referrer" /></HeldMedia>
  let host = ""
  try { host = new URL(src).host } catch {}
  return <button type="button" class="small tap-image" title={src} onClick={e => { e.stopPropagation(); setOn(true) }}>Show image{host ? ` from ${host}` : ""}</button>
}

function nostrRef(ref, key, depth, memoryOnly, trusted) {
  const q = parseRef(ref)
  // A NIP-29 group's naddr (kind 39000, what other clients share): its page here, with Join (one-tap join).
  if (q?.type === "addr" && q.kind === GROUP_KINDS.metadata) { const g = parseGroupRef(ref, groupRefOptions()); if (g.ref) return groupLinkNode({ ref: g.ref, code: "" }, key) }
  if (q?.type === "profile") return <Mention key={key} pubkey={q.pubkey} memoryOnly={memoryOnly} />
  if (q && depth < MAX_QUOTE_DEPTH) return <QuotedNote key={key} q={q} short={shortRef(ref)} depth={depth} memoryOnly={memoryOnly} trusted={trusted} />
  return <span key={key} class="mention">{shortRef(ref)}</span>
}

/** A Nostr link left in a message's text (net/message-refs.js): a name, or a group's page. */
function messageNode(r, key) {
  return r.q.type === "profile" ? <KnownMention key={key} pubkey={r.q.pubkey} /> : groupLinkNode({ ref: groupOf(r), code: "" }, key)
}
const groupOf = r => (r.kind === GROUP_KINDS.metadata && r.q.type === "addr" ? parseGroupRef(r.ref, groupRefOptions()).ref ?? null : null)
/** The link a card is for (none fetches anything until it is tapped): a post, not a person or a group; an invoice; audio. */
function cardRef(s) {
  const r = messageRef(s)
  if (r) return r.q.type !== "profile" && !isPlainPost(s) && !groupOf(r) ? r : null
  const inv = /^l/i.test(s) ? invoiceOf(s) : null, audio = inv ? null : audioLink(s)
  return inv ? { key: inv.invoice, label: "Lightning invoice", inv } : audio ? { key: audio.id, audio } : null
}
const messageCard = (r, pay) => r.inv ? <MessageInvoice key={cardKey(r)} {...r.inv} pay={pay} /> : r.audio ? <MessageAudio key={cardKey(r)} audio={r.audio} /> : <MessageCard key={cardKey(r)} r={r} />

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
 *  message stays a short npub, and opening the chat tells nobody's relay anything. Tapping either opens the profile. */
export function KnownMention({ pubkey }) {
  return knownMention(pubkey, useProfile(pubkey))
}

/** KnownMention's drawing, for a known profile `p` or none. Its custom emoji follow a message's rule: no picture is asked for. */
export function knownMention(pubkey, p) {
  if (!p?.name) return <a class="mention mention-stub" href={`#/profile/${pubkey}`} onClick={e => e.stopPropagation()}>{npubEncode(pubkey).slice(0, 12)}…</a>
  return <a class="mention" href={`#/profile/${pubkey}`} onClick={e => e.stopPropagation()}>@{heldEmojiNodes(p.name, heldPictures(p.emoji), "n")}</a>
}

// Drops trailing .,;:!? and any ")" without a matching "(" in the link, so "(see https://x.com/a)." links to https://x.com/a.
export function trimUrl(s) {
  let end = s.length, extra = null // extra: how many more ")" than "(" what is left has, counted once
  for (; end > 0; end--) {
    const last = s[end - 1]
    if (last === ")") {
      extra ??= s.split(")").length - s.split("(").length
      if (extra-- <= 0) break
    } else if (!".,;:!?".includes(last)) break
  }
  return s.slice(0, end)
}

function shortRef(ref) {
  if (/^[0-9a-f]{64}$/.test(ref)) ref = npubEncode(ref)
  return ref.slice(0, 12) + "…"
}
