// What the Web of Trust tab's live rings know between rounds (net/wot-live.js): the newest event of each stream and who
// was last seen in each HiveTalk room. Kept while the tab is away, and in this browser between visits, so live people
// show at once. Time still ends them: a stream by isLiveNow, a room by ROOM_FRESH. The web twin of Apple
// Models/WotLiveBook.swift and Android WotLiveBook.kt. Pure.
import { LIVE_KIND, STALE_AFTER } from "../readers/live.js"
import { liveHost } from "../readers/live-host.js"

/** How long a room stands with no new answer from HiveTalk. */
export const ROOM_FRESH = 10 * 60
/** An event dated further ahead than this isn't taken: it would beat every real one after it. */
const AHEAD = 600
/** A little past STALE_AFTER: what a round asks for. */
export const since = now => now - STALE_AFTER - 60

/** A tag's first value, trimmed, or null when it is missing or blank. */
export function tagValue(name, tags) {
  const v = tags.find(t => t.length >= 2 && t[0] === name)?.[1]
  return typeof v === "string" && v.trim() ? v.trim() : null
}
const addressOf = ev => { const d = tagValue("d", ev.tags); return d ? `${LIVE_KIND}:${ev.pubkey}:${d}` : null }

/** On air by the apps' rule (LiveChat.isOnAir): says "live", its `ends` hasn't passed, republished within the hour. */
export function isLiveNow(ev, now) {
  if (tagValue("status", ev.tags) !== "live") return false
  const raw = tagValue("ends", ev.tags), ends = raw !== null && /^-?\d+$/.test(raw) ? Number(raw) : null
  if (ends !== null && ends <= now) return false
  return ev.created_at <= now + AHEAD && now - ev.created_at <= STALE_AFTER
}

export class WotLiveBook {
  constructor() {
    this.streams = new Map() // address -> newest event, ended ones too: an ended event must win over an older live one from a slower relay
    this.rooms = new Map() // room name -> { people: [key or key prefix], seenAt }
    this.heard = new Set() // streams some relay sent this round
  }

  /** A new round of asking: what can no longer be on air goes. */
  beginRound(now) {
    this.heard = new Set()
    for (const [a, ev] of this.streams) if (ev.created_at < since(now)) this.streams.delete(a)
    for (const [n, r] of this.rooms) if (r.seenAt < now - ROOM_FRESH) this.rooms.delete(n)
  }

  /** Takes a 30311 in, when its signature is good. -> true when it is news */
  take(ev, now) {
    const address = addressOf(ev)
    if (!address || ev.created_at > now + AHEAD || !liveHost(ev)) return false
    this.heard.add(address)
    const have = this.streams.get(address)
    if (have && have.created_at >= ev.created_at) return false
    this.streams.set(address, { id: ev.id, kind: LIVE_KIND, pubkey: ev.pubkey, created_at: ev.created_at, content: ev.content, tags: ev.tags, sig: ev.sig })
    return true
  }

  /** The round is over. When every relay answered in full, a stream none of them has any more is gone; else a relay that
   *  failed may still have it. */
  endRound(everyRelayAnswered) {
    if (everyRelayAnswered) for (const a of this.streams.keys()) if (!this.heard.has(a)) this.streams.delete(a)
  }

  /** The streams on air whose host is on `web`: asked for by name each round, so a busy relay's newest 300 can't push
   *  them out. -> [event] */
  onAir(web, now) { return [...this.streams.values()].filter(ev => web.has(liveHost(ev)) && isLiveNow(ev, now)) }

  /** HiveTalk's answer for one room; nobody in it takes it out. */
  setRoom(name, people, now) { if (people.length) this.rooms.set(name, { people, seenAt: now }); else this.rooms.delete(name) }

  /** HiveTalk's list came in: a room that isn't on it is over. */
  keepRooms(names) { for (const n of this.rooms.keys()) if (!names.has(n)) this.rooms.delete(n) }

  /** Rooms to show, fullest first. -> [{ name, people }] */
  freshRooms(now) {
    return [...this.rooms].filter(([, r]) => r.seenAt >= now - ROOM_FRESH).map(([name, r]) => ({ name, people: r.people }))
      .sort((a, b) => b.people.length - a.people.length || (a.name < b.name ? -1 : 1))
  }

  /** What is worth keeping: who on `web` is on air, and the rooms. -> text */
  save(web, now) {
    return JSON.stringify({ streams: this.onAir(web, now), rooms: [...this.rooms].filter(([, r]) => r.seenAt >= now - ROOM_FRESH) })
  }

  /** What `save` wrote, or an empty book when it can't be read. */
  static load(text, now) {
    const book = new WotLiveBook()
    try {
      const { streams, rooms } = JSON.parse(text)
      for (const ev of streams) if (typeof ev.pubkey === "string" && Number.isInteger(ev.created_at) && ev.tags.every(Array.isArray)) book.take(ev, now)
      for (const [name, r] of rooms) if (typeof name === "string" && Array.isArray(r.people) && r.seenAt <= now) book.rooms.set(name, { people: r.people.filter(p => typeof p === "string"), seenAt: r.seenAt })
    } catch {}
    return book
  }
}
