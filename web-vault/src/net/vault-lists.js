// The Vault tab's lists, built the way the iPhone's Vault tab builds them (HavenApp VaultTabView, VaultActivity,
// VaultTypes): one "Vault" activity list of everything that came in, then Notes, Articles, Highlights, Media, Likes,
// Zaps and Followers, each with the phone's filters. The user's own events come from Haven's outbox. What others
// sent (replies, mentions, quotes, reposts, likes, zaps, follows) is read from the user's relays and kept in Haven's
// inbox route when it takes them, so the list still shows after a reload or offline. Nothing here signs.
import { verifyEvent } from "nostr-tools/pure"
import { pool, uniq } from "./pool.js"
import { settleWatch } from "./settle-early.js"
import { MAX_SKEW } from "./follows.js"
import { groupNotifications, replyTarget, reactionEmoji, zapRequest, zapSats, isOutside, quoteTarget, fetchQuotes, mentionTarget } from "./notifications.js"
import { myNoteIds, readQuotes, keepQuotes } from "./vault-quotes.js"
import { isMutedNote } from "./blocks.js"
import { imageItem } from "./note-media.js"
import { rememberEmoji } from "./custom-emoji.js"
import { rowFields } from "./vault-row-media.js"

const HEX64 = /^[0-9a-f]{64}$/
export const ARTICLE_KIND = 30023
export const HIGHLIGHT_KIND = 9802
export const NOTE_KINDS = [1, 6]
/** Kinds the Vault list reads from the network for the user: everything the phone's inbox lists. */
export const COMMENT_KIND = 1111
export const POLL_KIND = 1068
/** Kinds the Vault list reads from the network for the user: everything the phone's inbox lists (NostrService
 *  relayTabNoteKinds, plus reactions, both repost kinds and zaps). */
export const INBOUND_KINDS = [1, 6, 7, 16, 9735, HIGHLIGHT_KIND, ARTICLE_KIND, COMMENT_KIND, POLL_KIND]
const TAGGING_KINDS = [1, ARTICLE_KIND, HIGHLIGHT_KIND, COMMENT_KIND, POLL_KIND]

/** The mode menu, in the phone's order. "activity" is shown as "Recent". */
export const MODES = [
  { id: "activity", title: "Recent" },
  { id: "notes", title: "Notes" },
  { id: "articles", title: "Articles" },
  { id: "highlights", title: "Highlights" },
  { id: "media", title: "Media" },
  { id: "likes", title: "Likes" },
  { id: "zaps", title: "Zaps" },
  { id: "followers", title: "Followers" },
]

/**
 * Each mode's filters, named as the phone names them (VaultFilterChoice.name); `pill` is the short form the closed
 * pill shows when the name is long. Logen 2026-11-04 (RESEARCH/NV_TOOLBAR_FILTER_AUDIT.md): "All" is never a button.
 * On a page in CLEARABLE, no filter on ("") is All, and tapping the lit filter again turns it off. Likes and Zaps
 * keep both of theirs, the first one being the default. Followers (Logen 2026-11-14) is clearable like the Vault
 * page: off is the followers in your web, and "Outside your web" in ··· is the rest. At most two up front;
 * `group: "type"` folds into one type menu (Media), and `more: true` goes in the page's ··· menu.
 */
export const FILTERS = {
  activity: [{ id: "mentions", title: "Mentions" }, { id: "outside", title: "Outside your web", pill: "Outside", more: true }],
  notes: [{ id: "mine", title: "Your notes", pill: "Yours" }],
  articles: [{ id: "mine", title: "Your articles", pill: "Yours" }, { id: "recipes", title: "Recipes only", pill: "Recipes" }],
  highlights: [{ id: "mine", title: "Your highlights", pill: "Yours" }],
  // The phone's gallery types (MediaGalleryToolbar) as one menu, then the pictures in your notes (web only, in ···).
  media: [{ id: "photos", title: "Photos", group: "type" }, { id: "videos", title: "Videos", group: "type" }, { id: "gifs", title: "GIFs", group: "type" }, { id: "audio", title: "Audio", group: "type" },
    { id: "notes", title: "In your notes", pill: "Notes", more: true }],
  likes: [{ id: "received", title: "Likes received", pill: "Received" }, { id: "given", title: "Likes given", pill: "Given" }],
  zaps: [{ id: "received", title: "Zaps received", pill: "Received" }, { id: "given", title: "Zaps given", pill: "Given" }],
  followers: [{ id: "outside", title: "Outside your web", pill: "Outside", more: true }],
}
/** The pages whose filters can all be off: off is everything ("" ). */
export const CLEARABLE = new Set(["activity", "notes", "articles", "highlights", "media", "followers"])
/** What a page with no filter on is called, for the closed pill and its spoken label. */
export const ALL_TITLE = { activity: "Everything", notes: "All notes", articles: "All articles", highlights: "All highlights", media: "All media", followers: "Followers" }

export const isMode = id => MODES.some(m => m.id === id)
export const defaultFilter = mode => (CLEARABLE.has(mode) ? "" : FILTERS[mode]?.[0]?.id ?? "")
/** A filter tapped: on a clearable page, the lit one turns off; otherwise it is picked. */
export const nextFilter = (mode, current, tapped) => (CLEARABLE.has(mode) && current === tapped ? "" : tapped)
/** A kept filter still offered for the mode (a filter cut since, "tagged" or "all", falls back to the default). */
export const validFilter = (mode, id) => ((id === "" && CLEARABLE.has(mode)) || (FILTERS[mode] ?? []).some(f => f.id === id) ? id : defaultFilter(mode))

const tag = (ev, name) => ev.tags.find(t => t[0] === name && t[1])?.[1]
const lastE = ev => { const es = ev.tags.filter(t => t[0] === "e" && HEX64.test(t[1] ?? "")); return es.length ? es[es.length - 1][1] : null }
const firstE = ev => ev.tags.find(t => t[0] === "e" && HEX64.test(t[1] ?? ""))?.[1] ?? null
/** A like or repost of one of the user's notes, by its last `p` tag (NIP-25/NIP-18: the reacted-to note's author), so it
 *  counts before that note is in Haven: it used to be left out until then, and for older notes never (Logen 2026-11-04). */
export const onMyNote = (ev, me) => ev.tags.findLast(t => t[0] === "p")?.[1] === me
/** The note a repost carries in its content, or null. Signed, or it isn't used: the reposter writes that content. */
const embeddedNote = ev => {
  try { const n = JSON.parse(ev.content || "null"); return n && typeof n.id === "string" && Array.isArray(n.tags) && verifyEvent(n) ? n : null } catch { return null }
}
const tagsMe = (ev, me) => ev.tags.some(t => t[0] === "p" && t[1] === me)
/** Tags the user, or quotes one of their notes without tagging them (notifications.js quoteTarget; `mine`: their note ids). */
const aboutMe = (ev, me, mine) => tagsMe(ev, me) || !!quoteTarget(ev, me, mine)
const byNewest = (a, b) => b.created_at !== a.created_at ? b.created_at - a.created_at : (a.id < b.id ? -1 : 1)
const dayOf = ts => { const d = new Date(ts * 1000); return `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()}` }

