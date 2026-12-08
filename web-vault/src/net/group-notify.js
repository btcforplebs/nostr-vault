// Group chat notifications while the tab is open (Tal's check, 12-06): a new message in one of the account's groups
// raises the same browser notification a DM does, under the same switches (Settings › Notifications, Direct Messages;
// Show message text), titled with the group's name, never "DM". A click opens that group. Groups are read app-wide
// already (net/groups.js startGroups); this only picks which new messages to show. Pure, so the tests drive it.

import { dmPreview, DM_AT_ONCE } from "./dm-notify.js"
import { groupKey } from "./group-ref.js"
import { groupPreviewText } from "./group-photo.js"
import { outsideLine } from "./group-web-fold.js"
import { mayAlert } from "./group-mute.js"
import { hasMutedWord } from "./web-gate.js"

const MARK = "nv-notify-group-mark"

/** The newest group message time already raised; the first time, now, so history loading on open never pops up. */
export function readGroupMark(me, { storage = globalThis.localStorage, now = Math.floor(Date.now() / 1000) } = {}) {
  let v = 0
  try { v = Number(storage?.getItem(`${MARK}:${me}`)) || 0 } catch {}
  if (v > 0) return v
  writeGroupMark(me, now, storage)
  return now
}
export function writeGroupMark(me, at, storage = globalThis.localStorage) {
  try { storage?.setItem(`${MARK}:${me}`, String(at)) } catch {}
}

/** A group's name as its rows show it: the relay's 39000, else the list's, else its id. */
export const groupName = (g, e) => g.groups?.get(groupKey(e.ref))?.info?.name || e.name || e.ref.id

/** The phone's address of a group's chat (GroupsSection.jsx groupHash, without pulling its sheets in). */
const hrefOf = ref => `#/group/${encodeURIComponent(groupKey(ref))}`

/**
 * Which group messages to raise. `g` is getGroups() for `me`. A message counts when someone else sent it after `mark`,
 * after what was already seen in that group (`seen`, MessagesTabs.jsx groupSeen), not from `blocked`, and not in the
 * group on screen (`onScreen`, a group key), not holding one of the muted words (`blocked.words`, the notes' whole-word
 * rule, as Apple's group alerts do), and not in a group muted here (`mutes`, group-mute.js groupMutes: a muted group
 * never, a Mentions only group only when it names `me`). Newest first, DM_AT_ONCE at most, else one summary. Every
 * message moves the mark, shown or not; one dated ahead of `now` can't hold it there. `foldOf` (message -> group-web-fold.js FOLDS
 * value): with Show message text on, a message from outside your web says its fold label, never its words.
 * -> { notices: [{ title, body, tag, href }], mark }
 */
export function groupNotices(g, me, { mark, seen = {}, blocked = new Set(), mutes = {}, onScreen = null, nameOf = () => "", now = Math.floor(Date.now() / 1000), showText = false, foldOf = null } = {}) {
  if (!me || g?.me !== me) return { notices: [], mark }
  const incoming = []
  for (const e of g.entries ?? []) {
    const key = groupKey(e.ref), st = g.groups?.get(key)
    for (const m of st?.messages ?? []) {
      if (!m || m.mine || m.from === me || !Number.isFinite(m.at) || m.at <= mark) continue
      incoming.push({ m, e, key })
    }
  }
  const next = Math.max(mark, Math.min(now, incoming.reduce((a, x) => Math.max(a, x.m.at), mark)))
  const fresh = incoming.filter(({ m, key }) => !blocked.has(m.from) && key !== onScreen && !(m.at <= (seen[key] ?? 0)) &&
    !hasMutedWord(m.text, blocked.words) && mayAlert(mutes, key, m, me)).sort((a, b) => b.m.at - a.m.at)
  if (!fresh.length) return { notices: [], mark: next }
  const who = pk => nameOf(pk) || "Someone"
  if (fresh.length > DM_AT_ONCE) {
    const groups = [...new Set(fresh.map(x => x.key))]
    const first = groupName(g, fresh[0].e)
    return { notices: [{
      title: `${fresh.length} new messages in ${groups.length > 1 ? "your groups" : first}`,
      body: groups.length > 1 ? `In ${first} and ${groups.length - 1} more` : `From ${who(fresh[0].m.from)}`,
      tag: "nv:group-summary", href: groups.length > 1 ? "#/messages" : hrefOf(fresh[0].e.ref),
    }], mark: next }
  }
  // The group's name is the title; the body is who wrote, and with Show message text on, what they wrote (a photo's
  // link never goes in: groupPreviewText makes it "Photo").
  const notice = ({ m, e }) => {
    const folded = showText && foldOf ? outsideLine(foldOf(m), m) : null
    const text = folded ?? (showText ? dmPreview(groupPreviewText(m.text)) : "")
    return { title: groupName(g, e), body: text ? `${who(m.from)}: ${text}` : `New message from ${who(m.from)}` }
  }
  return { notices: fresh.map(x => ({ ...notice(x), tag: `nv:group:${x.m.id}`, href: hrefOf(x.e.ref) })), mark: next }
}

/** Who wrote the account's group messages after `mark` (not the user): the names a notice may need. */
export const groupSenders = (g, me, mark) =>
  [...new Set((g.entries ?? []).flatMap(e => (g.groups?.get(groupKey(e.ref))?.messages ?? []).filter(m => !m.mine && m.from !== me && m.at > mark).map(m => m.from)))]

/** The group the user is looking at now (its key), or null. The phone's address is #/group/<key>; the desktop's is
 *  Messages with ?group=<key> (desktop/routes.js). */
export function groupOnScreen(doc = globalThis.document, hash = globalThis.location?.hash ?? "") {
  if (doc?.visibilityState !== "visible") return null
  const phone = /^#\/?group\/([^?]+)/.exec(hash)?.[1]
  const desk = /^#\/?messages(?:\/[^?]*)?\?(.*)$/.exec(hash)?.[1]
  try { return phone != null ? decodeURIComponent(phone) : desk != null ? new URLSearchParams(desk).get("group") : null } catch { return null }
}
