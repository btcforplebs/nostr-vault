// The kinds New Post writes and their addresses, without the switch's look (ComposeKinds.jsx), so the tab bar's Post
// fan (components/PostFan.jsx) can name them without pulling Compose's stylesheet into the first paint.
export const COMPOSE_TYPES = [["note", "Note"], ["article", "Article"], ["recipe", "Recipe"], ["poll", "Poll"], ["highlight", "Highlight"]]

// A listing (Sell something) and a diVine open from their own feeds (Marketplace, diVines), as the iPhone's do, so they
// aren't New Post kinds above.
const TYPES = new Set([...COMPOSE_TYPES.map(([t]) => t), "listing", "divine"])

/** "#/compose?type=article" -> "article"; anything else (a bare #/compose, a reply, a quote) is a note. A Relays-feed
 *  post's address also carries its relays ("#/compose?type=poll&relays=…", net/relays-feed.js composeRelays). */
export function composeType(hash = globalThis.location?.hash ?? "") {
  const m = /^#\/?compose\?type=([a-z]+)(?:&relays=[^&]*)?$/.exec(hash)
  return m && TYPES.has(m[1]) ? m[1] : "note"
}
export const composeHref = type => (type === "note" ? "#/compose" : `#/compose?type=${type}`)
