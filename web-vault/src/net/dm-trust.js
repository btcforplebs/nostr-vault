// Who reaches the Messages inbox (the iPhone's DMTrust). A gift-wrapped DM is signed by a throwaway key, so every
// wrap tagged to the user arrives whoever sent it; only the opened message names the person, and this check runs on
// that real sender (dms.js `peer`).
//
// A conversation is in the inbox when the other person is in the user's Web of Trust out to the Follow Distance set
// in Settings › Who Can Reach You (1 to 5 hops, default 2: trust-settings.js followDistance; dmTrusted below) or when
// the user has written in it. Following the user is not trust: anyone can follow anyone. Everyone else waits
// under Requests, unread but silent (no badge), and answering moves the conversation into the inbox.
//
// Fails closed: with no trust graph yet (an empty set), only conversations the user wrote in reach the inbox.

import { isPublicKeyAccount } from "./secret-key-leak.js"
import { membersOf } from "./dm-room.js"

/**
 * Who Messages trusts at `hops` (Tod/Logen 12-02, one rule on every platform): 1 is your follows; 2 adds the people
 * they follow (`web`, notifications.js trustedWeb over the follows' lists); 3 to 5 add everyone the desktop Vault's
 * rank copy (rank-copy-store.js) puts that many hops out or nearer. Without a copy, 3 to 5 reach no further than 2.
 * -> Set of hex keys
 */
export function dmTrusted({ follows = [], web = new Set(), hops = 2, copy = null }) {
  if (hops <= 1) return new Set(follows)
  if (hops === 2 || !copy) return web
  const out = new Set(web)
  for (const rows of [copy.people, copy.globe]) for (const [pk, row] of rows ?? []) if (row?.hop >= 1 && row.hop <= hops) out.add(pk)
  return out
}

/** Whether `copy` can widen Messages past 2 hops (dmTrusted): the settings row says when it can't. */
export const reachesPastTwo = copy => !!copy && (copy.people?.size || copy.globe?.size) > 0

/** Whether a conversation with `counterparty` belongs in the inbox. `trusted` and `own` are Sets of hex keys. */
export function isInbox(counterparty, youWrote, trusted, own) {
  if (youWrote) return true
  const key = String(counterparty ?? "").toLowerCase()
  for (const o of own) if (String(o).toLowerCase() === key) return true
  // A key whose secret is published waits under Requests: anyone can write as it (net/secret-key-leak.js).
  if (isPublicKeyAccount(key)) return false
  return trusted.has(key) || trusted.has(counterparty)
}

/** Whether a conversation (a person, or a room: dm-room.js) belongs in the inbox: a room does when anyone in it would
 *  on their own (Apple #2945), or when you wrote in it. */
export const convInbox = (id, youWrote, trusted, own) => membersOf(id).some(pk => isInbox(pk, youWrote, trusted, own))

/** Splits conversations into the inbox and Requests, keeping their order. -> { inbox, requests } */
export function split(conversations, trusted, own, counterparty, youWrote) {
  const inbox = [], requests = []
  for (const c of conversations) (convInbox(counterparty(c), youWrote(c), trusted, own) ? inbox : requests).push(c)
  return { inbox, requests }
}

/** The peers of conversations the user wrote in: any message from `me` there. */
export function wroteIn(messages, me) {
  const out = new Set()
  for (const m of messages.values()) if (m.from === me) out.add(m.peer)
  return out
}

/** The peers whose conversations are Requests, from the decrypted messages (dms.js state.messages). */
export function requestPeers(messages, me, trusted) {
  const wrote = wroteIn(messages, me)
  const own = new Set([me])
  const out = new Set()
  for (const m of messages.values()) if (!convInbox(m.peer, wrote.has(m.peer), trusted, own)) out.add(m.peer)
  return out
}

/** dms.js conversations rows split into the inbox and Requests. */
export const splitConversations = (list, messages, me, trusted) => {
  const wrote = wroteIn(messages, me)
  return split(list, trusted, new Set([me]), c => c.peer, c => wrote.has(c.peer))
}
