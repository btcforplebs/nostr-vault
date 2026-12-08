// Per-group mute (Logen 12-07; RESEARCH NV_GROUP_MUTE_CHECK §3): one picker per group, On / Mentions only / Mute for
// 1 hour / 8 hours / until turned back on. Kept in this browser only, per account, the way the read marks are
// (group-seen.js): nothing is signed, nothing goes in the kind 10000 list, so muting here does not mute the phone.
// A muted group raises no browser notice and stays out of the Messages count, the Messages tabs' Groups dot and the
// dock menu's dots; its own row keeps a grey dot and a bell-slash. A timed mute keeps its `until` and lapses on its own
// when read after it: no timer.
//
// Stored the way Android stores it (GroupMute.kt Store + GroupMuteRule.encode): one entry per account and group,
// key `nv-group-mute:<me>:<relay>|<group id>` (Android `mute:<account>:<relay>|<group id>`), value "MUTED:<epoch s>",
// "MUTED:" (until turned back on) or "MENTIONS:"; On is no entry.
import { decode } from "nostr-tools/nip19"

const PREFIX = me => `nv-group-mute:${me}:`
export const HOUR = 3600

/** The picker's choices, in order. `for`: seconds a timed mute lasts. */
export const MUTE_CHOICES = [
  { id: "on", label: "On" },
  { id: "mentions", label: "Mentions only" },
  { id: "1h", label: "Mute for 1 hour", for: HOUR },
  { id: "8h", label: "Mute for 8 hours", for: 8 * HOUR },
  { id: "forever", label: "Mute until I turn it back on" },
]

const now = () => Math.floor(Date.now() / 1000)

/** groupKey (`<relay>'<id>`, group-ref.js) <-> Android's `<relay>|<id>`. A group id never holds ' or |. */
export function storeTail(key) {
  const at = String(key ?? "").lastIndexOf("'")
  return at > 0 && at < key.length - 1 ? `${key.slice(0, at)}|${key.slice(at + 1)}` : null
}
export function keyOfTail(tail) {
  const at = String(tail ?? "").lastIndexOf("|")
  return at > 0 && at < tail.length - 1 ? `${tail.slice(0, at)}'${tail.slice(at + 1)}` : null
}

/** GroupMuteRule.encode / decode: { mode: "mentions" | "muted", until? } <-> "MENTIONS:" / "MUTED:" / "MUTED:<s>".
 *  decode -> null when unreadable (Android drops those too). */
export function encodeMute(m) {
  if (m?.mode === "mentions") return "MENTIONS:"
  if (m?.mode === "muted") return `MUTED:${m.until ?? ""}`
  return null
}
export function decodeMute(raw) {
  const at = typeof raw === "string" ? raw.indexOf(":") : -1
  if (at < 0) return null
  const mode = raw.slice(0, at), rest = raw.slice(at + 1)
  if (!/^(ON|MENTIONS|MUTED)$/.test(mode)) return null
  if (rest !== "" && !/^\d+$/.test(rest)) return null
  const until = rest === "" ? undefined : Number(rest)
  return mode === "ON" ? { mode: "on" } : mode === "MENTIONS" ? { mode: "mentions" } : until == null ? { mode: "muted" } : { mode: "muted", until }
}

const listeners = new Set()
export function onGroupMute(cb) { listeners.add(cb); return () => listeners.delete(cb) }

/** [m] as it stands at `at` (GroupMuteRule.effective): a lapsed timed mute, or anything not understood, is On
 *  (alerts are the safe side: a lost mute shows, it never hides). */
function effective(m, at) {
  if (m?.mode === "mentions") return { mode: "mentions" }
  if (m?.mode === "muted") {
    if (m.until == null) return { mode: "muted" }
    if (Number.isFinite(m.until) && at < m.until) return { mode: "muted", until: m.until }
  }
  return { mode: "on" }
}

