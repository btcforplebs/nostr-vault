// Notifications: other people's replies, mentions, quotes, reposts, reactions, zaps, follows, articles and
// highlights that tag the user (`#p`), as the iPhone's Vault list reads them (Models/VaultActivity.swift), and quotes
// of the user's notes that don't tag them (fetchQuotes).
// Read straight from the user's read relays and never signed. Haven has no route for other people's
// reactions, so for M1 these aren't stored; the note each one is about is read from Haven's outbox first
// (the user's own notes live there) and only then from the network.
import { verifyEvent } from "nostr-tools/pure"
import { pool } from "./pool.js"
import { parseRef } from "./quotes.js"
import { mediaType } from "./media.js"
import { meshHost } from "./mesh-host.js"
import { reactionCode, rememberEmoji, seenEmoji } from "./custom-emoji.js"
import { queryMany } from "./query-many.js"

/** Notes, reposts, reactions, generic reposts, highlights, zaps, long-form articles, and the comments (1111) and polls
 *  (1068) the phones list too. Not contact lists: a follow's row comes from the follower lists this browser keeps
 *  (vault-lists.js readLists, followRows), since paging whole ~75 KB lists cost 95-190 MB a visit (Tidy's audit 11-20, W3). */
export const NOTIFICATION_KINDS = [1, 6, 7, 16, 1068, 1111, 9802, 9735, 30023]
const HEX64 = /^[0-9a-f]{64}$/

// ---- Quotes that don't tag the user ----
// Primal Web marks a quoted note with `["e", id, "", "mention"]` and noStrudel with `["q", id]`, and neither adds a
// `p` for its author, so an ask for `#p=<me>` never brings them (Tory's trace, nv-apple 2026-12-18). They are asked
// for by the user's own recent note ids instead, as the engine's inbox now does (haven-go inbox_kinds.go): `#q`, and
// kind 1 `#e` with the `mention` marker, on the notes of the last QUOTE_DAYS.

/** How far back the user's notes are watched for quotes. */
export const QUOTE_DAYS = 30
/** Note ids per filter (6.4 KB of tag values), and at most this many of the newest notes: ten filters, one REQ per relay. */
export const QUOTE_IDS_PER_FILTER = 100
export const QUOTE_MAX_IDS = 500
/** Kinds that quote with `q` (NIP-18); only a kind 1 quotes with a mention `e` (NIP-10 / NIP-27). */
export const QUOTE_KINDS = [1, 1068, 1111]
/** Events this page found quoting one of the user's notes without a `p` for them: event id -> the quoted note. */
const vouched = new Map()

/**
 * The user's note `ev` quotes without tagging them, or null: a `q` (kinds QUOTE_KINDS) or a kind 1's `mention` `e`
 * naming one of `mine` (the user's note ids), or an event already found to (rememberQuote). Not the user's own, and
 * an event with a `p` for the user is read the usual way (classify). A plain reply `e` doesn't count.
 */
export function quoteTarget(ev, me, mine = null) {
  if (!ev || ev.pubkey === me || !Array.isArray(ev.tags)) return null
  if (ev.tags.some(t => t[0] === "p" && t[1] === me)) return null
  const named = id => HEX64.test(id ?? "") && (mine?.has(id) || vouched.get(ev.id) === id)
  if (QUOTE_KINDS.includes(ev.kind)) for (const t of ev.tags) if (t[0] === "q" && named(t[1])) return t[1]
  if (ev.kind === 1) for (const t of ev.tags) if (t[0] === "e" && t[3] === "mention" && named(t[1])) return t[1]
  return null
}

/** Remembers that `ev` quotes the user's note `noteId`, so the lists read it as a quote without the note ids at hand. */
export const rememberQuote = (ev, noteId) => { if (ev?.id && HEX64.test(noteId ?? "")) vouched.set(ev.id, noteId) }

/** The asks for quotes of `ids`: per QUOTE_IDS_PER_FILTER ids, a `#q` filter and a kind 1 `#e` filter. Kinds always
 *  set (tag filters without kinds are refused or slow on some relays). */
