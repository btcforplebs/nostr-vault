// Who on your web is live, from what the relays and HiveTalk said: NIP-53 streams (kind 30311, red) and HiveTalk rooms
// (purple). The web twin of Apple Models/WotLiveSessions.swift and Android WotLiveSessions.kt; net/wot-live.js fetches.
// Pure.
//
// A session: { id, kind: "stream" | "room", title, source, members: [pk on your web, a stream's host first],
//   headcount (everyone in it), link (a page, or null), stream (what the app's player opens, or null),
//   unconfirmed: Set of members matched only by a short key prefix }
import { meshHost } from "./mesh-host.js"
import { decode } from "nostr-tools/nip19"
import { isBlockedStream, liveStream, streamLink } from "../readers/live.js"
import { provenGuest } from "../readers/live-host.js"
import { isLiveNow, tagValue } from "./wot-live-book.js"

/** HiveTalk's relays and API (https://relay.hivetalk.org/llms.txt). Honey announces its rooms on beeswax. */
export const HIVE_RELAYS = ["wss://beeswax.hivetalk.org", "wss://relay.hivetalk.org"]
export const HIVE_API = "https://relay.hivetalk.org/api/"
export const ROOM_KIND = 30312
/** The only host a room's Join may open: anyone can announce any room name, so a page elsewhere is never opened under a
 *  HiveTalk label (Tron, #3950). */
const HIVE_HOSTS = new Set(["honey.hivetalk.org"])
const HEX64 = /^[0-9a-f]{64}$/i
const urlOf = s => { try { return new URL(s) } catch { return null } }

const hivePage = s => { const u = urlOf(s); return u?.protocol === "https:" && HIVE_HOSTS.has(u.hostname) ? u.href : null }
const roomPage = name => `https://honey.hivetalk.org/meet/${encodeURIComponent(name)}`
const webPage = s => { const u = urlOf(s); return u && /^https?:$/.test(u.protocol) && !meshHost(u.href) ? u.href : null }
const linkOf = s => { try { return streamLink(s) } catch { return null } }

/**
 * The live streams whose host is on `web`, last started first (a host announces again every minute, so the event's own
 * time would keep swapping the rows). The host is who counts as live (readers/live-host.js), and a guest is a member only
 * with their own proof. A stream signed by someone you blocked, or naming them as host, shows nobody.
 */
export function streamSessions(events, { web, blocked, now }) {
  const started = ev => { const n = Number(tagValue("starts", ev.tags)); return Number.isFinite(n) ? n : 0 }
  const out = []
  for (const ev of events) {
    const s = liveStream(ev)
    if (!s || !isLiveNow(ev, now)) continue
    const { host } = s
    if (!web.has(host) || isBlockedStream(s, blocked)) continue
    const people = [...new Set([host, ...ev.tags.filter(t => t[0] === "p" && HEX64.test(t[1] ?? "")).map(t => t[1])])]
    const link = webPage(tagValue("streaming", ev.tags)) ?? linkOf(s)
    out.push({ at: started(ev), id: s.address, kind: "stream", title: s.title ?? "Live stream", source: link ? new URL(link).hostname.replace(/^www\./, "") : "Live",
      members: people.filter(pk => web.has(pk) && !blocked.has(pk) && (pk === host || provenGuest(ev, pk))), headcount: people.length, link, stream: s.streaming ? s : null, unconfirmed: new Set() })
  }
  return out.sort((a, b) => b.at - a.at || (a.id < b.id ? 1 : -1)).map(({ at, ...s }) => s)
}

/** The newest announcement (kind 30312) of each room. -> Map(name -> { title, page, status, createdAt }) */
export function announcesOf(events) {
  const out = new Map()
  for (const ev of events) {
    const room = tagValue("room", ev.tags)
    if (!room || out.get(room)?.createdAt >= ev.created_at) continue
    out.set(room, { title: tagValue("summary", ev.tags) ?? room, page: hivePage(tagValue("service", ev.tags)), status: tagValue("status", ev.tags), createdAt: ev.created_at })
  }
  return out
}

/** Rooms worth asking about: the ones HiveTalk says are running, then those announced open in the last day, newest
 *  first. A closed or private announcement never hides a running room: anyone can post one (Tron, #3954). */
