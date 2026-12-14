// Desktop routing (OUTBOX design NV_WEB_VAULT_DESKTOP_DESIGN.md §1): the open note and the open conversation live in
// the address as ?note=<id> and ?dm=<pubkey> on the list screen they were opened from, so Back steps through what you
// read and a link can be shared. The phone's own routes (#/thread/<id>, #/dm/<pubkey>) keep working both ways: on a
// wide window they are rewritten to the list screen, on a phone the list address is rewritten back to them.

/** Window widths (§1). Under `single` is the phone layout, unchanged. */
export const WIDTHS = { single: 760, rail: 1024, full: 1280 }

/** "phone" | "single" (rail + one column) | "rail" (rail + list + note) | "full" (sidebar + list + note). */
export function deskModeFor(width) {
  if (width >= WIDTHS.full) return "full"
  if (width >= WIDTHS.rail) return "rail"
  if (width >= WIDTHS.single) return "single"
  return "phone"
}

/** Screens with a list that a note, conversation or person opens over. WoT, the Dashboard (relay) and Settings (with
 *  Accounts and Wallet) are pages of their own. */
export const SPLIT = new Set(["feed", "profile", "vault", "messages", "notifications", "bookmarks", "emoji"])
export const FULL = new Set(["wot", "relay", "devices", "settings", "accounts", "wallet", "apps", "song", "show", "episode"])

import { isPeerId } from "../net/dm-room.js"
import { threadHash } from "../net/thread-link.js"

const HEX = /^[0-9a-f]{64}$/
const safeDecode = s => { try { return decodeURIComponent(s) } catch { return "" } }

/** "#/vault/notes?note=x" -> { route: "vault", arg: "notes", path: "vault/notes", params } */
export function parseHash(hash = "") {
  const h = hash.replace(/^#\/?/, "")
  const i = h.indexOf("?")
  const path = i < 0 ? h : h.slice(0, i)
  const [route = "", arg = ""] = path.split("/")
  return { route, arg, path, params: new URLSearchParams(i < 0 ? "" : h.slice(i + 1)) }
}

/** The same address with `key` set to `value`, or removed when `value` is null. */
export function withParam(hash, key, value) {
  const { path, params } = parseHash(hash)
  if (value == null) params.delete(key)
  else params.set(key, value)
  const q = params.toString()
  return `#/${path}${q ? `?${q}` : ""}`
}

/** Is this address a list screen (one a note can be opened beside)? */
export const isListHash = hash => SPLIT.has(parseHash(hash).route)

/** On a wide window: the address to show instead of `hash`, or null to keep it. `lastList` is the list screen the
 *  user was on; a thread link opens beside it (cold, with none: beside the Feed). */
export function deskRedirect(hash, lastList) {
  const { route, arg, params } = parseHash(hash)
  // Messages shows a conversation beside its list, never a note: a note opened from there opens beside the Feed (it
  // used to become #/messages?note=, which showed nothing; bug hunt 2026-11-05 #8).
  const beside = lastList && isListHash(lastList) && parseHash(lastList).route !== "messages" ? lastList : "#/feed"
  // A repost's reposter (?by=) goes along, for the thread beside the list to say who reposted it.
  if (route === "thread" && HEX.test(arg)) return withParam(withParam(beside, "note", arg), "by", HEX.test(params.get("by") ?? "") ? params.get("by") : null)
  // Opened from Requests: it stays the list beside the conversation.
  // A link's ?text= (Message seller) goes along, for the napplet to type in (B9; it used to be dropped here).
  // A group's chat (groups W2) opens beside Messages too.
  if (route === "group" && arg) { try { return withParam(withParam("#/messages", "group", decodeURIComponent(arg)), "code", params.get("code") || null) } catch { return null } }
  if (route === "dm" && isPeerId(safeDecode(arg))) return withParam(withParam(parseHash(lastList ?? "").path === "messages/requests" ? lastList : "#/messages", "dm", safeDecode(arg)), "text", params.get("text") || null)
  return null
}

/** On a phone: the phone's own address for a desktop one that has a note or conversation open, or null. */
export function phoneRedirect(hash) {
  const { params } = parseHash(hash)
  const note = params.get("note"), dm = params.get("dm"), group = params.get("group")
  if (note && HEX.test(note)) return threadHash(note, params.get("by"))
  if (group) return `#/group/${encodeURIComponent(group)}${params.get("code") ? `?code=${encodeURIComponent(params.get("code"))}` : ""}`
  if (dm && isPeerId(dm)) return `#/dm/${dm}${params.get("text") ? `?text=${encodeURIComponent(params.get("text"))}` : ""}`
  return null
}

/** The WoT page with its global search open (Search left the tab bar and rail, Logen 12-02): the "/" key, and an old
 *  #/search link. */
export const WOT_FIND_HASH = "#/wot?find=1"
/** An old #/search address (a bookmark, a link) -> the WoT page's search, or null for any other address. */
export const searchRedirect = hash => (parseHash(hash).route === "search" ? WOT_FIND_HASH : null)

/** The sidebar row a screen lights. Someone else's profile lights WoT, where people are found (Logen 12-02). */
export function sideOf(route, otherProfile = false) {
  if (otherProfile) return "wot"
  if (route === "messages" || route === "dm" || route === "group") return "messages"
  if (route === "settings" || route === "accounts" || route === "wallet") return "settings"
  if (route === "notifications") return "notifications" // its own rail row (parity #31)
  if (route === "relay" || route === "devices" || route === "bookmarks" || route === "emoji" || route === "apps") return "vault"
  if (route === "compose" || route === "thread") return null
  return route
}