export function quoteFilters(ids, { since, until, limit = 200 } = {}) {
  const list = [...new Set(ids.filter(id => HEX64.test(id ?? "")))].slice(0, QUOTE_MAX_IDS)
  const extra = { limit, ...(since ? { since } : {}), ...(until ? { until } : {}) }
  const out = []
  for (let i = 0; i < list.length; i += QUOTE_IDS_PER_FILTER) {
    const chunk = list.slice(i, i + QUOTE_IDS_PER_FILTER)
    out.push({ kinds: QUOTE_KINDS, "#q": chunk, ...extra }, { kinds: [1], "#e": chunk, ...extra })
  }
  return out
}

/**
 * Quotes of the user's notes `ids` that don't tag them, from `relays`, all filters in one REQ per relay
 * (query-many.js). Since QUOTE_DAYS ago unless `since` is later. Each one found is remembered (rememberQuote).
 * -> [event], newest first
 */
export async function fetchQuotes(me, relays, ids, { since, now = Math.floor(Date.now() / 1000), query = queryMany, maxWait = 6000 } = {}) {
  const from = Math.max(now - QUOTE_DAYS * 86400, since ?? 0)
  const filters = quoteFilters(ids, { since: from })
  if (!filters.length || !relays.length) return []
  const mine = new Set(ids)
  const seen = new Set(), out = []
  for (const ev of await query([...new Set(relays)], filters, { maxWait }).catch(() => [])) {
    if (!ev?.id || seen.has(ev.id)) continue
    seen.add(ev.id)
    const on = quoteTarget(ev, me, mine)
    if (!on) continue
    rememberQuote(ev, on)
    out.push(ev)
  }
  return out.sort((a, b) => b.created_at - a.created_at)
}

/** Fetch events of the notification kinds that tag `pubkey`, newest first, the user's own left out. */
export async function fetchNotifications(pubkey, relays, opts = {}) {
  return groupNotifications((await fetchNotificationEvents(pubkey, relays, opts)).events, pubkey)
}

/**
 * One page of the raw events behind the rows, at or before `until`, asked of each relay on its own. The screen keeps
 * every page's events and groups them together, so a note's likes fold into one row across pages.
 * `onEvents(events)`: everything so far, once half the relays have answered (or `firstMs` after the first did), then
 * again as each other relay answers, so the list never waits on the slowest relay (it waited up to 8 s).
 * `trust`: zaps.js trustedReceipts, dropping forged receipts. -> { events, until, done }, `until`/`done` as pageAfter.
 * `quoteIds()`: the user's recent note ids (vault-lists.js myNoteIds); on the newest page (no `until`) quotes of them
 * that don't tag the user come too (fetchQuotes). They don't move the paging: they are the last QUOTE_DAYS, asked once.
 */
export async function fetchNotificationEvents(pubkey, relays, { limit = 100, since, until, trust = async evs => evs, onEvents = () => {},
  firstMs = 700, query = (r, f, o) => pool.querySync(r, f, o), quoteIds = null, quotes = fetchQuotes } = {}) {
  const filter = { kinds: NOTIFICATION_KINDS, "#p": [pubkey], limit, ...(since ? { since } : {}), ...(until ? { until } : {}) }
  const urls = [...new Set(relays)]
  const byId = new Map(), answers = []
  let open = false, timer = null
  const emit = () => onEvents([...byId.values()])
  const quoted = async () => {
    if (until || !quoteIds) return
    const ids = await Promise.resolve().then(quoteIds).catch(() => [])
    const evs = ids?.length ? await quotes(pubkey, urls, ids, { since }).catch(() => []) : []
    let added = false
    for (const ev of evs) if (ev?.id && !byId.has(ev.id)) { byId.set(ev.id, ev); added = true }
    if (added && open) emit()
  }
  await Promise.all([quoted(), ...urls.map(async url => {
    const evs = await query([url], filter, { maxWait: 8000 }).catch(() => [])
    const kept = await trust(evs).catch(() => [])
    for (const ev of kept) if (ev?.id && !byId.has(ev.id)) byId.set(ev.id, ev)
    answers.push(evs)
    if (open) return emit()
    if (answers.length * 2 >= urls.length) { open = true; clearTimeout(timer); return emit() }
    timer ??= setTimeout(() => { open = true; emit() }, firstMs)
  })])
  clearTimeout(timer)
  return { events: [...byId.values()], ...pageAfter(answers, until) }
}

