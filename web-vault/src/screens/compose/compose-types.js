// The kinds New Post writes and their addresses, without the switch's look (ComposeKinds.jsx), so the tab bar's Post
// fan (components/PostFan.jsx) can name them without pulling Compose's stylesheet into the first paint.
export const COMPOSE_TYPES = [["note", "Note"], ["article", "Article"], ["recipe", "Recipe"], ["poll", "Poll"], ["highlight", "Highlight"]]

// A listing (Sell something) opens from its own feed (Marketplace), as the iPhone's does, so it isn't a New Post kind above.
const TYPES = new Set([...COMPOSE_TYPES.map(([t]) => t), "listing"])

/** "#/compose?type=article" -> "article"; anything else (a bare #/compose, a reply, a quote) is a note. A Relays-feed
 *  post's address also carries its relays ("#/compose?type=poll&relays=…", net/relays-feed.js composeRelays). */
export function composeType(hash = globalThis.location?.hash ?? "") {
  const m = /^#\/?compose\?type=([a-z]+)(?:&relays=[^&]*)?$/.exec(hash)
  return m && TYPES.has(m[1]) ? m[1] : "note"
}
export const composeHref = type => (type === "note" ? "#/compose" : `#/compose?type=${type}`)
