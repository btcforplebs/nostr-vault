// One note on one line, as on the iPhone (CondensedNoteLine): avatar, name, time, a few lines of plain text, a link
// chip that opens its first link without opening the line, and a thumbnail of its first photo or video. A repost shows the note it carries, with who reposted it, which opens
// their profile (#4007).
// `depth` (0 for a root) indents a reply inside a thread card under a rail, and narrows it. With `onOpen` a click
// opens the line in place, as the iPhone's first tap does; without it a click opens the thread.
import { decode } from "nostr-tools/nip19"
import { AvatarMenu } from "./AuthorQuickMenu.jsx"
import { AuthorName, Undeleted } from "./NoteCard.jsx"
import { Mention } from "./NoteText.jsx"
import { useBlocked, useQuote } from "./QuotedNote.jsx"
import { hiddenWhy, repostState } from "../net/blocks.js"
import { repostHiddenText } from "./HiddenPost.jsx"
import { Badges } from "./Badges.jsx"
import { ago } from "./time.js"
import { mediaType, mediaUrls, tileNote } from "../net/media.js"
import { meshAway, meshHost } from "../net/mesh-host.js"
import { imageItem } from "../net/note-media.js"
import { MediaImage } from "./MediaImage.jsx"
import { PHOTO_CAP_BYTES, useSmallSrc } from "./small-image.js"
import { BigPhotoThumb } from "./BigPhotoTile.jsx"
import { imetaPreview } from "./grid-thumb.js"
import { ThumbOpen, thumbOpens } from "../desktop/ThumbOpen.jsx"
import { gateIds } from "../net/actions.js"
import { rememberNote } from "../desktop/noteIndex.js"
import { replyRefs, repostedId } from "../net/thread.js"
import { displayTitle } from "../readers/longform.js"
import { groupLinksInText, groupPageHash, postGroupLink } from "../net/group-link.js"
import { PlainRefLink } from "./PlainRefLink.jsx"
import { PLAIN_POST, plainCode, shortCode } from "../net/plain-post.js"
import { groupRefOptions } from "../net/groups.js"
import { canonicalId } from "../net/group-ref.js"

const URL_RE = /https?:\/\/[^\s<>"]+|nostrvault:\/\/group\?[^\s<>"]+/gi
const NOSTR_RE = new RegExp(`nostr:(?:npub|nprofile|note|nevent|naddr)1[a-z0-9]+|${PLAIN_POST}`, "gi")

/** The text as one plain paragraph: links and media URLs out (media shows as the thumbnail), nostr: refs shortened. A
 *  .fips link stays in it as text (net/mesh-host.js). */
export function plainText(content) {
  return textParts(content).map(p => typeof p === "string" ? p : p.code ? shortCode(p.code) : "@…").join("").replace(/\s+/g, " ").trim()
}

/** The plain paragraph as strings and { pubkey } for each @mention, so a line can show the name (the iPhone's
 *  resolveMentionsPlainText). A post's code
 *  without nostr: is a { code }, drawn as a short link. Quoted notes and links drop out: the header's quote mark and the link chip say so. */
export function textParts(content) {
  const text = String(content ?? "").replace(URL_RE, u => meshHost(u) && (meshAway(u) || !mediaType(u)) ? u : "").replace(/\s+/g, " ").trim()
  const parts = []
  let at = 0
  for (const m of text.matchAll(NOSTR_RE)) {
    parts.push(text.slice(at, m.index))
    at = m.index + m[0].length
    if (!/^nostr:/i.test(m[0])) { const code = plainCode(m[0]); parts.push(code ? { code } : m[0]); continue }
    const pk = mentionPubkey(m[0])
    if (pk !== null) parts.push({ pubkey: pk })
  }
  parts.push(text.slice(at))
  const out = parts.filter(p => p !== "")
  if (typeof out[0] === "string") out[0] = out[0].trimStart()
  if (typeof out.at(-1) === "string") out[out.length - 1] = out.at(-1).trimEnd()
  return out.filter(p => p !== "")
}

// "" for an npub that doesn't decode: still an @, with no name to show.
function mentionPubkey(ref) {
  if (!/^nostr:(npub|nprofile)/i.test(ref)) return null
  try {
    const d = decode(ref.slice(6).toLowerCase())
    return d.type === "npub" ? d.data : d.data.pubkey
  } catch { return "" }
}

/** Links in the text that aren't media, once each: the condensed stand-in for link cards. */
export function linkUrls(note) {
  const urls = (String(note.content ?? "").match(URL_RE) ?? []).map(u => u.replace(/[.,;:!?)]+$/, ""))
  return [...new Set(urls)].filter(u => /^https?:/i.test(u) && !mediaType(u) && !meshHost(u) && !postGroupLink(u, groupRefOptions()))
}

export const domainOf = url => { try { return new URL(url).hostname.replace(/^www\./, "") } catch { return url } }