/**
 * Where the next page starts (VaultActivityList.loadMoreActivity), from each relay's own answer: a relay that sent
 * notes older than `until` may have more, and the next page starts at the newest of those relays' oldest notes, so a
 * busy relay's older notes aren't skipped because a quiet one reached further back. Inclusive, so notes sharing that
 * second aren't skipped. No relay moved: the relays have no more. -> { until, done }
 */
export function pageAfter(answers, until) {
  let next = null
  for (const evs of answers) {
    const times = evs.map(ev => ev?.created_at).filter(Number.isFinite)
    if (!times.length) continue
    const oldest = Math.min(...times)
    if (until != null && oldest >= until) continue
    next = next == null ? oldest : Math.max(next, oldest)
  }
  return next == null ? { until: null, done: true } : { until: next, done: false }
}

/**
 * Turn raw events into rows, newest first: own events dropped, each event classified (who / what / which note),
 * and reposts, reactions and zaps on the same note folded into one row so ten likes aren't ten rows. A zap with a
 * comment, or on the profile, keeps its own row; follows on one day share one (VaultActivity.build).
 * -> [{ id, type, who: [pubkey...], noteId, sats, emoji, emojis (reactions' raw content, newest first), comment, created_at, events }]
 */
export function groupNotifications(evs, pubkey) {
  const seen = new Set()
  const items = []
  for (const ev of evs) {
    if (!ev || seen.has(ev.id)) continue
    seen.add(ev.id)
    const n = classify(ev, pubkey)
    if (n) items.push(n)
  }
  items.sort((a, b) => b.created_at - a.created_at)
  const rows = [], byKey = new Map()
  for (const n of items) {
    const key = foldKey(n)
    const row = key && byKey.get(key)
    if (row) {
      if (!row.who.includes(n.who)) row.who.push(n.who)
      row.sats += n.sats
      if (n.type === "reaction") row.emojis.push(n.event.content ?? "")
      row.events.push(n.event)
      continue
    }
    const r = { id: n.event.id, type: n.type, who: [n.who], noteId: n.noteId, sats: n.sats, emoji: n.emoji, emojis: n.type === "reaction" ? [n.event.content ?? ""] : [], comment: n.comment, created_at: n.created_at, events: [n.event] }
    rows.push(r)
    if (key) byKey.set(key, r)
  }
  return rows
}

/** Which row an item folds into, or null for its own row. Reposts, reactions and plain zaps fold per note; follows per day. */
function foldKey(n) {
  if (n.type === "follow") return `follow:${new Date(n.created_at * 1000).toISOString().slice(0, 10)}`
  if (!n.noteId) return null
  if (n.type === "repost" || n.type === "reaction") return `${n.type}:${n.noteId}`
  if (n.type === "zap" && !n.comment) return `zap:${n.noteId}`
  return null
}

/** The Mentions filter: someone wrote to or about the user (VaultActivityList: replies, mentions and quotes). */
export const MENTION_TYPES = new Set(["reply", "mention", "quote"])
export const filterRows = (rows, filter) => filter === "mentions" ? rows.filter(r => MENTION_TYPES.has(r.type)) : rows

/** Rows whose author wrote a note that tags the user (VaultActivity.build's `isOutside` branch): replies, mentions,
 *  quotes, articles and highlights. Likes, reposts, zaps and follows are never dropped as outside. */
export const NOTE_TYPES = new Set(["reply", "mention", "quote", "article", "highlight"])