/** Picture links in a note: its imeta tags first, then bare links in the text. */
export function imagesOf(ev) {
  const urls = []
  for (const t of ev.tags ?? []) {
    if (t[0] !== "imeta") continue
    const u = t.slice(1).map(s => /^url\s+(\S+)/.exec(s)?.[1]).find(Boolean)
    if (u) urls.push(u)
  }
  for (const m of (ev.content ?? "").matchAll(/https?:\/\/\S+\.(?:png|jpe?g|gif|webp|avif)(?:\?\S*)?/gi)) urls.push(m[0])
  return uniq(urls)
}

/** One line of text for an event: an article's title or summary, else its text with the picture links left out. */
export function previewOf(ev) {
  if (ev.kind === ARTICLE_KIND) {
    const t = tag(ev, "title") || tag(ev, "summary")
    if (t) return t
  }
  const pictures = new Set(imagesOf(ev))
  return (ev.content ?? "").split(/\s+/).filter(w => w && !pictures.has(w)).join(" ")
}

/** A preview line cut to about `n` characters ("…" after), never inside a `nostr:` reference: one the cut would land in
 *  is kept whole, so a named person still draws as @name rather than half an npub. */
export function cutPreview(s, n = 140) {
  s = String(s ?? "")
  if (s.length <= n) return s
  let end = n
  if (/^nostr:/i.test(/\S*$/.exec(s.slice(0, n))[0])) end += /^\S*/.exec(s.slice(n))[0].length
  return end < s.length ? s.slice(0, end) + "…" : s
}

/**
 * The "Vault" list: what others sent you, newest first, folded as the phone folds it (VaultActivity.lines).
 * Likes, plain zaps and reposts on one of your notes share a line; follows on one day share a line; a reply,
 * mention, quote, article, highlight or zap with words is a line of its own.
 * `mine` is the user's own notes (for what a like or repost was about); `follows` is [{ pubkey, at }] of people
 * who follow the user; `blocked` is a Set of pubkeys to leave out, and when it is the mute list (blocks.js muteSet)
 * its words, hashtags and threads mute notes too, as the iPhone applies them. `trusted` is the network
 * (notifications.js trustedWeb): a note tagging the user from outside it is left out (VaultTypes isOutside). It fails
 * closed: an empty set counts everyone else as outside. Null (a caller with no network, the tests) checks nobody. Likes, reposts and zaps target the first `e` tag, as the phone reads them.
 * -> [{ id, kind, actors: [pubkey], created_at, openId, preview, emojis, sats, images, media, link, imagesBy }]; `imagesBy`
 * is whose note the images are from (whose mesh vault MediaImage may ask). `media`, `link`: the line's thumbnails and its
 * one link card, both left out of `preview` (vault-row-media.js rowLook); `images`: the pictures among `media`.
 */
export function activityRows(inbound, me, { mine = [], follows = [], blocked = new Set(), trusted = null, outside = false } = {}) {
  const out = pk => !!trusted && isOutside(pk, me, new Set(), trusted)
  const myLook = new Map(mine.map(n => [n.id, rowFields(n)]))
  const myIds = new Set(myLook.keys())
  const myText = new Map([...myLook].map(([id, l]) => [id, l.preview]))
  const NONE = { media: [], link: null, images: [] }
  const looked = l => ({ media: l.media, link: l.link, images: l.images }) // a line's thumbnails and card, from a look
  const folds = new Map()
  const singles = []
  const seen = new Set()
  const lent = new Map() // a note of yours not in Haven yet, text from a repost that carries it
  const fold = (kind, target, actor, at, { emoji, sats = 0 } = {}) => {
    const key = `${kind}:${target}`
    const f = folds.get(key) ?? { kind, target, actors: [], emojis: [], sats: 0, at: 0 }
    f.actors.push(actor)
    if (emoji) f.emojis.push(emoji)
    f.sats += sats
    f.at = Math.max(f.at, at)
    folds.set(key, f)
  }
  for (const ev of inbound) {
    if (!ev || seen.has(ev.id) || !Array.isArray(ev.tags)) continue
    seen.add(ev.id)
    // Outside your web (the Vault page's ··· filter, Logen 2026-11-04): only what tags you from outside your network,
    // the lines the list otherwise leaves out. Likes, zaps, reposts and follows aren't in it.
    if (outside && (ev.pubkey === me || blocked.has(ev.pubkey) || !TAGGING_KINDS.includes(ev.kind) || !aboutMe(ev, me, myIds)
      || isMutedNote(ev, blocked) || !out(ev.pubkey))) continue
    if (ev.kind === 7) {
      const target = firstE(ev)
      if (ev.pubkey === me || !target || blocked.has(ev.pubkey)) continue
      // A like of a note Haven doesn't hold yet counts by its p tag, and only from your network (when there is one):
      // nothing ties it to a note we can see, so a stranger's stays out.
      if (!myText.has(target) && (!onMyNote(ev, me) || out(ev.pubkey))) continue
      rememberEmoji(ev.tags)
      fold("like", target, ev.pubkey, ev.created_at, { emoji: reactionEmoji(ev.content) })
      continue
    }
    if (ev.kind === 9735) {
      const req = zapRequest(ev)
      if (!req) continue // no valid zap request: nobody can be named as the sender
      const sender = req.pubkey
      if (sender === me || blocked.has(sender)) continue
      const sats = zapSats(ev)
      const target = (req && firstE(req)) || firstE(ev)
      // A zap from outside your web keeps its amount; its words go (the one gate, call 4).
      const comment = out(sender) ? "" : (req?.content ?? "").trim()
      if (target && myText.has(target) && !comment) fold("zap", target, sender, ev.created_at, { sats })
      else singles.push({ id: ev.id, kind: "zap", actors: [sender], created_at: ev.created_at, openId: target && myText.has(target) ? target : null,
        preview: comment || (target && myText.get(target)) || "", emojis: [], sats, ...looked((!comment && target && myLook.get(target)) || NONE), imagesBy: me })
      continue
    }
    if (ev.pubkey === me || blocked.has(ev.pubkey)) continue
    if (ev.kind === 6 || ev.kind === 16) {
      const target = firstE(ev)
      const inner = embeddedNote(ev)
      if (inner?.id === target && inner.pubkey === me && !myText.has(target)) lent.set(target, rowFields(inner))
      if (target && (myText.has(target) || (onMyNote(ev, me) && !out(ev.pubkey)))) fold("repost", target, ev.pubkey, ev.created_at)
      continue
    }
    if (!TAGGING_KINDS.includes(ev.kind) || !aboutMe(ev, me, myIds)) continue
    if (!outside && (isMutedNote(ev, blocked) || out(ev.pubkey))) continue
    let kind = "mention"
    // A quote of your note with no `p` for you (Primal's mention `e`, noStrudel's `q` alone): "quoted your note".
    if (!tagsMe(ev, me)) kind = "quote"
    else if (ev.kind === ARTICLE_KIND) kind = "article"
    else if (ev.kind === HIGHLIGHT_KIND) kind = "highlight"
    else {
      const quoted = tag(ev, "q")
      // A Primal quote (`mention` `e` only); a reply that also quotes stays a reply.
      const mentioned = ev.kind === 1 && !replyTarget(ev.tags) ? mentionTarget(ev.tags) : null
      if ((quoted && myText.has(quoted)) || (mentioned && myText.has(mentioned))) kind = "quote"
      else if (ev.tags.some(t => (t[0] === "e" || t[0] === "E") && t[1])) kind = "reply"
    }
    singles.push({ id: ev.id, kind, actors: [ev.pubkey], created_at: ev.created_at, openId: ev.id, ...rowFields(ev), emojis: [], sats: 0, imagesBy: ev.pubkey })
  }
  const folded = [...folds].map(([key, f]) => ({ id: key, kind: f.kind, actors: uniq(f.actors), created_at: f.at, openId: f.target,
    preview: myText.get(f.target) ?? lent.get(f.target)?.preview ?? "", emojis: uniq(f.emojis), sats: f.sats,
    ...looked(myLook.get(f.target) ?? lent.get(f.target) ?? NONE), imagesBy: me }))
  const days = new Map()
  for (const f of follows) {
    // In your web only: a follower outside it is listed under Followers' ··· filter, not announced (Logen 2026-11-14).
    if (f.pubkey === me || blocked.has(f.pubkey) || out(f.pubkey)) continue
    const d = dayOf(f.at)
    days.set(d, [...(days.get(d) ?? []), f])
  }
  const followLines = [...days].map(([d, list]) => {
    const sorted = [...list].sort((a, b) => b.at - a.at)
    return { id: `follow-${d}`, kind: "follow", actors: uniq(sorted.map(f => f.pubkey)), created_at: sorted[0].at, openId: null, preview: "", emojis: [], sats: 0, images: [], media: [], link: null }
  })
  return [...singles, ...folded, ...(outside ? [] : followLines)].sort(byNewest)
}