export function roomsToAsk(running, announces, now, max) {
  const announced = [...announces].filter(([, a]) => !["closed", "private"].includes(a.status?.toLowerCase()) && a.createdAt >= now - 24 * 3600)
    .sort((a, b) => b[1].createdAt - a[1].createdAt).map(([name]) => name)
  return [...new Set([...running, ...announced])].slice(0, max)
}

/** The rooms /api/list-rooms says are running. */
export function roomNames(json) {
  const rows = Array.isArray(json) ? json : Array.isArray(json?.rooms) ? json.rooms : []
  return rows.map(r => (typeof r === "string" ? r : r?.name ?? r?.roomName ?? r?.room_name)).filter(n => typeof n === "string" && n && !n.startsWith("hw_"))
}

function hexKey(v) {
  if (typeof v !== "string") return null
  const t = v.trim().toLowerCase()
  if (HEX64.test(t)) return t
  if (t.startsWith("npub1")) try { return decode(t).data } catch {}
  return null
}

/** The people /api/list-users names: a full key where a row has one, else its identity's hex prefix (Honey's rows carry
 *  only the first 8 characters). Guests with a plain name are skipped. */
export function roomPeople(json) {
  const rows = Array.isArray(json) ? json : json?.participants ?? json?.users
  const out = new Set()
  for (const row of Array.isArray(rows) ? rows : []) {
    if (!row || typeof row !== "object") continue
    let meta = null
    try { meta = JSON.parse(row.metadata) } catch {}
    let key = null
    for (const v of [row.pubkey, row.attributes?.pubkey, meta?.pubkey, meta?.npub, row.identity]) if ((key = hexKey(v))) break
    const id = typeof row.identity === "string" ? row.identity.trim() : ""
    if (!key && /^[0-9a-f]{8,63}$/.test(id)) key = id
    if (key) out.add(key)
  }
  return [...out]
}

/** Your web by the first 8 characters of each key, built once per web. -> id => the one key it stands for, or null when
 *  none or several match */
export function prefixIndex(web) {
  const by = new Map()
  for (const pk of web) { const p = pk.slice(0, 8), have = by.get(p); if (have) have.push(pk); else by.set(p, [pk]) }
  return id => { const found = (by.get(id.slice(0, 8)) ?? []).filter(pk => pk.startsWith(id)); return found.length === 1 ? found[0] : null }
}

/** A room with someone on your web in it, or null. */
export function roomSession({ name, people }, { resolve, blocked, announce }) {
  const members = [], unconfirmed = new Set()
  for (const id of people) {
    const pk = resolve(id)
    if (!pk || blocked.has(pk) || members.includes(pk)) continue
    members.push(pk)
    if (id.length < 64) unconfirmed.add(pk)
  }
  if (!members.length) return null
  return { id: `hive:${name}`, kind: "room", title: name, source: "HiveTalk", members, headcount: people.length, link: announce?.page ?? roomPage(name), stream: null, unconfirmed }
}

/** Where each person is live: pk -> session, their stream before their room. */
export function byPerson(sessions) {
  const out = new Map()
  for (const kind of ["stream", "room"]) for (const s of sessions) if (s.kind === kind) for (const pk of s.members) if (!out.has(pk)) out.set(pk, s)
  return out
}

/** What the Live button and its list say with nobody live. */
export const emptyLine = looked => (looked ? "Nobody's live right now" : "Checking who's live…")

/** The list's and the card's words. A match by a short key prefix only is "Maybe". `name(pk)` -> string */
export const liveWords = {
  people(s, name) {
    if (s.kind === "stream") return name(s.members[0])
    const shown = s.members.slice(0, 2), more = s.members.length > 2 ? ` +${s.members.length - 2}` : ""
    return (shown.some(pk => s.unconfirmed.has(pk)) ? "Maybe " : "") + shown.map(name).join(", ") + more
  },
  detail: s => (s.kind === "room" ? `${s.title} · ${s.headcount.toLocaleString()} here` : s.title),
  headline: (s, pk) => (s.kind === "stream" ? `Live: ${s.title}` : s.unconfirmed.has(pk) ? `Maybe in this room: ${s.title}` : `In room ${s.title}`),
  place: s => (s.headcount > 1 ? `${s.source} · ${s.headcount.toLocaleString()} here` : s.source),
}
