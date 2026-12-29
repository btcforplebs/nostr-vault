// The same private message in more than one gift wrap: a sender may make one per relay, or wrap it again when a relay was
// slow. Every wrap has its own id, while the message inside (the rumor) has one. By wrap id alone each copy was another
// bubble, another unread and another alert (iPhone and Mac: DMRepeat, #4403).
// Compared by the rumor id worked out here (dms.js unwrap), never the one the sender wrote, within one chat, and never by
// the words: two "ok"s are two messages. A kind 4, and a message kept before rumor ids were, has none to compare.

const key = m => `${m.peer} ${m.rid}`

/** For one account's opened messages and reactions (the Maps of dms.js's state, by wrap id). */
export function repeats() {
  const first = new Map() // chat and rumor id -> the message shown for it
  const ids = new Set() // wraps that only repeated one
  return {
    /** `m` is shown: a later wrap of it is a repeat. */
    shown(m) {
      if (m.rid && !first.has(key(m))) first.set(key(m), m)
      for (const id of m.also ?? []) ids.add(id)
    },
    /** The message already in `into` that `m` repeats, or null. `m`'s wrap id is put with it (`also`): if that is the
     *  wrap that was read once, the message is read (dm-read.js). */
    of(m, into) {
      const was = m.rid ? first.get(key(m)) : null
      if (!was || was.id === m.id || into.get(was.id) !== was) { if (was) first.delete(key(m)); return null }
      was.also = [...(was.also ?? []), m.id]
      ids.add(m.id)
      return was
    },
    has: id => ids.has(id),
    clear() { first.clear(); ids.clear() },
  }
}

/** Copies of one message kept as messages of their own, from before repeats were known: which go, and the one each
 *  repeats. The last kept stays: the oldest chunk is the first to be dropped, so it lasts as long as any copy did. Only
 *  what is certainly the same: the rumor id worked out here, in the same chat, with the same sender, words and time.
 *  -> Map id -> the id of the copy that stays */
export function savedCopies(messages) {
  const stays = new Map(), gone = new Map()
  for (const m of [...messages].reverse()) {
    if (!m.rid || m.legacy) continue
    const k = stays.get(key(m))
    if (!k) stays.set(key(m), m)
    else if (k.id !== m.id && k.from === m.from && k.at === m.at && k.content === m.content) gone.set(m.id, k.id)
  }
  return gone
}
