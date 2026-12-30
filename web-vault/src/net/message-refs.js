// The Nostr links in a message (one-to-one, private group, group chat): what counts as one, what it is called, and the
// screen it opens. Nothing here reads a relay. The words are the same on iPhone, Mac, Android and web.
//   - nostr:npub / nprofile / note / nevent / naddr, in any case, and the same codes with no "nostr:" (an "@" before
//     either goes with it). A post's code without it is a short link, not a card (components/PlainRefLink.jsx);
//   - this app's own share links: https://nostrvault.app/p/<npub> and /thread/<nevent | note | naddr>.
import { decode } from "nostr-tools/nip19"
import { parseRef, quoteKey } from "./quotes.js"
import { PLAIN_POST, bareCode, isPlainPost } from "./plain-post.js"
import { splitFiles } from "./dm-file.js"
import { CASHU, INVOICE } from "./message-money.js"

// A BUD-10 blossom:<sha256>.<ext>?… link is one token too, so its query never reads as text (BlossomMedia).
// An htree://nhash1…/<name> link (Iris hashtree) is one token as well (HtreeMedia).
// A group's app link (nostrvault://group?ref=…) is one token too, so it opens the group (postGroupLink).
const LINKS = String.raw`https?:\/\/[^\s<>"]+|nostrvault:\/\/group\?[^\s<>"]+`
const FILES = String.raw`blossom:[0-9a-fA-F]{64}\.[A-Za-z0-9]{1,10}(?:\?[^\s<>"]*)?|htree:\/\/nhash1[02-9ac-hj-np-z]{20,}(?:\/[^\s<>"]*)?`
const BARE = bareCode("npub|nprofile|note|nevent|naddr")

/** The links in a post's text (NoteText). One capture group, so split() keeps them at the odd places. */
export const NOTE_TOKEN = new RegExp(`(${LINKS}|nostr:[a-z0-9]+|${FILES}|${PLAIN_POST})`, "gi")
/** The links in a message: a post's, codes with no "nostr:", files, invoices and Cashu tokens. */
const MESSAGE_TOKEN = new RegExp(`(${LINKS}|@?nostr:[a-z0-9]+|${FILES}|${BARE}|${INVOICE}|${CASHU})`, "gi")

/** A message -> [text, token, text, …]. Its files are found first, so nothing typed against one can break it up. */
export function messageParts(text) {
  const out = [""]
  splitFiles(String(text)).forEach((s, i) => {
    if (i % 2) return out.push(s, "")
    const [first, ...rest] = s.split(MESSAGE_TOKEN)
    out[out.length - 1] += first
    out.push(...rest)
  })
  return out
}

const GROUP = 39000 // its code is a group's page, framed or not
/** The posts a text names with no "nostr:", as codes, once each (PlainRefBar.jsx). One that doesn't read isn't one. */
export function plainPosts(text) {
  const out = new Set()
  String(text ?? "").split(NOTE_TOKEN).forEach((s, i) => {
    const r = i % 2 && isPlainPost(s) ? messageRef(s) : null
    if (r && r.kind !== GROUP) out.add(r.ref)
  })
  return [...out]
}
/** `text` with "nostr:" in front of `code` wherever it stands plain, so it is drawn as the post. */
export const showPost = (text, code) => text.split(NOTE_TOKEN).map((s, i) => (i % 2 && isPlainPost(s) && s.replace(/^@/, "").toLowerCase() === code ? `nostr:${code}` : s)).join("")

const OWN_HOSTS = new Set(["nostrvault.app", "www.nostrvault.app"])

/** The code inside one of this app's own share links, or "". */
function sharedCode(url) {
  try {
    const u = new URL(url)
    if (!/^https?:$/.test(u.protocol) || !OWN_HOSTS.has(u.host.toLowerCase())) return ""
    const m = /^\/(p|thread)\/([a-z0-9]+)\/?$/i.exec(u.pathname)
    if (!m) return ""
    const code = m[2].toLowerCase()
    return (m[1].toLowerCase() === "p" ? /^(npub|nprofile)1/ : /^(note|nevent|naddr)1/).test(code) ? code : ""
  } catch { return "" }
}

