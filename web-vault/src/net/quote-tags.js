// The NIP-18 tags for the posts a note's text shows (nostr:note / nevent / naddr): a `q` for each and a `p` for its
// author, so they are told, as the iPhone and Android add them. A code without "nostr:" is only a link: no tag.
import { getQuote, parseRef, quoteKey } from "./quotes.js"
import { NOTE_TOKEN } from "./message-refs.js"

const GROUP = 39000 // a group is a link, not a quote

/** `existing`: the note's tags so far; what they already quote or tag isn't added again. -> [tag] */
export function shownPostTags(content, existing = []) {
  const has = (name, v) => existing.concat(out).some(t => t[0] === name && t[1] === v), out = []
  String(content ?? "").split(NOTE_TOKEN).forEach((s, i) => {
    if (i % 2 === 0 || !/^nostr:/i.test(s)) return
    const q = parseRef(s.slice(6).toLowerCase())
    if (!q || q.type === "profile" || q.kind === GROUP) return
    const key = quoteKey(q), author = getQuote(key)?.pubkey ?? q.pubkey ?? q.author
    if (has("q", key)) return
    out.push(["q", key, q.relays[0] ?? "", ...(author ? [author] : [])])
    if (author && !has("p", author)) out.push(["p", author])
  })
  return out
}