/** The "Vault" list's filters: everything, or only what you might answer (replies, mentions, quotes). Outside your
 *  web is its own list (activityRows `outside`). */
export const activityFilter = (row, filter) => filter !== "mentions" || ["reply", "mention", "quote"].includes(row.kind)

/** Whether someone else's post tagging you shows in the Notes, Articles and Highlights tabs: inside your network, as
 *  Activity keeps it (isOutside; `trusted` null: no network check, for callers that have none). Likes and zaps, like
 *  Activity's, are never dropped as outside. */
const insideOf = (me, trusted) => (trusted ? pk => !isOutside(pk, me, new Set(), trusted) : () => true)

/** Notes: your own and the ones tagging you; "mine", your own only (the phone's ContentFilter all / mine). A Mentions
 *  filter here was the Vault page's again (Logen 2026-11-04); "tagged" still reads, for a caller that kept it. */
export function notesFor(own, inbound, me, filter, blocked = new Set(), trusted = null) {
  const mine = own.filter(e => NOTE_KINDS.includes(e.kind))
  const inside = insideOf(me, trusted)
  const myIds = new Set(mine.map(e => e.id))
  const tagged = inbound.filter(e => e.kind === 1 && e.pubkey !== me && aboutMe(e, me, myIds) && !blocked.has(e.pubkey) && inside(e.pubkey))
  const list = filter === "mine" ? mine : filter === "tagged" ? tagged : [...mine, ...tagged]
  return dedupe(list).sort(byNewest)
}

/** Recipes are articles tagged zapcooking or nostrcooking (the phone's recipesOnly). */
export const isRecipe = ev => (ev.tags ?? []).some(t => t[0] === "t" && /^(zapcooking|nostrcooking)$/i.test(t[1] ?? ""))

/** Articles: yours and the ones tagging you; "mine", yours only; "recipes", the recipes among them (a radio, not a toggle
 *  stacked on Yours, Logen 2026-11-04). */
export function articlesFor(own, inbound, me, filter, blocked = new Set(), trusted = null) {
  const yours = own.filter(e => e.kind === ARTICLE_KIND)
  if (filter === "mine") return dedupe(yours).sort(byNewest)
  const inside = insideOf(me, trusted)
  const list = [...yours, ...inbound.filter(e => e.kind === ARTICLE_KIND && e.pubkey !== me && tagsMe(e, me) && !blocked.has(e.pubkey) && inside(e.pubkey))]
  return dedupe(filter === "recipes" ? list.filter(isRecipe) : list).sort(byNewest)
}

export function highlightsFor(own, inbound, me, filter, blocked = new Set(), trusted = null) {
  const mine = own.filter(e => e.kind === HIGHLIGHT_KIND)
  if (filter === "mine") return dedupe(mine).sort(byNewest)
  const inside = insideOf(me, trusted)
  return dedupe([...mine, ...inbound.filter(e => e.kind === HIGHLIGHT_KIND && e.pubkey !== me && tagsMe(e, me) && !blocked.has(e.pubkey) && inside(e.pubkey))]).sort(byNewest)
}

/** What a highlight is from: the `r` link, else the `a` or `e` it points at. */
export function highlightSource(ev) {
  return tag(ev, "r") || tag(ev, "a") || tag(ev, "e") || ""
}

/** Media: every picture in your notes, newest first, with the note it came from.
 *  -> [{ url, noteId, created_at, item }] (`item`: for MediaImage, imageItem) */
export function mediaFor(own) {
  const seen = new Set()
  const out = []
  for (const ev of [...own].sort(byNewest)) {
    if (![1, ARTICLE_KIND].includes(ev.kind)) continue
    for (const url of imagesOf(ev)) {
      if (seen.has(url)) continue
      seen.add(url)
      out.push({ url, noteId: ev.id, created_at: ev.created_at, item: imageItem(url, ev.tags) })
    }
  }
  return out
}

/**
 * Likes: received (others' reactions on your notes, folded per note) or given (your own kind 7, one row each).
 * -> rows shaped like the Notifications screen's: { id, type, who, noteId, emoji, sats, created_at, events }
 */
