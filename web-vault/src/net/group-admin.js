// The events a NIP-29 group's creator and admins send (create and admin tools, Logen 2026-12-03 "I want to be able to
// do it all in vault"): create (9007), edit the details (9002), remove a member (9001), delete a message (9005), make
// an invite code (9009) and delete the group (9008). Pure: no network, so tests and screens can use it.
// Apple twin: MediaLogic/GroupAdmin.swift (Tory); Android twin: data/model/groups/GroupAdmin.kt (Ted). Same ids, codes
// and share text on all three.
//
// relay29 and pyramid apply a 9002 as a whole replacement (nip29 moderation_actions.go EditMetadata.Apply): what it
// leaves out is cleared, `closed`, `private`, `livekit` and `supported_kinds` included. So every edit carries every
// field of the group's current relay-signed 39000 and changes only what the admin changed.
import { canonicalId, parseGroupRef } from "./group-ref.js"

export const ADMIN_KINDS = Object.freeze({ removeUser: 9001, editMetadata: 9002, deleteEvent: 9005, createGroup: 9007, deleteGroup: 9008, createInvite: 9009 })

/** Where a new group goes unless the creator picks another relay. */
export const DEFAULT_GROUP_RELAY = "wss://gang.nostrvault.app"

const pick = (chars, n, rand) => {
  const bytes = rand(n)
  return Array.from(bytes, b => chars[b % chars.length]).join("")
}
const randomBytes = n => globalThis.crypto.getRandomValues(new Uint8Array(n))

/** A fresh group id: 12 of a-z0-9, so it never needs escaping (NIP-29 leaves the id to the creator). */
export const newGroupId = (rand = randomBytes) => pick("abcdefghijklmnopqrstuvwxyz0123456789", 12, rand)
/** An invite code: 10 of a-z2-9 without look-alikes (0/o, 1/l/i), easy to read aloud. */
export const newInviteCode = (rand = randomBytes) => pick("abcdefghjkmnpqrstuvwxyz23456789", 10, rand)

/** 39000 tags about the event, or that an edit sets itself: never copied from the current 39000. */
const REPLACED = new Set(["d", "h", "-", "name", "about", "picture", "open", "closed"])

export const createTags = ref => [["h", ref.id]]

/**
 * The 9002 for `details` ({ name, about, picture, closed }) on top of the group's current 39000 tags (null right after
 * a create, when there is none yet): every other field (`private`, `restricted`, `livekit`, `supported_kinds`, `banner`
 * …) is kept. null when `current` is another group's 39000.
 */
export function editTags(ref, details, current) {
  if (current && current.find(t => t?.[0] === "d")?.[1] !== ref.id) return null
  const out = [
    ["h", ref.id],
    ["name", String(details.name ?? "").trim()],
    ["about", String(details.about ?? "").trim()],
    ["picture", String(details.picture ?? "").trim()],
    [details.closed ? "closed" : "open"],
  ]
  for (const t of current ?? []) if (Array.isArray(t) && typeof t[0] === "string" && !REPLACED.has(t[0])) out.push(t.slice())
  // A brand-new group says it is public, so the relay doesn't guess.
  if (!out.some(t => t[0] === "public" || t[0] === "private")) out.push(["public"])
  return out
}

/** The group's current fields as the edit sheet starts them (groupInfo shows the id when there is no name: don't send
 *  the id back as one). */
export function detailsOf(info, ref) {
  if (!info) return { name: "", about: "", picture: "", closed: false }
  return { name: info.name === ref.id ? "" : info.name, about: info.about ?? "", picture: info.picture ?? "", closed: !!info.isClosed }
}

const HEX64 = /^[0-9a-f]{64}$/
export const removeMemberTags = (ref, pk) => [["h", ref.id], ["p", String(pk).toLowerCase()]]
export const deleteMessageTags = (ref, id) => [["h", ref.id], ["e", String(id).toLowerCase()]]
export const inviteTags = (ref, code) => [["h", ref.id], ["code", code]]
export const deleteGroupTags = ref => [["h", ref.id]]

/** Whether `me` is in the group's relay-signed 39001 (groups.js only keeps a 39001 signed by the relay's own key). */
export const isGroupAdmin = (st, me) => !!me && !!st?.admins?.some(a => a.pubkey === String(me).toLowerCase())

/** `nostrvault://group?ref=<host'id>&code=<code>`, both percent-encoded (the Apple and Android shape). */
export const inviteLink = (ref, code) => `nostrvault://group?ref=${encodeURIComponent(canonicalId(ref))}&code=${encodeURIComponent(code)}`

/** What Share sends: the link, then the address and code on their own lines for typing into Join a group. */
export const inviteText = (name, ref, code) => `Join ${name} in Nostr Vault:\n${inviteLink(ref, code)}\n${canonicalId(ref)}\nInvite code: ${code}`

/** A pasted `nostrvault://group?ref=…&code=…` -> { ref, code }, or null for anything else. */
export function parseInviteLink(text, opts) {
  const m = /^nostrvault:\/\/group\?(\S+)$/i.exec(String(text ?? "").trim())
  if (!m) return null
  const q = new URLSearchParams(m[1])
  const r = parseGroupRef(q.get("ref") ?? "", opts)
  return r.ref ? { ref: r.ref, code: q.get("code") ?? "" } : null
}

/** The message ids a 9005 takes out of `ref`'s chat, if it counts: only from the relay itself or an admin its 39001
 *  lists. */
export function deletedIds(ev, ref, admins, relayPk) {
  if (ev?.kind !== ADMIN_KINDS.deleteEvent || ev.tags?.find(t => t[0] === "h")?.[1] !== ref.id) return []
  const trusted = (!!relayPk && ev.pubkey === relayPk) || !!admins?.some(a => a.pubkey === ev.pubkey)
  if (!trusted) return []
  return ev.tags.filter(t => t[0] === "e" && HEX64.test(String(t[1]).toLowerCase())).map(t => String(t[1]).toLowerCase())
}

/** Deleted messages in a group's chat, as a REQ (its own, so it never uses up the chat's limit). */
export const moderationFilter = (ref, { limit = 100 } = {}) => ({ kinds: [ADMIN_KINDS.deleteEvent], "#h": [ref.id], limit })