/** A group's setting now -> { mode: "on" | "mentions" | "muted", until? }. */
export function groupMute(me, key, { storage = globalThis.localStorage, at = now() } = {}) {
  const tail = me && key ? storeTail(key) : null
  if (!tail) return { mode: "on" }
  let raw = null
  try { raw = storage?.getItem(PREFIX(me) + tail) } catch {}
  return effective(decodeMute(raw), at)
}

/** Every group's setting for the account, lapsed ones left out -> { [groupKey]: { mode, until? } }. */
export function groupMutes(me, { storage = globalThis.localStorage, at = now() } = {}) {
  const out = {}
  if (!me || !storage) return out
  const prefix = PREFIX(me)
  try {
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i)
      if (!k?.startsWith(prefix)) continue
      const key = keyOfTail(k.slice(prefix.length))
      const m = key && effective(decodeMute(storage.getItem(k)), at)
      if (m && m.mode !== "on") out[key] = m
    }
  } catch {}
  return out
}

/** Pick one of MUTE_CHOICES for a group. "on" removes the entry. */
export function setGroupMute(me, key, choice, { storage = globalThis.localStorage, at = now() } = {}) {
  const tail = me && key ? storeTail(key) : null
  const c = MUTE_CHOICES.find(x => x.id === choice)
  if (!tail || !c) return
  const k = PREFIX(me) + tail
  const m = c.id === "on" ? null : c.id === "mentions" ? { mode: "mentions" } : c.for ? { mode: "muted", until: at + c.for } : { mode: "muted" }
  try { m ? storage?.setItem(k, encodeMute(m)) : storage?.removeItem(k) } catch {}
  for (const f of listeners) f()
}

/** Which of MUTE_CHOICES is ticked (GroupMuteRule.isChoice): a timed mute ticks 1 hour while at most an hour is left,
 *  else 8 hours. */
export function choiceOf(m, { at = now() } = {}) {
  const s = effective(m, at)
  if (s.mode === "mentions") return "mentions"
  if (s.mode !== "muted") return "on"
  if (s.until == null) return "forever"
  return s.until - at <= HOUR ? "1h" : "8h"
}

/** The setting in words, for the row and the Notifications line (GroupMuteRule.label): "On", "Mentions only",
 *  "Muted for 23 min", "Muted for 8 h", "Muted". */
export function muteLabel(m, { at = now() } = {}) {
  const s = effective(m, at)
  if (s.mode === "mentions") return "Mentions only"
  if (s.mode !== "muted") return "On"
  if (s.until == null) return "Muted"
  const minutes = Math.floor((s.until - at + 59) / 60)
  return `Muted for ${minutes < 60 ? `${minutes} min` : `${Math.floor((minutes + 59) / 60)} h`}`
}

/** True when `m` (a group message, group-ref.js groupMessage) names `me`: a `p` tag, or nostr:npub / nprofile in its
 *  text (how every app writes a mention, GroupFrames.chatTags). */
export function mentionsMe(m, me) {
  if (!m || !me) return false
  const pk = String(me).toLowerCase()
  if ((m.ps ?? []).includes(pk)) return true
  for (const [, code] of String(m.text ?? "").matchAll(/nostr:((?:npub|nprofile)1[02-9ac-hj-np-z]+)/gi)) {
    try {
      const d = decode(code.toLowerCase())
      if ((d.type === "npub" ? d.data : d.data?.pubkey) === pk) return true
    } catch {}
  }
  return false
}

/** Whether this group message may alert: not in a muted group, and in a Mentions only group only when it names `me`. */
export function mayAlert(mutes, key, m, me) {
  const s = mutes?.[key]
  if (!s || s.mode === "on") return true
  if (s.mode === "mentions") return mentionsMe(m, me)
  return false
}

/** The groups that count toward the Messages dot / count and the dock's dots: `unread` (group-seen.js unreadGroups)
 *  without the muted ones. A Mentions only group counts (its row is unread, and it asked to be told about some). */
export function loudGroups(unread, mutes) {
  const out = new Set()
  for (const key of unread ?? []) if (mutes?.[key]?.mode !== "muted") out.add(key)
  return out
}