export function likesFor(own, inbound, me, filter, blocked = new Set()) {
  if (filter === "given") {
    const given = own.filter(e => e.kind === 7)
    for (const e of given) rememberEmoji(e.tags)
    return given.sort(byNewest).map(e => ({ id: e.id, type: "reaction", who: [me], noteId: lastE(e), emoji: reactionEmoji(e.content), sats: 0, created_at: e.created_at, events: [e] }))
  }
  return groupNotifications(inbound.filter(e => e.kind === 7), me).filter(r => r.type === "reaction" && !r.who.every(w => blocked.has(w)))
}

/** The sender of a zap receipt: the author of its valid zap request (notifications.js zapRequest), else nobody.
 *  The `P` tag alone is written by the receipt's publisher, so it names no one. */
export const zapSender = ev => zapRequest(ev)?.pubkey || ""

/** Zaps: received (on your notes, folded per note) or given (receipts whose request you signed, from the network). */
export function zapsFor(given, inbound, me, filter, blocked = new Set()) {
  if (filter === "given") {
    return dedupe(given.filter(e => e.kind === 9735 && zapSender(e) === me)).sort(byNewest)
      .map(e => ({ id: e.id, type: "zap", who: [me], noteId: lastE(zapRequest(e) ?? e), emoji: "", sats: zapSats(e), created_at: e.created_at, events: [e], to: tag(e, "p") }))
  }
  return groupNotifications(inbound.filter(e => e.kind === 9735), me).filter(r => r.type === "zap" && !r.who.every(w => blocked.has(w)))
}

/**
 * Followers from kind 3 lists that name the user: each author's newest list counts, and only if it still has them.
 * -> [{ pubkey, at }] newest first. The phone reads its follower ledger; the web reads the lists themselves.
 */
export function followersOf(lists, me, blocked = new Set()) {
  const newest = new Map(), at = nowSec()
  for (const ev of lists) {
    if (!ev || ev.kind !== 3 || ev.pubkey === me || !HEX64.test(ev.pubkey ?? "") || !Array.isArray(ev.tags) || tooNew(ev, at)) continue
    const cur = newest.get(ev.pubkey)
    if (!cur || ev.created_at > cur.created_at) newest.set(ev.pubkey, ev)
  }
  // `followedAt`: when this browser first saw them follow (mergeLists), kept when they later edit their list.
  return [...newest.values()].filter(ev => tagsMe(ev, me) && !blocked.has(ev.pubkey)).map(ev => ({ pubkey: ev.pubkey, at: followedAtOf(ev) ?? ev.created_at, ...(ev.news === true ? { news: true, back: ev.back === true } : {}) })).sort((a, b) => b.at - a.at)
}

/** Followers in your web (no filter, "") or the rest ("outside"), by the Vault list's rule (activityRows `out`): it
 *  fails closed, an empty `trusted` puts everyone outside; null (no network, the tests) checks nobody. Logen 2026-11-14. */
export function followersFilter(list, filter, me, trusted = null) {
  const out = f => !!trusted && isOutside(f.pubkey, me, new Set(), trusted)
  return filter === "outside" ? list.filter(out) : list.filter(f => !out(f))
}
/** The followers the dot and the dashboard's +N count: those in your web. */
export const followersInWeb = (list, me, trusted) => followersFilter(list, "", me, trusted)

const SEEN = "nv-vault-followers-seen"
export const followersSeenAt = (me, storage = globalThis.localStorage) => Number(storage?.getItem(`${SEEN}:${me}`)) || 0
export const markFollowersSeen = (me, at, storage = globalThis.localStorage) => storage?.setItem(`${SEEN}:${me}`, String(at))

function dedupe(evs) {
  const seen = new Set()
  return evs.filter(e => e && !seen.has(e.id) && seen.add(e.id))
}

// ---- Reading and fetching ----

/** Events per read of Haven's stores. A full page means older ones may be left: readOlder asks for them. */
export const READ_PAGE = 500

/** How far ahead of this device's clock an event may be dated, as the apps and the relay (haven-go future_events.go,
 *  #1572). One dated later (a wrong clock) would top the newest-first lists, and a top-up asking "newer than the
 *  newest held" would ask for the future and get nothing more: the Vault froze that way (Logen 11-02). */
export const FUTURE_SKEW = 600
export const isFuture = (ev, now = nowSec()) => ev?.created_at > now + FUTURE_SKEW
const present = (evs, now = nowSec()) => evs.filter(e => !isFuture(e, now))
/** A `since` never later than the clock allows, so a stray future date can't hold new events back. */
export const clampSince = (since, now = nowSec()) => since ? Math.min(since, now + FUTURE_SKEW - 60) : since

const untilOf = until => until ? { until } : {}
const sinceOf = since => since ? { since: clampSince(since) } : {}

const OWN_KINDS = [...NOTE_KINDS, 7, HIGHLIGHT_KIND, ARTICLE_KIND]
/** Only what can be liked, reposted or zapped: the user's own likes left out, so a page of READ_PAGE reaches further
 *  back (Logen's newest 500 own events were 36% his likes, 8 days of notes; Live Vault, 2026-11-04). */
export const OWN_NOTE_KINDS = [...NOTE_KINDS, HIGHLIGHT_KIND, ARTICLE_KIND]
/** The user's own events the lists draw from, from Haven's outbox: the newest page, or the page before `until`. */
export async function readOwn(vault, me, { until, limit = READ_PAGE, kinds = OWN_KINDS } = {}) {
  const evs = await vault.outbox.query({ kinds, authors: [me], limit, ...untilOf(until) })
  return dedupe(present(evs))
}

/** What Haven's inbox already holds for the user (others' events that tag them), or [] when it has nothing, with the
 *  quotes of their notes this browser keeps (readQuotes: they don't tag the user, so `#p` never reads them back). */
export async function readInbound(vault, me, { until, limit = READ_PAGE, storage } = {}) {
  const quotes = readQuotes(me, storage).filter(e => !until || e.created_at <= until)
  if (!vault.inbox) return dedupe(present(quotes))
  return dedupe(present([...await vault.inbox.query({ kinds: INBOUND_KINDS, "#p": [me], limit, ...untilOf(until) }).catch(() => []), ...quotes]))
}

// ---- Quotes that don't tag the user (notifications.js fetchQuotes, vault-quotes.js) ----

/**
 * Quotes of the user's recent notes that don't tag them, from the network: kept in this browser (keepQuotes) and
 * offered to Haven's inbox (an engine that counts them takes them; an older one says no, which is fine), each batch to
 * `on`. -> events
 */
export async function fetchMyQuotes(vault, me, relays, { since, on = () => {}, ids, quotes = fetchQuotes, storage } = {}) {
  const list = ids ?? await myNoteIds(vault, me)
  if (!list.length) return []
  const evs = (await quotes(me, relays, list, { since: clampSince(since) }).catch(() => [])).filter(e => !isFuture(e))
  if (!evs.length) return []
  keepQuotes(me, evs, { storage, mine: new Set(list) })
  if (vault?.inbox) await storeEach(vault.inbox, evs)
  on(evs)
  return evs
}