/** Whether a note tagging the user comes from outside their network (ContentFilter.isOutside): not the user, not
 *  whitelisted, and not in `trusted`. Fails closed: an empty `trusted` (no web yet) counts everyone else as outside,
 *  rather than letting every stranger in (Logen 2026-11-04). */
export const isOutside = (author, owner, whitelist, trusted) =>
  author !== owner && !whitelist.has(author) && !trusted.has(author)

/**
 * The trusted set (FeedService.feedTrustedPubkeys, TrustMap.web): the graph plus the user's follows. The web's graph
 * is the people the follows' contact lists name (wot.js followLists). With no lists back it is the follows alone, so
 * the follows still count and strangers still don't (isOutside fails closed).
 */
export function trustedWeb(follows, lists) {
  const graph = new Set()
  // A held list (wot-store.js FollowList) has its keys checked, once each, in `ps`; a plain kind 3 is read by its tags.
  for (const ev of lists.values()) {
    if (ev.ps) for (const pk of ev.ps) graph.add(pk)
    else for (const t of ev.tags ?? []) if (t[0] === "p" && HEX64.test(t[1] ?? "")) graph.add(t[1])
  }
  for (const pk of follows) graph.add(pk)
  return graph
}

/** The rows left once notes from outside the network are dropped. The web has no whitelist of other people's keys
 *  (Haven's only whitelists this browser's device key), so `whitelist` is empty unless a caller has one.
 *  `trusted` null: the graph isn't in yet, so a note shows only when `follows` (or the user) wrote it. The rest wait
 *  rather than show and then go, and likes, zaps and follows never wait. */
export function insideRows(rows, owner, { whitelist = new Set(), trusted = new Set(), follows = [] } = {}) {
  if (trusted === null) {
    const known = new Set([owner, ...follows, ...whitelist])
    return rows.filter(r => !NOTE_TYPES.has(r.type) || known.has(r.who[0]))
  }
  return rows.filter(r => !(NOTE_TYPES.has(r.type) && isOutside(r.who[0], owner, whitelist, trusted)))
}

/** Where the account's "seen up to" time is kept (unix seconds). Not secret: only when the list was last open. */
export const seenKey = pubkey => `nv:notifications-seen:${pubkey}`

/**
 * The list coming on screen (`arriving`) or leaving it, as the iPhone marks it (VaultActivityList.activityVisit).
 * Both move the mark to now. Arriving returns the last visit's time: rows newer than it are unread. A first visit
 * returns now, so nothing reads as new.
 */
export function visitNotifications(pubkey, { arriving, storage = globalThis.localStorage, now = Math.floor(Date.now() / 1000) } = {}) {
  let last = 0
  try { last = Number(storage?.getItem(seenKey(pubkey))) || 0 } catch {}
  try { storage?.setItem(seenKey(pubkey), String(now)) } catch {}
  return arriving ? (last > 0 ? last : now) : null
}

/**
 * Follows as events for groupNotifications, from the kept follower lists (vault-lists.js compactLists): one per person
 * still following, dated when this browser first saw them follow (`followedAt`), else when their list last changed, as
 * the paged kind 3 rows were. Only those at or after `from` (where the loaded pages reach), so a follow never shows
 * among older rows the list hasn't loaded. -> events
 */
export function followEvents(lists, pubkey, from = 0) {
  const out = []
  for (const l of lists) {
    if (!l?.tags?.length || l.pubkey === pubkey) continue
    const at = Number.isInteger(l.followedAt) && l.followedAt > 0 && l.followedAt <= l.created_at ? l.followedAt : l.created_at
    if (at >= from) out.push({ id: l.id, kind: 3, pubkey: l.pubkey, created_at: at, tags: [["p", pubkey]], content: "" })
  }
  return out
}

