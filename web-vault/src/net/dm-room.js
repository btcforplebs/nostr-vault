// Multi-person NIP-17 messages (groups plan §4; Apple DMRoom.swift / DMRoomDelivery.swift, #2945 #2948). A kind 14
// names its sender (pubkey) and everyone it went to (p tags): NIP-17 calls that set a chat room. A conversation is
// keyed by everyone in it except the user, sorted. With one other person the key is still their pubkey, so every
// one-to-one thread, cache row and #/dm/<hex> link is unchanged; with more it is "room:<a>,<b>,…".
// Before this, a message to {you, Alice, Bob} filed under Alice's one-to-one thread and a reply went to Alice only:
// Bob was silently dropped (dms.js pTag took the first p).

const HEX64 = /^[0-9a-f]{64}$/
const PREFIX = "room:"
/** At most this many other people in a room you send to (Apple DMRoomDelivery): a room built from a stranger's rumor
 *  with hundreds of p tags must not turn one reply into hundreds of signer requests. */
export const MAX_ROOM = 25

/** The conversation id for `others` (pubkeys, the user left out): their pubkey alone, or "room:" + the sorted set. */
export function roomKey(others) {
  const set = [...new Set(others)].sort()
  return set.length === 1 ? set[0] : `${PREFIX}${set.join(",")}`
}

export const isRoom = id => typeof id === "string" && id.startsWith(PREFIX)

/** Everyone in a conversation but the user: [id] for a one-to-one, the members for a room ([] for a malformed one). */
export function membersOf(id) {
  if (!isRoom(id)) return id ? [id] : []
  const pks = id.slice(PREFIX.length).split(",")
  return pks.length >= 2 && pks.every(pk => HEX64.test(pk)) ? pks : []
}

/** A conversation id this page can open: a pubkey, or a room of 2+ pubkeys in roomKey's sorted form. */
export const isPeerId = id => isRoom(id) ? membersOf(id).length > 0 && roomKey(membersOf(id)) === id : HEX64.test(id ?? "")

/**
 * The conversation a kind 14/15 rumor belongs to, for the user `me`, or null when it isn't the user's. Mine: everyone
 * I sent it to (a note to self when that's only me). Theirs: only when a p tag names me; then the sender and every
 * other p.
 */
export function roomOf(rumor, me) {
  const ps = (rumor?.tags ?? []).filter(t => t[0] === "p" && HEX64.test(t[1] ?? "")).map(t => t[1])
  const names = ps.includes(me)
  if (rumor.pubkey === me) {
    const others = ps.filter(pk => pk !== me)
    return others.length ? roomKey(others) : names ? me : null
  }
  if (!names) return null
  return roomKey([rumor.pubkey, ...ps.filter(pk => pk !== me)])
}

/** Whether a conversation is hidden by `hidden` (blocked people, muted-word conversations): a one-to-one when its
 *  person is; a room when it is itself (a muted word) or when everyone else in it is blocked. */
export const convHidden = (id, hidden) => !!hidden && (hidden.has(id) || (isRoom(id) && membersOf(id).every(pk => hidden.has(pk))))

/** The people a send in `id` goes to, checked again (the id comes from a received rumor): 64-hex, never `me`, and
 *  for a room 2 to MAX_ROOM of them. -> [pubkeys], or a fixed sentence { reason } */
export function sendMembers(id, me) {
  const pks = membersOf(id)
  if (!isRoom(id)) return pks
  if (pks.includes(me) || pks.length < 2) return { reason: "That conversation can't be answered." }
  if (pks.length > MAX_ROOM) return { reason: `That conversation has more than ${MAX_ROOM} people, so it can't be answered here.` }
  return pks
}

/**
 * Seal and wrap `rumor` for every member and for the user's own copy, one signer request at a time (a bunker gets
 * one prompt at a time), before anything is published: a signer that refuses member 3 has sent nothing to members
 * 1 and 2. -> { wraps: Map member -> kind 1059, self } ; throws what wrapFor throws.
 */
export async function sealRoom(rumor, members, me, wrap) {
  const wraps = new Map()
  for (const pk of members) wraps.set(pk, await wrap(pk))
  return { wraps, self: await wrap(me) }
}

/**
 * Publish each member's wrap to that member's relays (`relaysOf`, in parallel) and tally them the way a one-to-one
 * send is tallied: a member has it once any of their relays took it. `publish(urls, ev)` -> { first: Promise, all }.
 * -> { delivered: [pk], missed: [pk], all: Promise<results> }
 */
export async function deliverToRoom(wraps, relaysOf, publish) {
  const members = [...wraps.keys()]
  const lists = await Promise.all(members.map(pk => Promise.resolve(relaysOf(pk)).catch(() => [])))
  const sends = members.map((pk, i) => (lists[i].length ? publish(lists[i], wraps.get(pk), pk) : null))
  const took = await Promise.all(sends.map(s => (s ? s.first.then(() => true, () => false) : false)))
  return {
    delivered: members.filter((_, i) => took[i]),
    missed: members.filter((_, i) => !took[i]),
    all: Promise.all(sends.map(s => (s ? s.all : []))).then(r => r.flat()),
  }
}

/** The failed room bubble's sentence (the screen names the people under it, from `missed`). */
export const roomNotDelivered = (missed, total) => missed.length === total ? "Not delivered: none of their relays took it." : `Not delivered to ${missed.length} of ${total} people.`
