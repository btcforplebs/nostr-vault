// Your podcast subscriptions as one NIP-51 kind 10054 (Audio plan B6; iPhone PodcastSubscriptionList.swift, Android
// PodcastSubscriptionList.kt). Items are an RSS feed (`["url", <feed>]`) or a NIP-F4 show by its own key
// (`["p", <hex>]`). Split the NIP-51 way: public tags anyone can read, private items NIP-44-encrypted to your own key in
// `content`. Private is the default (Logen 2026-12-01, call C); "Share my shows" moves every item into the public tags,
// and turning it off moves them back. Tags this app doesn't know stay where they were. Pure, so node tests load it.
//
// sub: { type: "feed", url } | { type: "show", pubkey }
// list: { publicItems, privateItems, otherPublic, otherPrivate }
import { httpUrl } from "./podcast-spam.js"

export const SUBSCRIPTIONS_KIND = 10054
const HEX64 = /^[0-9a-f]{64}$/

/** A pasted or listed link as a feed URL: http(s) with a host. `feed:`, `itpc:`, `pcast:` and `podcast:` links
 *  (podcast-app links to a feed) become https. -> url or null */
export function subscriptionFeedUrl(raw) {
  let s = String(raw ?? "").trim()
  const m = /^(feed|itpc|pcast|podcast):\/\//i.exec(s)
  if (m) s = "https://" + s.slice(m[0].length)
  else if (/^feed:/i.test(s)) s = s.slice(5)
  return httpUrl(s)
}

/** Two spellings of one feed (scheme or host case, a trailing slash) are one subscription. The path is the
 *  publisher's, so its case stays. */
export function feedKey(url) {
  const t = String(url ?? "").trim()
  const m = /^([a-z][a-z0-9+.-]*):\/\/([^/?#]*)(.*)$/i.exec(t)
  if (!m) return t.replace(/\/+$/, "")
  return `${m[1].toLowerCase()}://${m[2].toLowerCase()}${m[3]}`.replace(/\/+$/, "")
}

export const feedSub = url => ({ type: "feed", url })
export const showSub = pubkey => ({ type: "show", pubkey: String(pubkey).toLowerCase() })
export const subKey = s => (s.type === "feed" ? `url:${feedKey(s.url)}` : `p:${s.pubkey.toLowerCase()}`)
export const subTag = s => (s.type === "feed" ? ["url", s.url] : ["p", s.pubkey])

/** Reads a list item; null for any other tag. */
export function subFromTag(t) {
  if (!Array.isArray(t) || t.length < 2) return null
  if (t[0] === "url") { const u = subscriptionFeedUrl(t[1]); return u ? feedSub(u) : null }
  if (t[0] === "p") { const pk = String(t[1]).toLowerCase(); return HEX64.test(pk) ? showSub(pk) : null }
  return null
}

export const emptyList = () => ({ publicItems: [], privateItems: [], otherPublic: [], otherPrivate: [] })

/** `privateTags`: the decrypted content read as tags (privateTagsOf); null when the event has no private part. */
export function readList(tags, privateTags) {
  const list = emptyList(), seen = new Set()
  for (const t of tags ?? []) {
    const s = subFromTag(t)
    if (!s) list.otherPublic.push(t)
    else if (!seen.has(subKey(s))) { seen.add(subKey(s)); list.publicItems.push(s) }
  }
  for (const t of privateTags ?? []) {
    const s = subFromTag(t)
    if (!s) list.otherPrivate.push(t)
    else if (!seen.has(subKey(s))) { seen.add(subKey(s)); list.privateItems.push(s) }
  }
  return list
}

/** NIP-51's private part: a JSON array of tags. Empty text is no tags; anything else that isn't a tag array is null,
 *  so a write never replaces a private part it couldn't read. */
export function privateTagsOf(plaintext) {
  const t = String(plaintext ?? "").trim()
  if (!t) return []
  try {
    const a = JSON.parse(t)
    if (!Array.isArray(a) || !a.every(tag => Array.isArray(tag) && tag.every(v => typeof v === "string"))) return null
    return a
  } catch { return null }
}

/** Public first, then private. */
export const allSubs = list => [...list.publicItems, ...list.privateItems]
export const hasSub = (list, s) => allSubs(list).some(x => subKey(x) === subKey(s))
export const isEmptyList = list => !list.publicItems.length && !list.privateItems.length

/** Whether "Share my shows" is on. Any public item means shows are visible (say a list another app made public). An
 *  empty list has nothing to show; the browser's last choice stands. */
export const isShared = (list, whenEmpty) => (list.publicItems.length ? true : list.privateItems.length ? false : !!whenEmpty)

export const publicTagsOf = list => [...list.otherPublic, ...list.publicItems.map(subTag)]
export const privateTagListOf = list => [...list.otherPrivate, ...list.privateItems.map(subTag)]

/**
 * What a write publishes after a change, built on the newest list. change: { add: sub } | { remove: sub } |
 * { share: bool }. -> { list, shared, keepContent } where keepContent is true when the private part didn't change, so
 * the old ciphertext goes back as it was.
 */
export function editList(tags, privateTags, change, shareWhenEmpty) {
  let list = readList(tags, privateTags)
  const before = JSON.stringify(privateTagListOf(list))
  let shared = isShared(list, shareWhenEmpty)
  if (change.add) {
    if (!hasSub(list, change.add)) list = shared ? { ...list, publicItems: [...list.publicItems, change.add] } : { ...list, privateItems: [...list.privateItems, change.add] }
  } else if (change.remove) {
    const k = subKey(change.remove)
    list = { ...list, publicItems: list.publicItems.filter(s => subKey(s) !== k), privateItems: list.privateItems.filter(s => subKey(s) !== k) }
  } else if ("share" in change) {
    shared = !!change.share
    const all = allSubs(list)
    list = shared ? { ...list, publicItems: all, privateItems: [] } : { ...list, publicItems: [], privateItems: all }
  }
  return { list, shared, keepContent: JSON.stringify(privateTagListOf(list)) === before }
}
