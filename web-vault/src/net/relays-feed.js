// The Relays feed (Logen 2026-12-08, RESEARCH/NV_RELAYS_FEED_PLAN_2026_12_08.md §2): the user picks one or more relays,
// the feed reads only from them, and a post started from that feed goes only to them. The picked set is kept on this
// browser, per account, and never synced (Logen: per device). Read path: net/feeds.js (mode "relays"); write path:
// net/publish-only.js and the composers.
import { isPublicHost, normalizedHost } from "./public-relay.js"

const KEY = "nv-relays-feed"
/** Most relays the feed reads at once: a page's socket budget is small (pool.js), and ten is plenty to curate. */
export const MAX_RELAYS = 10

const loopback = h => { h = h.replace(/^\[|\]$/g, "").toLowerCase(); return h === "localhost" || h === "::1" || /^127\./.test(h) }

/**
 * A typed or pasted relay address as kept, or null when it isn't one: "relay.example.com" gets wss://, the host is
 * lowercased, a trailing "/" and any #fragment go. wss:// always; plain ws:// only for this machine or a .local host
 * (a browser on https refuses ws:// to anywhere else, pool.js). No user:password in it, and a host with a dot in it.
 * The host must be public (public-relay.js isPublicHost: no LAN or link-local IP, no ULA, no .fips/.onion/.lan…);
 * this machine and a .local name are the two deliberate exceptions (your own relay, a box on your desk). No ?query:
 * a relay address with one isn't the relay the picker showed (release check W2, 2026-12-09).
 */
