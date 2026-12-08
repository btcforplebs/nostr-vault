// A reply in a group chat (Logen ca5d3a4d; Apple Models/Groups/GroupReply.swift, #3267): NIP-C7, what Flotilla, Chachi
// and 0xchat read. The reply's kind 9 carries `["q", <parent id>, <group relay>, <parent pubkey>]`, and a `p` for the
// parent's author so they hear of it (not when it's your own message). On receive an `e` marked `reply` (older
// clients) counts too. DMs use a plain e tag instead (dm-reply.js): a group message is a real event on a relay.
// No imports: groups.js reads this, and group-photo.js reads groups.js.

const HEX64 = /^[0-9a-f]{64}$/
const isId = v => HEX64.test(String(v ?? "").toLowerCase())

/** The tags a reply to `parent` ({ id, from }) adds; [] when there is no parent to name. */
export function groupReplyTags(parent, relay, me) {
  if (!isId(parent?.id) || !isId(parent?.from)) return []
  const pk = parent.from.toLowerCase()
  const tags = [["q", parent.id.toLowerCase(), String(relay ?? ""), pk]]
  if (pk !== String(me ?? "").toLowerCase()) tags.push(["p", pk])
  return tags
}

/** The id of the message `tags` reply to: the first q naming a 64-hex event id (a q can also be an naddr or an
 *  address, which isn't a chat reply), else an e marked `reply`; null when it isn't a reply. */
export function groupReplyOf(tags) {
  const list = Array.isArray(tags) ? tags : []
  const q = list.find(t => Array.isArray(t) && t[0] === "q" && isId(t[1]))
  if (q) return q[1].toLowerCase()
  const e = list.find(t => Array.isArray(t) && t[0] === "e" && t[3] === "reply" && isId(t[1]))
  return e ? e[1].toLowerCase() : null
}

/** What a quote shows in place of a parent still folded behind Reveal (group-web-fold.js): no words of it. */
export const HIDDEN_QUOTE = "Hidden: from outside your web"