/** One event -> { type, who, noteId, sats, emoji, comment, created_at, event }, or null when it isn't a notification for the user. */
export function classify(ev, pubkey) {
  if (!ev || !Array.isArray(ev.tags)) return null
  if (!ev.tags.some(t => t[0] === "p" && t[1] === pubkey)) {
    // A quote of the user's note with no `p` for them, already found to quote it (fetchQuotes): "quoted your note".
    const on = quoteTarget(ev, pubkey)
    return on ? { who: ev.pubkey, type: "quote", noteId: on, sats: 0, emoji: "", comment: "", created_at: ev.created_at, event: ev } : null
  }
  if (ev.pubkey === pubkey && ev.kind !== 9735) return null // own events aren't notifications; a zap's sender is checked below
  const base = { who: ev.pubkey, noteId: null, sats: 0, emoji: "", comment: "", created_at: ev.created_at, event: ev }
  switch (ev.kind) {
    case 1: case 1068: case 1111: {
      // A quote names the quoted note in a `q` tag (NIP-18); the iPhone reads it before any `e` tag.
      const quoted = firstTag(ev.tags, "q")
      if (quoted) return { ...base, type: "quote", noteId: quoted }
      // A kind 1's `mention` `e` (Primal) is a quote, never a parent (haven-go owner_posts.go isReplyNote; Apple and
      // Android QuoteOfMine). A reply that also quotes a note is still a reply.
      const parent = replyTarget(ev.tags)
      const mentioned = ev.kind === 1 && !parent ? mentionTarget(ev.tags) : null
      if (mentioned) return { ...base, type: "quote", noteId: mentioned }
      return parent ? { ...base, type: "reply", noteId: parent } : { ...base, type: "mention" }
    }
    // A contact list that names the user: they follow them. It is replaceable, so this is when their list last
    // changed, the closest a browser gets to the iPhone's follower ledger.
    case 3: return { ...base, type: "follow" }
    case 6: case 16: return { ...base, type: "repost", noteId: lastTag(ev.tags, "e") }
    case 7: rememberEmoji(ev.tags); return { ...base, type: "reaction", noteId: lastTag(ev.tags, "e"), emoji: reactionEmoji(ev.content) }
    case 9735: {
      // Who zapped is only ever the signer of a valid zap request: the receipt, its `P` tag and its invoice are
      // whatever the receipt's publisher wrote. Who may publish receipts is checked by zaps.js trustedReceipts.
      const req = zapRequest(ev)
      if (!req) return null
      const who = req.pubkey
      if (who === pubkey) return null // the user zapping themself
      // The note and the words come from the signed request, as the iPhone reads them; the receipt's own are the
      // zap service's to write.
      const noteId = firstTag(req.tags, "e") ?? lastTag(ev.tags, "e")
      return { ...base, who, type: "zap", noteId, sats: zapSats(ev), comment: (req.content ?? "").trim() }
    }
    case 9802: return { ...base, type: "highlight", noteId: lastTag(ev.tags, "e") }
    case 30023: return { ...base, type: "article", comment: tagValue(ev.tags, "title") ?? "" }
    default: return null
  }
}

/** The note a kind 1 quotes with a NIP-10 `mention` marker on an `e` tag (Primal), or null. */
export const mentionTarget = tags => tags.find(t => t[0] === "e" && t[3] === "mention" && HEX64.test(t[1] ?? ""))?.[1] ?? null

/** The note a kind 1 replies to: the NIP-10 `reply` marker, else `root`, else the last positional `e` tag. A
 *  `mention` `e` is a quoted note, never the parent. */
export function replyTarget(tags) {
  const es = tags.filter(t => t[0] === "e" && HEX64.test(t[1] ?? "") && t[3] !== "mention")
  if (!es.length) return null
  const marked = m => es.find(t => t[3] === m)?.[1]
  return marked("reply") || marked("root") || es[es.length - 1][1]
}

const tagValue = (tags, name) => tags.find(t => t[0] === name)?.[1]
const firstTag = (tags, name) => tags.find(t => t[0] === name && HEX64.test(t[1] ?? ""))?.[1] ?? null
const lastTag = (tags, name) => { const v = tags.filter(t => t[0] === name && HEX64.test(t[1] ?? "")); return v.length ? v[v.length - 1][1] : null }