/**
 * The page of the user's own events and inbox before the oldest of each already read (the phone's loadMore, which
 * pages its vault and inbox with `until`). `more` says which store may still hold older ones; a store whose last
 * read came back short is done. Events on the cursor's second are read again and dropped by id, so none is skipped.
 * -> { own, inbound, more: { own, inbound } }
 */
export async function readOlder(vault, me, { own, inbound, more = { own: true, inbound: true }, limit = READ_PAGE }) {
  const page = async (on, read, list) => {
    if (!on || !list.length) return { evs: [], more: false }
    const until = list.reduce((m, e) => Math.min(m, e.created_at), Infinity)
    const evs = await read(vault, me, { until, limit }).catch(() => [])
    const have = new Set(list.map(e => e.id))
    const fresh = evs.filter(e => !have.has(e.id))
    return { evs: fresh, more: evs.length >= limit && fresh.length > 0 }
  }
  const [o, i] = await Promise.all([page(more.own, readOwn, own), page(more.inbound, readInbound, inbound)])
  return { own: o.evs, inbound: i.evs, more: { own: o.more, inbound: i.more } }
}

// 100 writes at a time, not one round trip after another (sync.js storeAll). -> each write's answer
async function storeEach(route, evs) {
  const out = []
  for (let i = 0; i < evs.length; i += 100) out.push(...await Promise.all(evs.slice(i, i + 100).map(ev => route.event(ev).catch(() => ({ ok: false })))))
  return out
}

/**
 * Asks each relay on its own and hands each answer to `on` as it lands, so one slow relay never holds the list
 * back (one querySync over all of them waited ~8.5 s for the slowest). An event a faster relay already handed on is
 * dropped by id. Rejects only when every relay failed. `onSettled` is called once enough relays have answered, even
 * with nothing (settle-early.js), so an empty list needn't wait for the slowest. -> every event handed on, once all
 * have answered
 */
export async function eachRelay(relays, filter, on = () => {}, { maxWait = 8000, query = (r, f, o) => pool.querySync(r, f, o), onSettled, sinceFor, answered } = {}) {
  const seen = new Set(), all = [], urls = uniq(relays)
  const watch = onSettled ? settleWatch(urls.length, onSettled) : null // settle-early.js: empty answers count too
  let failed = 0, last
  await Promise.all(urls.map(async url => {
    // `sinceFor`: each relay asked from its own mark (relayMarks), not one `since` for all.
    const f = sinceFor ? { ...filter, ...sinceOf(sinceFor(url)) } : filter
    const started = nowSec()
    let evs
    try { evs = await query([url], f, { maxWait }) } catch (e) { failed++; last = e; watch?.failed(); return }
    // Dated ahead of the clock: never drawn or kept (FUTURE_SKEW).
    const now = nowSec()
    const fresh = evs.filter(e => e && !isFuture(e, now) && !seen.has(e.id) && seen.add(e.id))
    // An answer counts once it has been handed on, so a settled screen already shows what that relay sent.
    let kept = true
    if (fresh.length) { all.push(...fresh); kept = (await on(fresh)) !== false }
    // askRelay says whether the relay really finished (EOSE): querySync can't tell that from a timeout or a refusal.
    answered?.(url, { started, got: evs.length, since: f.since ?? 0, kept, complete: evs.complete !== false })
    watch?.answered()
  }))
  if (urls.length && failed === urls.length) throw last
  return all
}

/** querySync for one relay that also says whether it answered in full: `complete` is true only on its EOSE, not on
 *  a failed connection (querySync resolves [] then) or a timed-out wait (nostr-tools fires the same EOSE path). */
export const askRelay = (relays, filter, { maxWait = 8000, ...o } = {}) => new Promise(resolve => {
  const evs = [], t0 = Date.now()
  pool.subscribeEose(relays, filter, { ...o, maxWait, onevent: e => evs.push(e), onclose: reasons => {
    const eose = [].concat(reasons ?? []).every(r => (r?.reason ?? r) === "closed automatically on eose")
    resolve(Object.assign(evs, { complete: eose && Date.now() - t0 < maxWait - 100 }))
  } })
})

// ---- What each relay was last asked, kept in this browser ----

/** The Vault's asks that are kept between visits: "inbound" (Haven's inbox), "own" (likes and highlights, Haven's
 *  outbox) and "given" (zaps given, keepGiven). Follower lists keep their own (listsChecked). */
const MARKS = "nv-vault-relay-marks"
/** When each relay last answered `kind`'s ask in full, everything newer than the last mark kept: { url: at }. A
 *  reload asks each relay only from there (a minute's slack), not the newest page again (V-W2). */
export function relayMarks(me, kind, storage = globalThis.localStorage) {
  try {
    const v = JSON.parse(storage?.getItem(`${MARKS}:${kind}:${me}`) ?? "{}")
    return v && typeof v === "object" && !Array.isArray(v) ? v : {}
  } catch { return {} }
}
function markRelay(me, kind, url, at, storage) {
  try { storage?.setItem(`${MARKS}:${kind}:${me}`, JSON.stringify({ ...relayMarks(me, kind, storage), [url]: at })) } catch {}
}
/** Forgets `kind`'s marks: each relay is asked its newest page again. */
export function forgetMarks(me, kind, storage = globalThis.localStorage) {
  try { storage?.removeItem(`${MARKS}:${kind}:${me}`) } catch {}
}
/**
 * eachRelay's options for a marked ask. With `since` given, every relay is asked from it; else each from its own mark,
 * or whole when it has none or `held` is false (what the mark stands for isn't held here: a cleared store, a guest).
 * A mark moves to when a relay was asked once its answer is in and kept, and only when that answer covers everything
 * since the old mark: a whole ask (the newest page), or one from no later than the mark that came back short of the
 * page and finished (EOSE). A full page from a mark leaves a gap below it, so the mark stays and the next ask
 * starts there again.
 */
function marked(me, kind, { since, held = true, limit, storage = globalThis.localStorage }) {
  if (!me || !storage) return {}
  const marks = held ? relayMarks(me, kind, storage) : {}
  return {
    query: askRelay,
    sinceFor: url => since || (marks[url] ? marks[url] - 60 : 0),
    answered: (url, a) => {
      const mark = held ? marks[url] ?? 0 : 0
      if (!a.kept || !a.complete) return
      if (a.since ? mark && a.since <= mark && a.got < limit : true) markRelay(me, kind, url, a.started, storage)
    },
  }
}

const isZap = e => e.kind === 9735

/**
 * Others' events that tag the user from the network, kept in Haven's inbox. Each relay's answer is handed to `on`
 * as it lands; its zap receipts follow once `trust` has checked them (zaps.js trustedReceipts: it resolves the zap
 * service), so a forged one is never drawn or kept. A receipt that can't be checked now is drawn, not kept: the
 * screen checks it again. -> events
 */