/** It quotes another note: a q tag, or a nostr:note / nevent in its text (the full card's Quote). */
export const quotes = note => (note.tags ?? []).some(t => t[0] === "q") || /nostr:(note|nevent)1/i.test(note.content ?? "")

export { fromNostrVault } from "./Badges.jsx"

/** Gone at once when this account deletes it, as a full card is (NoteCard Undeleted). */
export function CondensedNote(props) {
  return <Undeleted ids={gateIds(props.event)}><Line {...props} /></Undeleted>
}

function Line(props) {
  const { event } = props
  const inner = tileNote(event)
  // A bare repost carries only the e tag: show the note it points at once it lands, as the full card does.
  if (event.kind === 6 && !inner && repostedId(event)) return <BareRepost {...props} id={repostedId(event)} />
  return <Row {...props} note={inner ?? event} />
}

const NOTE_ONLY = new Set([1])
const PLACEHOLDER = { loading: "Loading the reposted note…", missing: "The reposted note is unavailable", blocked: "Repost of someone you blocked" }
function BareRepost(props) {
  const blocked = useBlocked(), ev = useQuote({ type: "note", id: props.id, relays: [] }, true), state = repostState(ev, NOTE_ONLY, blocked)
  if (state === "note") return <Row {...props} note={ev} />
  return <Row {...props} note={props.event} placeholder={state === "blocked" ? repostHiddenText(hiddenWhy(ev, blocked)) : PLACEHOLDER[state]} />
}

function Row({ event, note, placeholder, depth = 0, lines, onOpen }) {
  const reposter = event.kind === 6 ? event.pubkey : null
  if (!placeholder) rememberNote(note)
  const media = placeholder ? [] : mediaUrls(note)
  const links = placeholder ? [] : linkUrls(note)
  // A group link (the site's /g/ page, the app link, a kind 39000 naddr): its own chip, opening the group's preview here.
  const group = placeholder ? null : groupLinksInText(note.content, groupRefOptions())[0] ?? null
  const parts = placeholder ? [placeholder] : note.kind === 30023 ? [displayTitle(note)] : textParts(note.content)
  const root = depth === 0
  const go = onOpen && !placeholder ? tap(note.id, () => onOpen(note)) : open(note.id)
  return (
    <div class={`condensed${root ? " root" : " reply"}`} data-note-id={note.id}
      style={depth ? `--indent: ${Math.min(depth, 4) * 14}px` : undefined} role="button" tabIndex={0}
      aria-label={label(note, depth)} onClick={go} onAuxClick={open(note.id)} onKeyDown={e => { if (e.key === "Enter") go(e) }}>
      {depth > 0 && <span class="condensed-rail" aria-hidden="true" />}
      <span class="condensed-avatar"><AvatarMenu pubkey={note.pubkey} size={root ? 32 : 26} /></span>
      <div class="condensed-main">
        <div class="condensed-head">
          <a class="condensed-name" href={`#/profile/${note.pubkey}`}><AuthorName pubkey={note.pubkey} /></a>
          <Badges pubkey={note.pubkey} note={note} />
          <time datetime={new Date(note.created_at * 1000).toISOString()} title={new Date(note.created_at * 1000).toLocaleString()}>· {ago(note.created_at)}</time>
          <span class="condensed-marks">
            {root && note.kind === 1 && replyRefs(note).parent && <Mark kind="reply" />}
            {reposter && <a class="condensed-repost" href={`#/profile/${reposter}`} title="Reposted by"><Mark kind="repost" /><AuthorName pubkey={reposter} /></a>}
            {!placeholder && quotes(note) && <Mark kind="quote" />}
            {KIND_MARK[note.kind] && <Mark kind={KIND_MARK[note.kind]} />}
          </span>
        </div>
        {parts.length > 0 && <p class={`condensed-text${placeholder ? " muted" : ""}`} style={`-webkit-line-clamp: ${lines ?? 3}`}>
          {parts.map((p, i) => typeof p === "string" ? p : p.code ? <PlainRefLink key={i} token={p.code} /> : p.pubkey ? <Mention key={i} pubkey={p.pubkey} memoryOnly /> : <span key={i} class="mention">@…</span>)}
        </p>}
        {!parts.length && !media.length && !links.length && !group && <p class="condensed-text muted">(no text)</p>}
        {links.length > 0 && <a class="condensed-link" href={links[0]} target="_blank" rel="noopener noreferrer" title={links.join("\n")}
          onClick={e => e.stopPropagation()}><LinkIcon />{domainOf(links[0])}{links.length > 1 && <b>+{links.length - 1}</b>}</a>}
        {group && <a class="condensed-link condensed-group group-link" href={groupPageHash(group.ref, group.code)}
          onClick={e => e.stopPropagation()}><LinkIcon />Group {canonicalId(group.ref)}</a>}
      </div>
      {media.length > 0 && <Thumb url={media[0]} note={note} more={media.length - 1} big={root} media={media} />}
    </div>
  )
}

