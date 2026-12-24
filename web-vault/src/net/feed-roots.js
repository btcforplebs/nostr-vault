// Thread starts, and parents of replies, the Feed asked for this page load, id -> { ev (null when nobody had it), at }. The Feed's thread cards
// draw them from here (FeedRows.jsx rootFetcher), and a thread that opens without its first post takes the card's copy.
// In memory only: /feed drops posts older than 8 days (haven-go/feed_prune_web.go).
export const roots = new Map()

/** The post a thread card holds for `id`, or null. It can be a reply itself: a parent the card pulled in. */
export const cardCopy = id => roots.get(id)?.ev ?? null