export async function fetchInbound(vault, me, relays, { limit = 200, since, trust = async evs => evs, on = () => {}, query, onSettled, held = true, storage, quotes = true } = {}) {
  const keep = async evs => !vault.inbox || (await storeEach(vault.inbox, evs)).every(r => r.ok)
  // Marks only when Haven's inbox keeps what came: a reload reads it from there (relayMarks).
  const m = vault.inbox ? marked(me, "inbound", { since, held, limit, storage }) : {}
  // Quotes that don't tag the user, asked alongside (fetchMyQuotes); `quotes: false` leaves them out.
  const quoting = quotes ? fetchMyQuotes(vault, me, relays, { since, on, storage, ...(quotes === true ? {} : { quotes }) }).catch(() => []) : Promise.resolve([])
  const evs = await eachRelay(relays, { kinds: INBOUND_KINDS, "#p": [me], limit, ...(m.sinceFor ? {} : sinceOf(since)) }, async fresh => {
    const rest = fresh.filter(e => !isZap(e)), zaps = fresh.filter(isZap)
    let kept = true
    if (rest.length) { on(rest); kept = await keep(rest) }
    if (!zaps.length) return kept
    const checked = await trust(zaps).then(ok => ({ ok, sure: true }), () => ({ ok: zaps, sure: false }))
    if (checked.ok.length) { on(checked.ok); if (checked.sure) kept = (await keep(checked.ok)) && kept }
    // A receipt that couldn't be checked is drawn, not kept: this relay is asked for it again.
    return kept && checked.sure
  }, { ...m, ...(query ? { query } : {}), onSettled })
  return dedupe([...evs, ...await quoting])
}

/**
 * The user's own reactions and highlights from the network into Haven's outbox: Import Notes (sync.js syncOwn) only
 * brings notes and articles, and a like made on the phone never passes through this page. -> stored
 */
export async function fetchOwnExtras(vault, me, relays, { limit = 200, since, query, onSettled, held = true, storage } = {}) {
  let stored = 0
  const m = marked(me, "own", { since, held, limit, storage })
  // Each relay's answer is kept as it lands, so `onSettled` (settle-early.js) finds Haven holding what came so far.
  await eachRelay(relays, { kinds: [7, HIGHLIGHT_KIND], authors: [me], limit, ...(m.sinceFor ? {} : sinceOf(since)) }, async evs => {
    const r = await storeEach(vault.outbox, evs)
    stored += r.filter(x => x.ok).length
    return r.every(x => x.ok)
  }, { ...m, ...(query ? { query } : {}), onSettled })
  return stored
}

/** A whole ask's page per relay: no relay holds every list (8 relays at 500 gave 905 followers, Tidy's audit 11-20). */
export const FULL_LISTS_LIMIT = 500
/** A whole ask pages back with `until`, so a relay holding more than one page gives them all (Followers stopped at
 *  500, Vault tab review 11-27). At most this many pages (10,000 lists) per relay. */
export const MAX_LIST_PAGES = 20
/** A relay asked whole after another already answered whole is asked this small page first, and paged on only while
 *  a page brings at least LIST_NEW_SHARE of authors not yet held: relays mostly hold the same lists, ~19 KB each, and
 *  the first visit fetched the same 500 from every relay (46.6 MB). */
export const LIST_PROBE = 50
export const LIST_NEW_SHARE = 0.2
// Whole asks out now, per account and relay: the desktop's Your space panel and the Vault tab both ask on a first visit.
const asking = new Map()

/** One relay's whole set of kind 3 lists naming `me`, page by page with `until` (newest first); each page is handed
 *  to `hand` as it lands. `authors`: whose lists are already in hand, shared by the relays of one fetch (filled in
 *  here). `probe`: start small and stop once a page brings too few new authors. Events on a cursor's second are read
 *  again and dropped by id. -> every event the relay sent */
async function pageLists(url, me, { authors, probe, hand, query, maxWait = 8000 }) {
  const all = [], ids = new Set()
  let until = 0, size = probe ? LIST_PROBE : FULL_LISTS_LIMIT
  for (let page = 0; page < MAX_LIST_PAGES; page++) {
    const got = await query([url], { kinds: [3], "#p": [me], limit: size, ...untilOf(until) }, { maxWait })
    const now = nowSec()
    const fresh = got.filter(e => e && !ids.has(e.id) && ids.add(e.id))
    const kept = fresh.filter(e => !isFuture(e, now)) // dated ahead of the clock: never drawn or kept (FUTURE_SKEW)
    const added = kept.filter(e => !authors.has(e.pubkey)).length
    for (const e of kept) authors.add(e.pubkey)
    if (kept.length) { all.push(...kept); hand(kept) }
    if (got.length < size || !fresh.length) break // the relay has no older ones
    if (probe && added < LIST_NEW_SHARE * fresh.length) break // what's left there is mostly in hand already
    until = fresh.reduce((m, e) => Math.min(m, e.created_at), Infinity)
    size = FULL_LISTS_LIMIT
  }
  return all
}

/**
 * Kind 3 lists naming the user, from the network, each answer handed to `on` as it lands (compactLists).
 * A list is ~19 KB on average (up to ~75 KB) and every relay sends its own copy, so each relay is asked for the whole
 * set once per browser: after that, with no `since` given, only for lists dated after its last answered ask
 * (listsChecked, a minute's slack). A whole ask pages back with `until` (pageLists), and whole asks go to one relay
 * at a time: the first to answer is read to the end, each one after it only as far as it still brings new followers.
 * They merge into the kept ones (keepLists). Marks are per relay, so a relay added later still gets its whole ask.
 * A whole ask already out to a relay is joined, not repeated. -> every event handed on (once per id), once all have
 * answered
 */
