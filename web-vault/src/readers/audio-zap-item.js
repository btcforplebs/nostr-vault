// What an Audio zap is about (Audio plan B8; iPhone AudioZapItem.swift, Android data/audio/AudioZapItem.kt): the song
// or podcast item the zap names next to the person it pays, so clients that count zaps per item can find it.
// - Song on Nostr: ["a", "kind:pubkey:d"] (NIP-57 allows a).
// - Podcast show/episode: NIP-73 ["i", "podcast:item:guid:…", hint] + ["k", "podcast:item:guid"] (what Fountain sends;
//   receivers ignore tags they don't know).
// - A comment's zap also names the comment with `e` (the zap's note id).
// A Wavlake catalog song has no Nostr address, so its zap names only the artist.

/** -> { target, commentId, tags, pendingItem }. `target`: audio-comments.js trackTarget / podcastTarget. */
export function audioZapItem(target = null, commentId = null) {
  const tags = !target ? []
    : target.type === "track" ? [["a", target.value]]
    : [target.hint ? ["i", target.value, target.hint] : ["i", target.value], ["k", target.kindValue]]
  return {
    target, commentId: commentId || null, tags,
    // The key that keeps a second tap from paying twice for the same thing: the comment, else the item.
    pendingItem: commentId ? null : target ? `${target.tagName}:${target.value}` : null,
  }
}

/** The item tags after the request's own `p`/`relays`/`amount`/`e`/`a`: never a tag it already has. */
export function withItemTags(tags, itemTags = []) {
  if (!itemTags.length) return tags
  const have = new Set(tags.filter(t => t.length > 1).map(t => `${t[0]}\u0000${t[1]}`))
  const extra = itemTags.filter(t => t.length > 1 && !have.has(`${t[0]}\u0000${t[1]}`) && have.add(`${t[0]}\u0000${t[1]}`))
  const at = tags.findIndex(t => t[0] === "lnurl")
  return at < 0 ? [...tags, ...extra] : [...tags.slice(0, at), ...extra, ...tags.slice(at)]
}
