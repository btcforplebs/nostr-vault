// A nostr: or nostrvault: link another app opened (NV for Linux: linux/native/desktop/nv_shell.py), as a page here. The
// window hands it over as #/open?link=<link>. Anything can make such a link, so it only ever picks a page to show: a
// profile, a post, a group's preview (its Join is still the user's tap) or a tab. No link signs, posts, follows, pairs or
// joins, whatever else it carries, and its relay hints are left out, so it can't pick a server for the vault to dial.
import { decode } from "nostr-tools/nip19"
import { parseGroupLink, groupPageHash } from "../net/group-link.js"
import { parseQuery } from "../net/search.js"
import { rememberNoteRef } from "../net/note-lookup.js"

const HOME = "#/feed"
/** nostrvault://<page>: the Apple app's names (Shared/NVDeepLink.swift). Its others start something, so they open the app only. */
const PAGES = { feed: HOME, mentions: "#/notifications", compose: "#/compose", dms: "#/messages", search: "#/wot?find=1", relay: "#/vault?sheet=dashboard", media: "#/vault/media", wallet: "#/wallet" }

/** The page a link names, or null for one this app has no page for. */
export function linkHash(link) {
  const s = String(link ?? "").trim()
  const own = /^nostrvault:\/{0,3}([a-z]+)(?:\/([0-9a-f]{64}))?\/?(?:[?#].*)?$/i.exec(s)
  if (own) {
    const page = own[1].toLowerCase()
    if (page === "note") return own[2] ? `#/thread/${own[2].toLowerCase()}` : null
    return page === "group" ? groupHash(s) : own[2] || !Object.hasOwn(PAGES, page) ? null : PAGES[page]
  }
  const ref = /^nostr:(?:\/\/)?([a-z0-9]+)\/?$/i.exec(s)?.[1]
  if (!ref) return null
  if (/^naddr1/i.test(ref)) return isGroup(ref) ? groupHash(ref) : null
  const q = parseQuery(ref)
  if (q.type === "profile") return `#/profile/${q.pubkey}`
  if (q.type !== "note") return null
  if (q.author) rememberNoteRef(q.id, { author: q.author })
  return `#/thread/${q.id}`
}

const groupHash = s => { const g = parseGroupLink(s); return g ? groupPageHash(g.ref, g.code) : null }
const isGroup = naddr => { try { return decode(naddr.toLowerCase()).data.kind === 39000 } catch { return false } }

/** "#/open?link=…" -> the page to show instead (the Feed for a link with none), or null for any other address. */
export function openLinkRedirect(hash = "") {
  const m = /^#\/?open(?:\?(.*))?$/.exec(hash)
  return m ? linkHash(new URLSearchParams(m[1] ?? "").get("link")) ?? HOME : null
}
