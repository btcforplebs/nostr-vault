// One live REQ per group relay (runtime weight round 3, RESEARCH/NV_WEB_RUNTIME_WEIGHT_2026_12_10.md: 53 REQs open at
// the end of a 10-minute visit, two per joined group: its metadata and its background chat, each held open only to
// hear what comes next). A group's own REQs still read what is stored (per group, as the limits are per group); once
// one reaches EOSE it is closed and folded into the relay's single live REQ, which asks for everything new from now on
// for every folded group at once: metadata by `#d`, chat and admins' deletes by `#h`.
// - The live REQ is rebuilt (a moment after the last change) when a group folds in or leaves; it asks again from the
//   last time it was opened, less FOLD_SLACK for clocks and slow sends (events read twice are deduped by the receivers).
// - A relay that refuses it (CLOSED that isn't the connection going) gets each group's REQ back, per group, for the
//   rest of the connection: one group the relay won't show this reader must not hide the others' messages.
// - A redial (groups.js open) closes it and each group reads what it missed with its own REQ again, then folds.
// - The open chat's history and the join/request watches are never folded (they have their own limits or end).
import { GROUP_KINDS } from "./group-ref.js"
import { ADMIN_KINDS } from "./group-admin.js"

/** Seconds asked for again before the last time the live REQ opened: relay and phone clocks drift, and a message
 *  stamped a little before it reached the relay (a slow send) still counts as new. */
export const FOLD_SLACK = 300
/** Wait this long after a change before the live REQ is rebuilt (each group's EOSE comes on its own). */
export const foldTimings = { debounce: 300 }

// relay29/khatru refuses a filter that mixes the voice kind (39004) with 39000-39002 ("blocked: it's not allowed to mix
// metadata kinds with others", groups.hzrd149.com 2026-12-10), as group-ref.js metadataFilters keeps them apart; separate
// filters in one REQ are fine there, on pyramid and on chat.wisp.talk.
const GROUP_META = [GROUP_KINDS.metadata, GROUP_KINDS.admins, GROUP_KINDS.members], VOICE = [GROUP_KINDS.voiceParticipants]
const META_KINDS = [...GROUP_META, ...VOICE]
const CHAT_KINDS = [GROUP_KINDS.chat, ADMIN_KINDS.deleteEvent]
const META = new Set(META_KINDS), CHAT = new Set(CHAT_KINDS)
const nowS = () => Math.floor(Date.now() / 1000)

/** A REQ role that folds: the metadata and the background chat. */
export const foldable = s => s.role === "metadata" || s.role === "content"

/** The live REQ's filters for the folded subs `list` (from the oldest `liveFrom` less FOLD_SLACK), or [] if none. */
export function liveFilters(list) {
  if (!list.length) return []
  const since = Math.max(0, Math.min(...list.map(s => s.liveFrom)) - FOLD_SLACK)
  const ids = role => [...new Set(list.filter(s => s.role === role).map(s => s.ref.id))].sort()
  const meta = ids("metadata"), chat = ids("content")
  return [
    ...(meta.length ? [{ kinds: GROUP_META, "#d": meta, since }, { kinds: VOICE, "#d": meta, since }] : []),
    ...(chat.length ? [{ kinds: CHAT_KINDS, "#h": chat, since }] : []),
  ]
}

/** The folded sub an event on the live REQ belongs to (by its kind and its `d` or `h` tag), or null. */
export function routeLive(ev, list) {
  const role = META.has(ev?.kind) ? "metadata" : CHAT.has(ev?.kind) ? "content" : ""
  if (!role) return null
  const id = ev.tags?.find(t => t[0] === (role === "metadata" ? "d" : "h"))?.[1]
  return list.find(s => s.role === role && s.ref.id === id) ?? null
}

/** The folded subs of a link. (`hooks` below: { live() -> still this link and account, receive(ev, s), dropped(why),
 *  isConnection(why), reopen(key), ourClose: Set }, from groups.js.) */
export function folded(l) { return [...l.subs.values()].filter(s => s.folded) }

/** `s` (keyed `key` on `l`) reached EOSE: close its REQ and fold it into the live one. False if it can't fold. */
export function fold(l, key, s, hooks) {
  if (l.noFold || !foldable(s) || !s.sub) return false
  hooks.ourClose.add(s.sub)
  try { s.sub.close() } catch {}
  s.sub = null
  s.folded = true
  s.liveFrom = nowS()
  schedule(l, hooks)
  return true
}

/** Something folded changed on `l`: rebuild the live REQ soon. */
export function schedule(l, hooks) {
  if (l.foldTimer) return
  l.foldTimer = setTimeout(() => { l.foldTimer = null; rebuild(l, hooks) }, foldTimings.debounce)
  l.foldTimer.unref?.()
}

/** Closes the live REQ and any rebuild waiting (a redial, the link closing). Folded subs stay marked; the caller
 *  reopens them. */
export function stopLive(l, ourClose) {
  if (l.foldTimer) { clearTimeout(l.foldTimer); l.foldTimer = null }
  if (l.live) { ourClose.add(l.live); try { l.live.close() } catch {} }
  l.live = null
}

function rebuild(l, hooks) {
  const list = folded(l)
  stopLive(l, hooks.ourClose)
  if (!list.length || !l.relay?.connected || !hooks.live()) return
  const filters = liveFilters(list)
  const opened = nowS()
  let sub = null
  try {
    sub = l.relay.subscribe(filters, {
      onevent: ev => { if (l.live === sub && hooks.live()) { const s = routeLive(ev, folded(l)); if (s) hooks.receive(ev, s) } },
      onclose: reason => {
        if (!sub || hooks.ourClose.has(sub) || l.live !== sub) return
        l.live = null
        const why = String(reason ?? "")
        if (hooks.isConnection(why)) return hooks.dropped(why)
        // Refused: every group asks on its own again, for the rest of this connection.
        l.noFold = true
        for (const [key, s] of [...l.subs]) if (s.folded) { s.folded = false; hooks.reopen(key) }
      },
    })
  } catch { sub = null }
  l.live = sub
  if (!sub) return hooks.dropped("connection failed")
  for (const s of list) s.liveFrom = opened
}