/** "+" and "" are a like; anything else (an emoji, "-") is shown as it is. A custom `:shortcode:` is kept whole, so
 *  its picture can show (net/custom-emoji.js). */
export function reactionEmoji(content) {
  const c = (content ?? "").trim()
  if (c === "" || c === "+") return "❤️"
  if (c === "-") return "👎"
  if (reactionCode(c)) return c
  return c.length > 8 ? c.slice(0, 8) : c
}

/**
 * A reaction's raw content as the iPhone's notification row shows it (reactionDisplayEmoji): a like is a heart, a
 * dislike a thumbs down, anything else its first emoji, and plain text a heart. A shortcode whose picture came with a
 * reaction stays `:shortcode:` (drawn by CustomEmoji.jsx ReactionText); one with no picture is a heart.
 */
export function reactionDisplayEmoji(raw) {
  const c = (raw ?? "").trim()
  if (["", "+", "+1", "❤", "❤️"].includes(c)) return "❤️"
  if (c === "-" || c === "-1") return "👎"
  const code = reactionCode(c)
  if (code) return seenEmoji().has(code) ? c : "❤️"
  for (const { segment } of new Intl.Segmenter().segment(c)) if (emojiRenderable(segment)) return segment
  return "❤️"
}

// Character.isEmojiRenderable: an emoji-presentation first scalar, any modifier base, or an emoji first scalar with
// more after it (a keycap, a variation selector). Plain digits are emoji code points but none of these.
const PRESENTATION = /^\p{Emoji_Presentation}/u, MODIFIER_BASE = /\p{Emoji_Modifier_Base}/u, EMOJI = /^\p{Emoji}/u
const emojiRenderable = g => PRESENTATION.test(g) || MODIFIER_BASE.test(g) || (EMOJI.test(g) && [...g].length > 1)

/** Up to `limit` different display emojis from raw reactions, first seen first; a heart when there are none
 *  (reactionEmojiSummary). */
export function reactionEmojiSummary(raws, limit = 3) {
  const out = []
  for (const raw of raws) {
    const e = reactionDisplayEmoji(raw)
    if (!out.includes(e)) out.push(e)
    if (out.length === limit) break
  }
  return out.length ? out.join("") : "❤️"
}

/**
 * The kind 9734 zap request inside a 9735's `description` tag, or null unless it holds up (NIP-57 Appendix F):
 * signed by its pubkey, for the person the receipt pays (`p`), by the sender the receipt names (`P`, when there is
 * one), and for the amount the invoice charges (`amount`, when there is one). Anyone can publish a 9735, so without
 * this a receipt could say anybody zapped anybody, for any amount. Checked once per receipt.
 */
export function zapRequest(ev) {
  if (!ev || typeof ev !== "object") return null
  if (!checkedRequests.has(ev)) checkedRequests.set(ev, checkRequest(ev))
  return checkedRequests.get(ev)
}
const checkedRequests = new WeakMap()
function checkRequest(ev) {
  const tags = Array.isArray(ev.tags) ? ev.tags : []
  const d = tagValue(tags, "description")
  if (!d) return null
  let req
  try { req = JSON.parse(d) } catch { return null }
  if (!req || req.kind !== 9734 || !HEX64.test(req.pubkey ?? "") || !Array.isArray(req.tags)) return null
  // A copy of only the signed fields: verifyEvent trusts a "verified" flag the parsed object could carry.
  const { id, pubkey, created_at, kind, content, sig } = req
  try { if (!verifyEvent({ id, pubkey, created_at, kind, tags: req.tags, content, sig })) return null } catch { return null }
  const payee = tagValue(tags, "p")
  if (!payee || tagValue(req.tags, "p") !== payee) return null
  const sender = tagValue(tags, "P")
  if (sender && sender !== req.pubkey) return null
  const asked = tagValue(req.tags, "amount")
  const charged = bolt11Sats(tagValue(tags, "bolt11"))
  if (asked != null && charged > 0 && Math.floor(Number(asked) / 1000) !== charged) return null
  return { id, pubkey, created_at, kind, tags: req.tags, content, sig }
}