export function relaysFeedUrl(typed) {
  let s = String(typed ?? "").trim()
  if (!s || /\s/.test(s)) return null
  if (!/^wss?:\/\//i.test(s)) { if (s.includes("://")) return null; s = "wss://" + s }
  let u
  try { u = new URL(s) } catch { return null }
  if (!u.hostname || u.username || u.password) return null
  // A word with no dot ("junk") isn't a relay anyone can reach; this machine's names and IPv6 are.
  if (!u.hostname.includes(".") && !u.hostname.startsWith("[") && !loopback(u.hostname)) return null
  if (u.protocol === "ws:" && !loopback(u.hostname) && !u.hostname.toLowerCase().endsWith(".local")) return null
  if (u.protocol !== "wss:" && u.protocol !== "ws:") return null
  if (u.search) return null
  const h = normalizedHost(u.hostname)
  if (!loopback(h) && !h.endsWith(".local") && !isPublicHost(h)) return null
  return `${u.protocol}//${u.host.toLowerCase()}${u.pathname}`.replace(/\/+$/, "")
}

/** Clean list: valid addresses, once each, in order, at most `max`. */
export function cleanRelays(list, max = Infinity) {
  const out = []
  for (const x of Array.isArray(list) ? list : []) {
    const u = relaysFeedUrl(x)
    if (u && !out.includes(u)) out.push(u)
    if (out.length >= max) break
  }
  return out
}

const readAll = storage => {
  try { const v = JSON.parse(storage?.getItem(KEY) ?? "null"); return v && typeof v === "object" && !Array.isArray(v) ? v : {} } catch { return {} }
}

/** This account's set on this browser: { selected, extra }. `selected`: the relays the feed reads (≤ MAX_RELAYS);
 *  `extra`: addresses pasted here, kept to offer again (selected or not). Empty when nothing is saved. */
export function loadRelaysFeed(pubkey, storage = globalThis.localStorage) {
  const v = pubkey ? readAll(storage)[pubkey] : null
  return { selected: cleanRelays(v?.selected, MAX_RELAYS), extra: cleanRelays(v?.extra) }
}

/** Saves this account's set; nothing picked and nothing pasted removes the account's entry. */
export function saveRelaysFeed(pubkey, { selected = [], extra = [] }, storage = globalThis.localStorage) {
  if (!pubkey) return
  const all = readAll(storage)
  const s = cleanRelays(selected, MAX_RELAYS), e = cleanRelays(extra)
  if (s.length || e.length) all[pubkey] = { selected: s, extra: e }
  else delete all[pubkey]
  try { Object.keys(all).length ? storage?.setItem(KEY, JSON.stringify(all)) : storage?.removeItem(KEY) } catch {}
}

/** The picker's "Your relays": the account's kind 10002 relays, read and write together, in list order, each with its
 *  marks. `account.relays` as sync.js keeps it ({ read, write }). This machine's own relay isn't offered: it isn't a
 *  public relay, and the Relays feed is about public ones. */
export function yourRelays(account) {
  const rows = new Map()
  const add = (url, mark) => {
    const u = relaysFeedUrl(url)
    if (!u || loopback(new URL(u).hostname)) return
    const r = rows.get(u) ?? { url: u, read: false, write: false }
    r[mark] = true
    rows.set(u, r)
  }
  for (const u of account?.relays?.read ?? []) add(u, "read")
  for (const u of account?.relays?.write ?? []) add(u, "write")
  return [...rows.values()]
}

/** "relay.primal.net", or "3 relays": the chip on the Feed's head, and the composer's line. */
export const relaysLabel = urls => (urls.length === 1 ? hostOf(urls[0]) : `${urls.length} relays`)
/** A relay's name for people: its host, with its path when it has one (a Haven's /inbox is another relay than its /). */
export const hostOf = url => { try { const u = new URL(url); return u.host + (u.pathname !== "/" ? u.pathname : "") } catch { return String(url) } }

// ---- Where a post goes ----
// While the Relays feed is on screen, the Post buttons (TabBar PostButton and its fan, the folded bar's, the desktop's
// New Post and its "n" key) open Compose with the feed's relays in the address, "#/compose?relays=<a>,<b>"; Compose
// reads them from there (composeRelays) and sends only to them. The address carries them, not this module, so changing
// the picker while a draft is open doesn't move the post, and a reload of Compose keeps them.
let current = null
const listeners = new Set()
/** FeedScreen: the Relays feed is shown with these relays (null: it isn't). */
export function setComposeRelays(urls) {
  const next = urls?.length ? cleanRelays(urls, MAX_RELAYS) : null
  if (JSON.stringify(next) === JSON.stringify(current)) return
  current = next
  for (const f of listeners) f(current)
}
export const composeRelaysNow = () => current
export const onComposeRelays = f => { listeners.add(f); return () => listeners.delete(f) }

/** The kinds a post from the Relays feed can be: a note (with its photos and video) and a poll. Articles, recipes,
 *  highlights and songs keep their own relays. */
export const RELAYS_COMPOSE_TYPES = ["note", "poll"]
/** Compose's address for `type`, carrying `urls` when that kind can be sent to them. */
export function composeHrefFor(type = "note", urls = null) {
  const q = new URLSearchParams()
  if (type !== "note") q.set("type", type)
  if (urls?.length && RELAYS_COMPOSE_TYPES.includes(type)) q.set("relays", urls.join(","))
  const s = q.toString().replace(/%2C/g, ",").replace(/%3A/g, ":").replace(/%2F/g, "/")
  return s ? `#/compose?${s}` : "#/compose"
}

/** The relays named in Compose's address ("#/compose?relays=…"), cleaned, or null. Only for carrying them through a
 *  switch of kind (ComposeKinds): never send to these, a link can say anything. Sending uses composeRelays. */
export function addressRelays(hash = globalThis.location?.hash ?? "") {
  if (!/^#\/?compose\?/.test(hash)) return null
  const q = new URLSearchParams(hash.slice(hash.indexOf("?") + 1))
  const urls = cleanRelays(String(q.get("relays") ?? "").split(","), MAX_RELAYS)
  return urls.length ? urls : null
}

/** Where a post from the Relays feed goes: the relays in Compose's address that this account has picked on this
 *  browser (loadRelaysFeed(pubkey).selected), in the address's order. null when the address names none, no account is
 *  given, or none of them is picked: then the post goes the usual way (vault + the user's relays). A crafted
 *  "#/compose?relays=wss://evil" link can't send the user's next note only to someone else's relay (release check W1,
 *  2026-12-09). */
export function composeRelays(hash = globalThis.location?.hash ?? "", pubkey, storage = globalThis.localStorage) {
  const urls = addressRelays(hash)
  if (!urls || !pubkey) return null
  const picked = new Set(loadRelaysFeed(pubkey, storage).selected)
  const ok = urls.filter(u => picked.has(u))
  return ok.length ? ok : null
}

/** A feed choice with the Relays feed's picked set on it (`relays`), read from this browser for `pubkey`. */
export const withRelays = (choice, pubkey, storage = globalThis.localStorage) =>
  (choice?.mode === "relays" ? { ...choice, relays: loadRelaysFeed(pubkey, storage).selected } : choice)