/** What a MESSAGE_TOKEN names: { ref (the code, lower case), q (quotes.js parseRef), kind (a nevent's or naddr's, else
 *  null) }, or null when it isn't a Nostr link or doesn't read. */
export function messageRef(token) {
  const s = String(token ?? "")
  const ref = /^https?:/i.test(s) ? sharedCode(s) : s.replace(/^@/, "").replace(/^nostr:/i, "").toLowerCase()
  if (!/^(npub|nprofile|note|nevent|naddr)1/.test(ref)) return null
  const q = parseRef(ref)
  return q && { ref, q, kind: q.kind ?? neventKind(ref) }
}
const neventKind = ref => (ref.startsWith("nevent1") ? decode(ref).data.kind ?? null : null)

// The kind a label needs, from the link itself. A note, or a nevent that names no kind, is a Post. The same kinds in
// every app.
const LABELS = [
  ["Article", [30023, 30024]],
  ["Live stream", [30311]],
  ["Song", [36787, 31337]],
  ["Podcast", [30054]],
  ["List", [30000, 30001, 30002, 30003, 30004, 30005, 30006, 30007, 30015, 30030, 34139, 39089, 39092]],
  ["Listing", [30018, 30020, 30402, 30403]],
  ["Group", [39000]],
  ["Post", [1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236]],
]

/** What a link is called: Article, Live stream, Song, Podcast, List, Listing, Group, Post, else "Nostr link". */
export function kindLabel(kind) {
  if (kind == null) return "Post"
  return LABELS.find(([, kinds]) => kinds.includes(kind))?.[0] ?? "Nostr link"
}
export const refLabel = r => kindLabel(r.kind)

/** A reply from another app may start with the code of the message it answers ("nostr:nevent1…"), which the quote
 *  above it already shows: the text without it. `parentId`: the message this one replies to (none: unchanged). */
export function withoutReplyCode(text, parentId) {
  const s = String(text ?? "")
  if (!parentId) return s
  const m = /^\s*(nostr:(?:note|nevent)1[02-9ac-hj-np-z]+)\s*/i.exec(s)
  const r = m && messageRef(m[1])
  if (r?.q.type !== "note" || r.q.id !== parentId) return s
  return s.slice(m[0].length) || s
}

/** Cards drawn under one message at most. A link past them shows as its label in the text (audio: stays a link). */
export const MAX_CARDS = 10
/** Links in one message that can be tapped. The ones after them are words. The same in every app. */
export const MAX_LINKS = 200

/** [text, token, text, …] with each link that gets a card taken out, and a full stop or comma right after it. `cardOf`:
 *  a token's messageRef when it is one a card is for, or { key, label } for one that isn't a post (no label: it stays a
 *  link past the last card), else null. The same post twice is one card.
 *  -> { parts, cards: [what cardOf gave] } */
export function takeCards(parts, cardOf) {
  const cards = new Map(), out = [parts[0]]
  for (let i = 1; i < parts.length; i += 2) {
    const r = cardOf(parts[i]), key = r && cardKey(r), after = parts[i + 1]
    if (r && !cards.has(key) && cards.size < MAX_CARDS) cards.set(key, r)
    const label = r && (r.q ? refLabel(r) : r.label)
    if (!r || (!cards.has(key) && !label)) out.push(parts[i], after)
    else if (!cards.has(key)) out[out.length - 1] += label + after
    else out[out.length - 1] = closeGap(out.at(-1), after.replace(/^[.,]+(?=\s|$)/, ""))
  }
  if (cards.size) { out[0] = out[0].trimStart(); out[out.length - 1] = out.at(-1).trimEnd() }
  return { parts: out, cards: [...cards.values()] }
}
/** What tells one card from another. */
export const cardKey = r => r.key ?? quoteKey(r.q)
/** The words either side of a link that left: one space between them, or a line break where there was one. */
function closeGap(a, b) {
  const l = a.trimEnd(), r = b.trimStart(), gap = a.slice(l.length) + b.slice(0, b.length - r.length)
  return l + (gap.includes("\n") ? "\n" : gap && " ") + r
}