/** Sats a 9735 paid: from the bolt11 invoice's amount, else the zap request's `amount` tag (millisats). */
export function zapSats(ev) {
  const fromInvoice = bolt11Sats(tagValue(ev.tags, "bolt11"))
  if (fromInvoice > 0) return fromInvoice
  const req = zapRequest(ev)
  const msat = Number(tagValue(req?.tags ?? [], "amount"))
  return Number.isFinite(msat) && msat > 0 ? Math.floor(msat / 1000) : 0
}

// bolt11 amounts live in the human-readable part: ln + network + digits + optional multiplier, before the "1" separator.
const MULT = { m: 1e-3, u: 1e-6, n: 1e-9, p: 1e-12 }
const HRP = /^ln(bcrt|bc|tbs|tb)(\d+)([munp])?1/

/** Sats from a bolt11 invoice string, 0 when it has no amount or isn't an invoice. */
export function bolt11Sats(invoice) {
  const m = HRP.exec((invoice ?? "").trim().toLowerCase())
  if (!m) return 0
  const btc = Number(m[2]) * (m[3] ? MULT[m[3]] : 1)
  return Math.floor(Math.round(btc * 1e8 * 1e3) / 1e3) // round away float dust (e.g. 21u -> 2100.0000000000005)
}

/** Short sats text: 21, 1.2k, 1.5M. */
export function formatSats(n) {
  if (n >= 1e6) return `${trim((n / 1e6).toFixed(1))}M`
  if (n >= 1e3) return `${trim((n / 1e3).toFixed(1))}k`
  return String(n)
}
const trim = s => s.replace(/\.0$/, "")

/** The notes rows are about, by id: Haven's outbox first (the user's own notes are there), then the network. */
export async function fetchNotes(vault, ids, relays) {
  const want = [...new Set(ids.filter(id => HEX64.test(id ?? "")))]
  const notes = new Map()
  if (!want.length) return notes
  try { for (const ev of await vault.outbox.query({ ids: want })) notes.set(ev.id, ev) } catch {}
  const missing = want.filter(id => !notes.has(id))
  if (missing.length && navigator.onLine) {
    for (let i = 0; i < missing.length; i += 100) {
      const evs = await pool.querySync(relays, { ids: missing.slice(i, i + 100) }, { maxWait: 6000 }).catch(() => [])
      for (const ev of evs) notes.set(ev.id, ev)
    }
  }
  return notes
}

/**
 * The user's note as a row quotes it under a like (VaultActivity.preview + VaultActivityRow.readablePreview): an
 * article's title or summary, else its words with whitespace runs collapsed, `nostr:` people as { pubkey } (drawn
 * as @names), links to notes left out (a short preview can't show them), and picture links taken out into `images`
 * (thumbnails). A .fips picture stays out of both, as its name would go to DNS. -> { parts: [string | { pubkey }], images }
 */
export function aboutPreview(note) {
  if (note?.kind === 30023) {
    const t = tagValue(note.tags ?? [], "title") || tagValue(note.tags ?? [], "summary")
    if (t) return { parts: [t], images: [] }
  }
  const parts = [], images = []
  for (const word of String(note?.content ?? "").split(/\s+/).filter(Boolean)) {
    if (/^https?:\/\//i.test(word) && mediaType(word) === "image") {
      if (!meshHost(word) && !images.includes(word)) images.push(word)
      continue
    }
    const [, bech, tail = ""] = /^nostr:([a-z0-9]+)(.*)$/i.exec(word) ?? []
    const ref = bech ? parseRef(bech) : null
    if (bech && ref?.type !== "profile") continue
    if (parts.length) parts.push(" ")
    if (ref) parts.push({ pubkey: ref.pubkey }, tail)
    else parts.push(word)
  }
  // Neighbouring words as one string, so the row is a few text nodes rather than one per word.
  const joined = []
  for (const p of parts) typeof p === "string" && typeof joined.at(-1) === "string" ? joined[joined.length - 1] += p : joined.push(p)
  return { parts: joined, images }
}
