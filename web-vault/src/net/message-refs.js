// The Nostr links in a message (one-to-one, private group, group chat): what counts as one, what it is called, and the
// screen it opens. Nothing here reads a relay. The words are the same on iPhone, Mac, Android and web.
//   - nostr:npub / nprofile / note / nevent / naddr, in any case, and the same codes with no "nostr:" (an "@" before
//     either goes with it);
//   - this app's own share links: https://nostrvault.app/p/<npub> and /thread/<nevent | note | naddr>.
import { decode } from "nostr-tools/nip19"
import { parseRef } from "./quotes.js"

// A BUD-10 blossom:<sha256>.<ext>?… link is one token too, so its query never reads as text (BlossomMedia).
// An htree://nhash1…/<name> link (Iris hashtree) is one token as well (HtreeMedia).
// A group's app link (nostrvault://group?ref=…) is one token too, so it opens the group (postGroupLink).
const LINKS = String.raw`https?:\/\/[^\s<>"]+|nostrvault:\/\/group\?[^\s<>"]+`
const FILES = String.raw`blossom:[0-9a-fA-F]{64}\.[A-Za-z0-9]{1,10}(?:\?[^\s<>"]*)?|htree:\/\/nhash1[02-9ac-hj-np-z]{20,}(?:\/[^\s<>"]*)?`
// A code on its own: not part of a word, a path or an address (npub1…@host, npub1….host).
const BARE = String.raw`(?<![A-Za-z0-9_/:.=?&#%+~@-])@?(?:npub|nprofile|note|nevent|naddr)1[02-9ac-hj-np-z]{20,}(?![A-Za-z0-9_@]|\.[A-Za-z0-9])`

/** The links in a post's text (NoteText). One capture group, so split() keeps them at the odd places. */
export const NOTE_TOKEN = new RegExp(`(${LINKS}|nostr:[a-z0-9]+|${FILES})`, "gi")
/** The links in a message: a post's, and codes with no "nostr:". */
export const MESSAGE_TOKEN = new RegExp(`(${LINKS}|@?nostr:[a-z0-9]+|${FILES}|${BARE})`, "gi")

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

// The kind a label needs, from the link itself. A note, or a nevent that names no kind, is a Post.
const LABELS = [
  ["Article", [30023, 30024]],
  ["Live stream", [30311]],
  ["Song", [36787, 31337]],
  ["Podcast", [54, 10154, 30054, 30055]],
  ["Listing", [30017, 30018, 30020, 30402, 30403]],
  ["Group", [39000]],
  ["Post", [1, 6, 11, 16, 20, 21, 22, 1063, 1068, 1111, 1222, 1244, 9802, 34235, 34236]],
]
const LISTS = new Set([10001, 10003, 10004, 10005, 10015, 10030, 30000, 30001, 30002, 30003, 30004, 30005, 30006, 30007, 30015, 30030, 30063, 30267, 39089, 39092])

/** What a link is called: Article, Live stream, Song, Podcast, List, Listing, Group, Post, else "Nostr link". */
export function kindLabel(kind) {
  if (kind == null) return "Post"
  if (LISTS.has(kind)) return "List"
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

/** [text, token, text, …] with the space around each card out, and a full stop or comma left alone after one. */
export function trimAroundCards(parts, isCard) {
  const out = parts.slice()
  for (let i = 1; i < out.length; i += 2) {
    if (!isCard(out[i])) continue
    out[i - 1] = out[i - 1].trimEnd()
    out[i + 1] = out[i + 1].replace(/^[.,;:!?]+(?=\s|$)/, "").trimStart()
  }
  return out
}