// An article, highlight or poll says so, as CondensedNoteLine.kindMarker does.
const KIND_MARK = { 30023: "article", 9802: "highlight", 1068: "poll" }
const MARKS = {
  reply: ["Reply", "M10 4 3 11l7 7v-4.2c5 0 8.4 1.6 11 5.2-1-5-4-10-11-11V4z", true],
  repost: ["Repost", "M17 2l4 4-4 4M3 11V9a3 3 0 0 1 3-3h15M7 22l-4-4 4-4M21 13v2a3 3 0 0 1-3 3H3", false],
  article: ["Article", "M6 3h8l4 4v14H6zM14 3v4h4M9 12h6M9 16h6", false],
  highlight: ["Highlight", "M15 4l5 5-9 9H6v-5zM4 21h7", false],
  poll: ["Poll", "M4 20V10M10 20V4M16 20v-7M22 20H2", false],
  quote: ["Quote", "M14 15c3.5-1 5-3.5 5-7.5V6h-5v5h3M5 15c3.5-1 5-3.5 5-7.5V6H5v5h3", false],
}
/** The iPhone's glyphs on the right of a line's header: it is a reply, a repost, a quote. */
function Mark({ kind }) {
  const [name, d, filled] = MARKS[kind]
  return (
    <svg class={`condensed-mark ${kind}`} viewBox="0 0 24 24" width="10" height="10" role="img" aria-label={name}
      fill={filled ? "currentColor" : "none"} stroke={filled ? "none" : "currentColor"} stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d={d} /></svg>
  )
}

const LinkIcon = () => (
  <svg viewBox="0 0 24 24" width="9" height="9" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" aria-hidden="true">
    <path d="M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1" />
  </svg>
)

function label(note, depth) {
  return [depth ? `Reply, level ${depth}` : "Note", plainText(note.content).slice(0, 120)].filter(Boolean).join(": ")
}

// A photo whose server lost it, or a .fips one, comes from the author's mesh vault (MediaImage), as in the note.
// The whole photo at its own shape in the top right of the square, not a cropped square (Logen 11-01; iOS
// CondensedMediaThumbnail); the +N badge sits on the photo. On a wide window a click on the photo opens it full size
// (desktop/ThumbOpen.jsx); on a phone the row's tap opens the thread, as on the iPhone.
export function Thumb({ url, note, more, big, media = [url] }) {
  const video = mediaType(url) === "video"
  if (!video && thumbOpens()) return <ThumbOpen media={media} note={note} more={more} big={big} />
  return (
    <span class={`condensed-thumb${big ? " big" : ""}`} aria-hidden="true">
      {video ? <span class="condensed-play">▶</span> : (
        <span class="condensed-pic">
          <ThumbPicture item={imageItem(url, note.tags)} tags={note.tags} author={note.pubkey} size={big ? 80 : 56} />
          {more > 0 && <span class="condensed-more">+{more}</span>}
        </span>
      )}
      {video && more > 0 && <span class="condensed-more">+{more}</span>}
    </span>
  )
}

/** The photo drawn at the thumb's size, a GIF as a still that plays on hover (small-image.js). */
export function ThumbPicture({ item, tags, author, size }) {
  // Over the feed's 1 MB cap: the size in a square, nothing downloaded (the thread's card has the tap-to-load tile).
  const said = imetaPreview(item.url, tags).size
  const small = useSmallSrc(said > PHOTO_CAP_BYTES ? null : item.url, { box: { w: size, h: size }, fit: "contain", maxBytes: PHOTO_CAP_BYTES })
  if (said > PHOTO_CAP_BYTES) return <BigPhotoThumb size={said} px={size} />
  if (small.ready && small.tooBig != null) return <BigPhotoThumb size={small.tooBig} px={size} />
  if (!small.ready) return <span ref={small.ref} style={{ display: "block", width: size, height: size }} />
  return <MediaImage item={small.src === item.url ? item : { ...item, url: small.src }} author={author} loading="lazy" onError={e => e.currentTarget.classList.add("failed")} {...small.hover} />
}

// A click on the line runs `fn`; a link or button stays with itself; ⌘/Ctrl-click still opens the thread in a new tab.
const tap = (id, fn) => e => {
  if (e.target.closest("a, button")) return
  if (e.metaKey || e.ctrlKey) return open(id)(e)
  fn()
}

// As a card's: a click opens the thread, a link or button stays with itself, ⌘/Ctrl or middle-click opens a new tab.
const open = id => e => {
  if (e.target.closest("a, button")) return
  if (e.type === "auxclick" && e.button !== 1) return
  if (e.metaKey || e.ctrlKey || e.button === 1) { globalThis.open(`#/thread/${id}`, "_blank", "noopener"); return }
  location.hash = `#/thread/${id}`
}
