// The client tag Nostr Vault adds to what it posts, as the iPhone (EventPublisher.appendClientTag) and Android
// (EventPublisher.kt) add it: kind 1 notes and NIP-22 comments only, never twice, and no setting turns it off. A
// follow list this app saves carries it too, in place of another app's (withOwnClientTag).
// The value names the platform the same way theirs do ("Nostr Vault on iOS", "… on Android").
import { COMMENT_KIND } from "./feed-kinds.js"

export const CLIENT_NAME = "Nostr Vault on Web"
export const LINUX_CLIENT_NAME = "Nostr Vault on Linux"
// The Linux desktop window (linux/native/desktop/nostr-vault-desktop) adds this to WebKit's user agent: the same web
// app, shown in that window, posts as "on Linux". A plain browser on Linux has no such word and stays "on Web".
export const LINUX_UA_MARK = "NostrVaultLinux"

/** The client name for the page's own user agent (read at each post, not once at load). */
export function clientName(ua = globalThis.navigator?.userAgent ?? "") {
  return new RegExp(`(^|\\s)${LINUX_UA_MARK}/`).test(String(ua)) ? LINUX_CLIENT_NAME : CLIENT_NAME
}

/** `tags` with ["client", <name>] added for a kind 1 or 1111 that has no client tag yet; otherwise `tags` as is. */
export function appendClientTag(tags, kind, name = clientName()) {
  if (kind !== 1 && kind !== COMMENT_KIND) return tags
  if (tags.some(t => t[0] === "client")) return tags
  return [...tags, ["client", name]]
}

/**
 * A follow list's (kind 3) `tags` with this app's client tag in place of any other app's: an edit made here kept the
 * "client" tag of the app that saved the list before, so a follow from the vault read as Amethyst's (user report,
 * 3.5.4 (185), 2027-01-02; Android ContactManager.withOwnClientTag, #4557). Ours goes where the first old one was,
 * else at the end; every other tag is kept as it is, in order.
 */
export function withOwnClientTag(tags, name = clientName()) {
  const at = tags.findIndex(t => t?.[0] === "client")
  const others = tags.filter(t => t?.[0] !== "client")
  const own = ["client", name]
  if (at < 0) return [...others, own]
  // Old client tags before `at` can't exist (it is the first), so `at` is still its place among `others`.
  return [...others.slice(0, at), own, ...others.slice(at)]
}