export async function fetchFollowerLists(me, relays, { limit = FULL_LISTS_LIMIT, since, on = () => {}, query = (r, f, o) => pool.querySync(r, f, o), onSettled, storage = globalThis.localStorage } = {}) {
  // Safe only because this event came through pool.js (nostr-tools SimplePool passes verifyEvent).
  // If you ever call this with an event from another source, check `signed` first — a forged kind 3 invents followers.
  // `followedAt`, `news` and `back` are this browser's own notes (mergeLists): a relay can add any key to an event's JSON, and the
  // signature does not cover it.
  const hand = evs => on(compactLists(evs.map(({ followedAt, news, back, ...ev }) => ev), me))
  const urls = uniq(relays), marks = listsChecked(me, storage), seen = new Set(), all = []
  const watch = onSettled ? settleWatch(urls.length, onSettled) : null
  const fromOf = url => since || (marks[url] ? marks[url] - 60 : 0)
  const authors = new Set()
  let wholeDone = false, failed = 0, last
  const ask = async url => {
    const checked = marks[url] ?? 0, from = fromOf(url), key = `${me} ${url}`
    let evs
    try {
      if (!from && asking.has(key)) { evs = await asking.get(key); if (evs.length) hand(evs) }
      else if (!from) {
        const started = nowSec()
        const run = pageLists(url, me, { authors, probe: wholeDone, hand, query })
        asking.set(key, run)
        try { evs = await run } finally { if (asking.get(key) === run) asking.delete(key) }
        // A whole ask that brought nothing may have run out of time (querySync's maxWait), so it is asked whole again:
        // a relay with no lists costs nothing to ask.
        if (evs.length) markListsChecked(me, url, started, storage)
      } else {
        const started = nowSec()
        evs = await eachRelay([url], { kinds: [3], "#p": [me], limit, ...sinceOf(from) }, hand, { query })
        // The mark moves only when this ask covered everything since it: one from no later than the mark.
        if (checked && from <= checked) markListsChecked(me, url, started, storage)
      }
    } catch (e) { failed++; last = e; watch?.failed(); return }
    for (const e of evs) { authors.add(e.pubkey); if (!seen.has(e.id)) { seen.add(e.id); all.push(e) } }
    if (!from && evs.length) wholeDone = true
    watch?.answered()
  }
  const whole = urls.filter(u => !fromOf(u))
  await Promise.all([
    ...urls.filter(u => fromOf(u)).map(ask),
    (async () => { for (const u of whole) await ask(u) })(), // one relay at a time, so the next knows what's in hand
  ])
  if (urls.length && failed === urls.length) throw last
  return all
}

/** Zap receipts whose request the user signed (NIP-57 `P` tag), from the network, each relay's handed to `on` once
 *  `trust` has checked it. Most receipts carry the tag. */
export async function fetchGivenZaps(me, relays, { limit = 100, since, trust = async evs => evs, on = () => {}, query, held = true, storage } = {}) {
  const m = marked(me, "given", { since, held, limit, storage })
  return eachRelay(relays, { kinds: [9735], "#P": [me], limit, ...(m.sinceFor ? {} : sinceOf(since)) }, async evs => {
    let ok
    try { ok = await trust(evs) } catch { return false } // not checked: asked again next time
    if (ok.length) on(ok)
    return true
  }, { ...m, ...(query ? { query } : {}) })
}

const GIVEN = "nv-vault-given-zaps"
/** Zap receipts kept in this browser, newest first, at most this many: the screen draws zaps given from them on a
 *  reload, and the relays are asked only for newer ones (relayMarks "given"). */
export const KEEP_GIVEN = 300
/** The zaps given this browser holds for `me` (already checked by the trust that drew them), or []. */
export function readGiven(me, storage = globalThis.localStorage) {
  try {
    const v = JSON.parse(storage?.getItem(`${GIVEN}:${me}`) ?? "[]")
    return Array.isArray(v) ? v.filter(e => e?.kind === 9735 && typeof e.id === "string") : []
  } catch { return [] }
}
/** Keeps the newest KEEP_GIVEN receipts. A full storage forgets the marks, so the next visit asks whole again. */
export function keepGiven(me, evs, storage = globalThis.localStorage) {
  const newest = dedupe(evs).sort((a, b) => b.created_at - a.created_at).slice(0, KEEP_GIVEN)
  try { storage?.setItem(`${GIVEN}:${me}`, JSON.stringify(newest)) } catch { forgetMarks(me, "given", storage) }
}

/**
 * The Vault's network round: inbound, follower lists, zaps given and the user's own likes and highlights, asked at
 * once, every relay on its own. Each answer is handed to `on` as it lands (`on.inbound`, `on.lists` and `on.given`
 * may be called once per relay), so the list on screen draws from the first answer and never waits on the slowest:
 * checking zaps given resolves every payee's zap service, ~20 s for 60 payees. `on.own` is called once, after the
 * user's own likes and highlights are in Haven. `on.settled(kind)` ("inbound", "lists", "own") is called once
 * enough relays answered that kind, even with nothing (settle-early.js), so an empty mode needn't wait on the
 * slowest relay; zaps given still wait for every payee check. `since` asks only for what came after it; without it,
 * each relay is asked from its own mark (relayMarks) for each kind `held` says is kept here. -> once all are done,
 * the first error, or null
 */
export async function fetchVault(vault, me, relays, { trust = async evs => evs, on = {}, fetchers = {}, since, held = {} } = {}) {
  const f = { fetchInbound, fetchFollowerLists, fetchGivenZaps, fetchOwnExtras, ...fetchers }
  const hand = cb => evs => { if (evs?.length) cb?.(evs) }
  const settled = kind => () => on.settled?.(kind)
  const results = await Promise.allSettled([
    f.fetchInbound(vault, me, relays, { trust, since, held: held.inbound ?? true, on: hand(on.inbound), onSettled: settled("inbound") }),
    f.fetchFollowerLists(me, relays, { since, on: hand(on.lists), onSettled: settled("lists") }).catch(() => []),
    f.fetchGivenZaps(me, relays, { since, trust, held: held.given ?? true, on: hand(on.given) }).catch(() => []),
    f.fetchOwnExtras(vault, me, relays, { since, held: held.own ?? true, onSettled: settled("own") }).catch(() => 0).then(n => on.own?.(n)),
  ])
  return results.find(r => r.status === "rejected")?.reason ?? null
}

// ---- Follower lists kept in this browser ----

/**
 * Kind 3 lists cut down to what Followers needs: each author's newest, with only a `p` tag for the user when it
 * still names them. A full list is ~50 KB and a big account has 1,000s of followers; the cut one is ~150 bytes,
 * small enough to keep between visits (keepLists) and to hand the screen.
 */
export function compactLists(lists, me, at = nowSec()) {
  const newest = new Map()
  for (const ev of lists) {
    if (!ev || ev.kind !== 3 || !HEX64.test(ev.pubkey ?? "") || !Array.isArray(ev.tags) || tooNew(ev, at)) continue
    const cur = newest.get(ev.pubkey)
    if (!cur || ev.created_at > cur.created_at) newest.set(ev.pubkey, ev)
  }
  return [...newest.values()].map(ev => ({ id: ev.id, kind: 3, pubkey: ev.pubkey, created_at: ev.created_at, tags: tagsMe(ev, me) ? [["p", me]] : [], ...(followedAtOf(ev) ? { followedAt: ev.followedAt } : {}), ...newsOf(ev, me) }))
}
// This browser's own marks on a kept list that still names the user (mergeLists): `news`, a follow it watched happen
// (FollowerSnapshot.isNews), and `back`, one who had left and came back (isReturning). Only a literal true counts.
const newsOf = (ev, me) => ev.news === true && tagsMe(ev, me) ? (ev.back === true ? { news: true, back: true } : { news: true }) : {}
// A list dated MAX_SKEW or more ahead of now is skipped, as newestList does (follows.js): signed far in the future, it
// would pin its author on top and, as the newest follow seen, keep "new followers" from ever showing anyone again.
const nowSec = () => Math.floor(Date.now() / 1000)
const tooNew = (ev, at) => !(ev.created_at < at + MAX_SKEW)
// A kept follow time can only be a whole second no later than the list it is kept on.
const followedAtOf = ev => Number.isInteger(ev.followedAt) && ev.followedAt > 0 && ev.followedAt <= ev.created_at ? ev.followedAt : undefined

