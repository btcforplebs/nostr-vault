// What a bookmark is in a list of tags (NIP-51 kind 10003), as the iPhone reads it (Models/BookmarkList.swift): notes by
// `e`, articles and other addressable events by `a`, every other tag left alone.

/** The entry for an event: "a:<kind>:<pubkey>:<d>" for addressable kinds (an edited article stays bookmarked), else
 *  "e:<id>". */
export function entryFor(ev) {
  if (ev.kind >= 30000 && ev.kind < 40000) {
    const d = (ev.tags ?? []).find(t => t.length >= 2 && t[0] === "d")?.[1] ?? ""
    return `a:${ev.kind}:${String(ev.pubkey).toLowerCase()}:${d}`
  }
  return `e:${String(ev.id).toLowerCase()}`
}
/** A tag as an entry, or null for any other tag. */
export const entryOfTag = t => (Array.isArray(t) && t.length >= 2 && t[1] ? (t[0] === "e" ? `e:${t[1].toLowerCase()}` : t[0] === "a" ? `a:${t[1]}` : null) : null)
/** The tag that says `entry` and nothing else. */
export const tagOf = entry => (entry.startsWith("e:") ? ["e", entry.slice(2)] : ["a", entry.slice(2)])
/** The bookmarks in `tags`, newest first (NIP-51 appends at the end), each once. */
export function entries(tags = []) {
  const seen = new Set()
  return [...tags].reverse().map(entryOfTag).filter(e => e && !seen.has(e) && seen.add(e))
}
export const contains = (tags = [], entry) => tags.some(t => entryOfTag(t) === entry)
/** `tags` with `entry` added at the end (`on`) or every copy taken out; every other tag stays where it was. */
export function toggled(tags = [], entry, on) {
  if (on) return contains(tags, entry) ? tags : [...tags, tagOf(entry)]
  return tags.filter(t => entryOfTag(t) !== entry)
}
/** What a note's menu offers: "add", "remove", or "privately" (only in the private part: a plain
 *  Bookmark there would show it to everyone). Public wins when it is in both. */
export function menuState(publicTags, privateSet, entry) {
  if (contains(publicTags, entry)) return "remove"
  return privateSet.has(entry) ? "privately" : "add"
}
