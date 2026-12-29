// What a group relay's page shows (screens/groups/GroupRelayPage.jsx), picked from what the relay sent. Pure, for tests.
// Apple twins: Models/Groups/RelayPage.swift, RelayServices.swift (PLANS/NV_GROUP_PAGES_MOCK_2026_12_26/SERVICES.md).
// One rule: a service is listed only when its check says yes. An error, a timeout or any other answer means no row, and
// nothing is ever called off. Two of the iPhone's rows aren't here, because the relay doesn't let a browser read their
// checks: Live streaming and Websites. File storage goes by its status alone (relay-page-checks.js).
import { plainReason } from "./auth-wording.js"
import { GROUP_KINDS, contentFilter, groupInfo, groupKey, groupMembers, isValidGroupId } from "./group-ref.js"
import { voiceParticipants } from "./groups-voice.js"
import { isPublicHost } from "./public-relay.js"

export const PYRAMID = "https://github.com/fiatjaf/pyramid"
/** Groups of one relay shown at most. */
export const MAX_GROUPS = 200

// ---- Addresses ----

/** The relay's page: a group's address with no group in it. */
export const relayPageHash = relay => `#/group/${encodeURIComponent(`${relay}'`)}`
/** `wss://host[:port]` as https, or null for a relay that isn't at its host's root. */
export function relayHttp(relay) {
  try {
    const u = new URL(relay)
    return u.protocol === "wss:" && u.pathname.replace(/\/+$/, "") === "" ? `https://${u.host}` : null
  } catch { return null }
}
/** A relay as a person writes it: no scheme. */
export const relayHost = relay => String(relay).replace(/^wss?:\/\//, "")

// ---- Its info page (NIP-11) ----

const HEX64 = /^[0-9a-f]{64}$/
const text = v => (typeof v === "string" ? v.trim() : "")
const picture = v => { try { const u = new URL(text(v)); return u.protocol === "https:" && isPublicHost(u.hostname) ? u.href : "" } catch { return "" } }

/** The parts of the document the page uses, or null when it isn't one. `key` signs the relay's groups; `self`: one of
 *  its special feeds has the same. */
export function relayInfo(doc) {
  if (!doc || typeof doc !== "object" || Array.isArray(doc)) return null
  const hex = v => { const k = text(v).toLowerCase(); return HEX64.test(k) ? k : "" }
  const nips = Array.isArray(doc.supported_nips) ? doc.supported_nips.map(Number).filter(Number.isInteger) : []
  return {
    name: text(doc.name).replace(/\s+/g, " ").slice(0, 100), about: text(doc.description).slice(0, 2000),
    icon: picture(doc.icon), banner: picture(doc.banner), key: hex(doc.self) || hex(doc.pubkey), self: hex(doc.self), nips,
    hostsCode: Array.isArray(doc.supported_grasps) && doc.supported_grasps.length > 0,
    isPyramid: text(doc.software) === PYRAMID,
  }
}

// ---- Services ----

/** In the page's order. `browse`: the page that lists what it holds. `quiet`: under "Behind the scenes". */
export const SERVICES = [
  { id: "voice", title: "Voice rooms", detail: "Talk out loud inside a group", who: "Members of each group" },
  { id: "files", title: "File storage", detail: "Keeps photos, videos and files", who: "Members upload, anyone with the link can open" },
  { id: "code", title: "Code hosting", detail: "Keeps code projects (git)", who: "Anyone can look", browse: "/grasp/" },
  { id: "search", title: "Search", detail: "Finds posts kept on this relay", who: "Anyone" },
  { id: "paidPosts", title: "Paid posts", detail: "Members can charge for a post", who: "Paying readers" },
  { id: "linkPreviews", title: "Link previews", detail: "Makes the little cards under links", who: "Members' apps", quiet: true },
]
/** Special feeds, in the page's order: each a relay of its own at a path of this one. */
export const FEEDS = [
  { kind: "inbox", title: "Inbox", detail: "Replies and mentions for members, spam filtered out" },
  { kind: "popular", title: "Popular", detail: "Posts members react to most" },
  { kind: "uppermost", title: "Top posts", detail: "Like Popular, but harder to get into" },
  { kind: "favorites", title: "Favorites", detail: "Posts members picked by hand" },
  { kind: "moderated", title: "Reviewed posts", detail: "Posts from outsiders that members approved" },
  { kind: "bookmarks", title: "Bookmarks", detail: "Posts members saved for later" },
  { kind: "internal", title: "Members only", detail: "A private feed for members" },
  { kind: "personal", title: "Private storage", detail: "Each member's own private space" },
]
const feedKind = kind => FEEDS.find(f => f.kind === kind)
export const feedTitle = feed => feed.name || feedKind(feed.kind)?.title || feed.kind
export const feedDetail = feed => feedKind(feed.kind)?.detail ?? ""
export const feedReaders = feed => (feed.readers === "anyone" ? "Anyone can read" : feed.readers === "members" ? "Members only" : "")
/** The address its posts are read at. Bookmarks has a list per member, and everyone's at /all. */
export const feedAddress = (feed, relay) => relay + feed.path + (feed.kind === "bookmarks" ? "/all" : "")

/** What the info page and the front page's menu say by themselves. -> [service id] */
export function listedServices(info, menu = []) {
  const has = path => menu.some(l => l.path === path), out = []
  if (info.hostsCode) out.push("code")
  if (info.nips.includes(50)) out.push("search")
  if (info.nips.includes(63) && has("/paywall")) out.push("paidPosts")
  if (has("/linkpreview")) out.push("linkPreviews")
  return out
}
export const inOrder = ids => SERVICES.map(s => s.id).filter(id => ids.includes(id))

/** The links to the relay's own pages in the front page's <nav>: [{ path, text }]. Only a plain one-part path counts: it
 *  is asked for next. Read as text, never put on the page. */
export function menuLinks(page) {
  const nav = /<nav[\s\S]*?<\/nav>/i.exec(String(page ?? ""))?.[0] ?? "", out = []
  for (const [, attrs, inner] of nav.matchAll(/<a\s([^>]*)>([\s\S]*?)<\/a>/gi)) {
    const path = /(?:^|\s)href=["']?(\/[A-Za-z0-9_-]+)\/?(?=["'\s]|$)/i.exec(attrs)?.[1]
    if (path) out.push({ path, text: inner.replace(/<[^>]*>/g, "").replace(/&nbsp;/g, " ").replace(/\s+/g, " ").trim() })
  }
  return out
}

/** The special feeds worth asking for: [{ kind, path }]. A renamed one reads "lux (popular)"; without brackets the path
 *  is the kind. Internal and personal are usually left out of the menu, so their usual paths are tried. */
export function feedCandidates(menu) {
  const found = new Map()
  for (const l of menu) {
    const kind = (/\(([^()]*)\)$/.exec(l.text)?.[1] ?? l.path.slice(1)).toLowerCase()
    if (feedKind(kind) && !found.has(kind)) found.set(kind, l.path)
  }
  for (const kind of ["internal", "personal"]) if (!found.has(kind)) found.set(kind, `/${kind}`)
  return FEEDS.filter(f => found.has(f.kind)).map(f => ({ kind: f.kind, path: found.get(f.kind) }))
}

/** `feed` once its own info page proved it is on, else null: one that is off can still answer 200, but only a real one
 *  has the relay's `self`. */
export function confirmedFeed(feed, info, relayInfo) {
  if (!info || !relayInfo.self || info.self !== relayInfo.self) return null
  const plain = ["", feed.kind, feed.path.slice(1).toLowerCase()].includes(info.name.toLowerCase())
  return plain ? { ...feed } : { ...feed, name: info.name }
}
/** A relay's answer to one unsigned read: `closed` its CLOSED reason, null for an EOSE. -> "anyone" | "members" | null */
export const readersOf = closed => (closed == null ? "anyone" : /^(auth-required|restricted)/i.test(plainReason(closed)) ? "members" : null)

// ---- Your group relays ----

/** Each relay of `refs` once, in their order: [{ url, joined }]. */
export function groupRelays(refs) {
  const count = new Map()
  for (const r of refs) count.set(r.relay, (count.get(r.relay) ?? 0) + 1)
  return [...count].map(([url, joined]) => ({ url, joined }))
}
export const joinedLine = n => (n === 1 ? "You're in 1 of its groups" : `You're in ${n} of its groups`)

// ---- The groups it lists ----

/** Anyone can read it and join it: the only groups whose chat is asked for its last message. */
export const isOpenGroup = info => !!info && !info.isClosed && !info.isPrivate

/** Every group the relay lists and its members, then who is in voice in a REQ of its own (relay29 refuses a REQ that
 *  mixes 39004 with the others, group-ref.js metadataFilters). */
export const LIST_FILTERS = [{ kinds: [GROUP_KINDS.metadata], limit: 500 }, { kinds: [GROUP_KINDS.members], limit: 500 }]
export const VOICE_FILTERS = [{ kinds: [GROUP_KINDS.voiceParticipants], limit: 500 }]
/** The newest message of each open group in `groups`, ten filters to a REQ. */
export function lastFilters(groups) {
  const filters = groups.filter(g => isOpenGroup(g.info)).map(g => contentFilter(g.ref, { limit: 1 })), out = []
  for (let i = 0; i < filters.length; i += 10) out.push(filters.slice(i, i + 10))
  return out
}

/** The groups of one relay, from its events. `key` signs them (NIP-11); without one a 39000 names the group and nothing
 *  else is believed, as in net/groups.js. */
export function groupBook(relay, key = "") {
  const metadata = new Map(), members = new Map(), voice = new Map(), last = new Map()
  const tag = (ev, name) => ev.tags?.find(t => Array.isArray(t) && t[0] === name)?.[1]
  const infoOf = id => { const ev = metadata.get(id); return ev ? groupInfo(ev, { relay, id }) : null }
  const keep = (book, id, ev) => { const had = book.get(id); if (had ? ev.created_at >= had.created_at : book.size < MAX_GROUPS) book.set(id, ev) }
  return {
    add(ev) {
      if (ev?.kind === GROUP_KINDS.chat) {
        const id = tag(ev, "h")
        if (isOpenGroup(infoOf(id))) last.set(id, Math.max(last.get(id) ?? 0, ev.created_at))
        return
      }
      const book = { [GROUP_KINDS.metadata]: metadata, [GROUP_KINDS.members]: members, [GROUP_KINDS.voiceParticipants]: voice }[ev?.kind]
      const id = book && tag(ev, "d")
      if (!isValidGroupId(id) || (key ? ev.pubkey !== key : book !== metadata)) return
      keep(book, id, ev)
    },
    /** [{ ref, info, members, voice, lastAt }], the most recently active first, then by name. One marked `hidden` isn't
     *  for listing: Pyramid leaves a deleted group behind that way too. */
    groups() {
      const out = []
      for (const [id, ev] of metadata) {
        if (ev.tags.some(t => t[0] === "hidden")) continue
        const ref = { relay, id }, info = groupInfo(ev, ref)
        if (!info) continue
        out.push({ ref, info, members: members.has(id) ? groupMembers(members.get(id), ref)?.length ?? null : null,
          voice: voice.has(id) ? voiceParticipants(voice.get(id), ref, key)?.length ?? 0 : 0, lastAt: isOpenGroup(info) ? last.get(id) ?? null : null })
      }
      return out.sort((a, b) => (b.lastAt ?? 0) - (a.lastAt ?? 0) || a.info.name.localeCompare(b.info.name) || (a.ref.id < b.ref.id ? -1 : 1))
    },
  }
}

/** One of yours as a card, from its own chat, which the app reads anyway. null until its details are in. */
export function ownGroup(ref, st) {
  if (!st?.info) return null
  return { ref, info: st.info, members: st.members?.length ?? null, voice: st.voiceHere?.length ?? 0, lastAt: isOpenGroup(st.info) ? st.messages?.at(-1)?.at ?? null : null }
}
/** The relay's groups you aren't in. */
export const otherGroups = (groups, mine) => { const keys = new Set(mine.map(groupKey)); return groups.filter(g => !keys.has(groupKey(g.ref))) }