/**
 * Newer follower lists over the ones held, per author. Someone who still follows the user keeps the time they were
 * first seen following (`followedAt`): editing their list for someone else is not a new follow, and must not move
 * their line to the top. -> compact lists
 */
export function mergeLists(prev, fresh, me) {
  const held = compactLists(prev, me)
  const by = new Map(held.map(l => [l.pubkey, l]))
  // A follow is news (the phone's New / Returning) only when this browser watched it happen: a list naming the user
  // that is newer than every list already held, from someone it held no list for, or held one without the user
  // (they came back). The first lists a browser keeps are the baseline: none of them is news.
  const top = held.reduce((t, l) => Math.max(t, l.created_at), 0)
  for (const l of compactLists(fresh, me)) {
    const cur = by.get(l.pubkey)
    if (cur && cur.created_at >= l.created_at) continue
    const { news, back, ...plain } = l
    if (cur?.tags.length && l.tags.length) by.set(l.pubkey, { ...plain, followedAt: followedAtOf(cur) ?? cur.created_at, ...(cur.news ? { news: true } : {}), ...(cur.back ? { back: true } : {}) })
    else if (l.tags.length && cur) by.set(l.pubkey, { ...plain, news: true, back: true })
    else if (l.tags.length && held.length && l.created_at > top) by.set(l.pubkey, { ...plain, news: true })
    else by.set(l.pubkey, plain)
  }
  return [...by.values()]
}

const LISTS = "nv-vault-follower-lists"
/** The follower lists this browser holds for `me` (compactLists), or [] when none or unreadable. */
export function readLists(me, storage = globalThis.localStorage) {
  try {
    const v = JSON.parse(storage?.getItem(`${LISTS}:${me}`) ?? "[]")
    return Array.isArray(v) ? compactLists(v, me) : []
  } catch { return [] }
}
/** Keeps the follower lists for the next visit. A full storage is not an error: the next visit asks the relays, the
 *  whole set again, since the check mark goes with lists that couldn't be kept. */
export function keepLists(me, lists, storage = globalThis.localStorage) {
  try { storage?.setItem(`${LISTS}:${me}`, JSON.stringify(compactLists(lists, me))) } catch { markListsChecked(me, null, 0, storage) }
}
const CHECKED = "nv-vault-follower-lists-checked"
/** When each relay last answered a whole or up-to-date ask for the follower lists (fetchFollowerLists): { url: at }.
 *  None when no lists are kept (cleared, or never kept): there is nothing to bring up to date. */
export function listsChecked(me, storage = globalThis.localStorage) {
  try {
    if (storage?.getItem(`${LISTS}:${me}`) == null) return {}
    const v = JSON.parse(storage.getItem(`${CHECKED}:${me}`) ?? "{}")
    return v && typeof v === "object" && !Array.isArray(v) ? v : {}
  } catch { return {} }
}
/** `at` 0 with no relay: forget every mark, so each relay is asked whole again. */
function markListsChecked(me, url, at, storage = globalThis.localStorage) {
  try {
    if (!url) return storage?.removeItem(`${CHECKED}:${me}`)
    let v = {}
    try { v = JSON.parse(storage?.getItem(`${CHECKED}:${me}`) ?? "{}") ?? {} } catch {}
    storage?.setItem(`${CHECKED}:${me}`, JSON.stringify({ ...v, [url]: at }))
  } catch {}
}

// ---- What the screen draws ----

/** The rows the current mode and filter show, newest first: built once per change of what they're built from. */
export function itemsFor(mode, filter, { own = [], inbound = [], given = [], followers = [], me, blocked = new Set(), trusted = null }) {
  switch (mode) {
    case "activity": return activityRows(inbound, me, { mine: own, follows: followers, blocked, trusted, outside: filter === "outside" }).filter(r => activityFilter(r, filter))
    case "notes": return notesFor(own, inbound, me, filter, blocked, trusted)
    case "articles": return articlesFor(own, inbound, me, filter, blocked, trusted)
    case "highlights": return highlightsFor(own, inbound, me, filter, blocked, trusted)
    case "media": return filter === "notes" ? mediaFor(own) : []
    case "likes": return likesFor(own, inbound, me, filter, blocked)
    case "zaps": return zapsFor(given, inbound, me, filter, blocked)
    case "followers": return followersFilter(followers, filter, me, trusted)
    default: return []
  }
}

/** Whose names a mode's rows show, in row order (the first two of a folded line, as Who draws them). */
export function peopleOf(mode, rows) {
  const out = []
  for (const r of rows) {
    if (mode === "activity") out.push(...r.actors.slice(0, 2))
    else if (mode === "likes" || mode === "zaps") out.push(...r.who.slice(0, 2), ...(r.to ? [r.to] : []))
    else if (mode === "followers") out.push(r.pubkey)
    else if (r.pubkey) out.push(r.pubkey)
  }
  return uniq(out.filter(pk => HEX64.test(pk ?? "")))
}

/** The newest moment a list on screen shows: inbound events and the follows among `lists`. 0 when it shows none. */
export function newestShown(inbound, lists = []) {
  let top = 0
  for (const e of inbound) if (e.created_at > top) top = e.created_at
  for (const l of lists) { const at = followedAtOf(l) ?? l.created_at; if (l.tags?.length && at > top) top = at }
  return Math.min(top, nowSec() + FUTURE_SKEW)
}

// ---- Coming back to the tab ----

/** The Vault tab as it was left, per account, for as long as this page lives: the phone keeps VaultTabView alive
 *  between tabs, so its list, mode, filter and scroll are where they were. A reload starts fresh. */
const kept = new Map()
export const keepVault = (me, state) => { kept.set(me, { ...state, at: Math.floor(Date.now() / 1000) }) }
export const keptVault = me => kept.get(me) ?? null
/** Where to ask the relays from when coming back: a minute before the tab was left, for relays' clocks and late
 *  arrivals. Ids already held are merged away. */
export const sinceKept = k => k?.at ? clampSince(Math.max(0, k.at - 60)) : undefined

export { replyTarget }
export { myNoteIds, readQuotes, keepQuotes }
