// Reacting to a DM, and taking it back (Messages step 4; the web twin of Apple DMService+ReactionSending, #2994).
// A reaction is a kind 7 rumor: content the emoji (or :shortcode: with its NIP-30 tag), the room's p set (so every
// member files it under the same chat), `e` the message's rumor id, `k` its kind. Sealed and gift-wrapped to each
// member and to yourself, exactly like a message. Taking it back is a kind 5 rumor naming the reaction's rumor id
// (`k` 7), sent the same way. It shows at once; if no relay of theirs takes it, it goes again and the call throws.
import { DEFAULT_RELAYS, pool, uniq } from "./pool.js"
import { authFor, cachedDmRelays, chatStore, cryptoFor, dmRelaysFor, dmSendRelays, extraRelays, keepOwnReaction, rumorFor, wrapFor } from "./dms.js"
import { isRoom, sendMembers } from "./dm-room.js"
import { dmTime } from "./dm-time.js"
import { isFileLink } from "./dm-file.js"
import { untilCancelled } from "../signer/signer-retry.js"
import { MAX_REACTION, parseReaction } from "./msg-reactions.js"

const PUBLISH_WAIT = { nip46: 20_000, other: 8000 }
const now = () => Math.floor(Date.now() / 1000)
const fixed = message => Object.assign(new Error(message), { fixed: true })
export const REACT_FAILED = {
  signer: "Your signer didn't sign the reaction, so it wasn't sent.",
  relays: "No relay took the reaction, so it wasn't sent.",
  partial: "Some people in this chat didn't get the reaction.",
  noTarget: "That message can't take a reaction yet.",
}

/** The tags of a reaction to `message` (its rumor id `rid` and content): `e`, `k` 14 or 15 (a file message), and the
 *  NIP-30 tag of a custom emoji (`custom`: { code, url }). The room's p tags go first (rumorFor). */
export function reactionTags(message, emoji, custom = null) {
  const tags = [["e", message.rid], ["k", isFileLink(String(message.content ?? "").trim()) ? "15" : "14"]]
  if (custom?.code && /^https:\/\//i.test(custom.url ?? "") && emoji === `:${custom.code}:`) tags.push(["emoji", custom.code, custom.url])
  return tags
}

/** React to `message` in `peer`'s chat with `emoji`. -> the reaction's rumor id */
export async function sendDmReaction(ctx, peer, message, emoji, { custom = null, ...opts } = {}) {
  if (!message?.rid) throw fixed(REACT_FAILED.noTarget)
  if (!emoji || [...emoji].length > MAX_REACTION) throw fixed(REACT_FAILED.noTarget)
  return sendQuiet(ctx, peer, 7, emoji, reactionTags(message, emoji, custom), opts)
}

/** Take back your reactions `ids` (their rumor ids) in `peer`'s chat. */
export async function removeDmReaction(ctx, peer, ids, opts = {}) {
  const list = [...new Set(ids ?? [])].filter(id => /^[0-9a-f]{64}$/.test(id))
  if (!list.length) return null
  return sendQuiet(ctx, peer, 5, "", [...list.map(id => ["e", id]), ["k", "7"]], opts)
}

async function sendQuiet(ctx, peer, kind, content, tags, { crypto, query, publish = (urls, ev, o) => pool.publish(urls, ev, o), chat, wait } = {}) {
  const me = ctx.session.pubkey
  const c = crypto ?? cryptoFor(ctx.session, { signer: ctx.signer })
  if (c.reason) throw fixed(`Can't react: ${c.reason}`)
  const members = isRoom(peer) ? sendMembers(peer, me) : [peer]
  if (members.reason) throw fixed(members.reason)
  const rumor = rumorFor(me, members, content, now(), { kind, tags })
  const env = { signer: untilCancelled(ctx.signer), crypto: c, me }
  // One signer request at a time, as a room's message seals.
  const wraps = new Map()
  try {
    for (const pk of members) if (pk !== me) wraps.set(pk, await wrapFor(rumor, env, pk))
    wraps.set(me, await wrapFor(rumor, env, me))
  } catch (e) { throw e?.fixed ? e : fixed(REACT_FAILED.signer) }
  const self = wraps.get(me)
  // Shown now under its own copy's wrap id, as a message is; that copy coming back is the same id.
  const entry = { id: self.id, rid: rumor.id, from: me, peer, content: "", at: dmTime(rumor.created_at), legacy: false,
    ...(kind === 7 ? { reaction: parseReaction(rumor) } : { deletion: { ids: tags.filter(t => t[0] === "e").map(t => t[1]) } }) }
  const wrapIds = [...wraps.values()].map(w => w.id)
  keepOwnReaction(entry, wrapIds)
  const lookup = uniq([...ctx.account.relays.read, ...ctx.account.relays.write, ...DEFAULT_RELAYS])
  const relaysOf = pk => query ? dmRelaysFor(pk, lookup, { query, fallback: ctx.account.relays.write }) : cachedDmRelays(pk, lookup, { fallback: ctx.account.relays.write })
  const ms = wait ?? (ctx.session.method === "nip46" ? PUBLISH_WAIT.nip46 : PUBLISH_WAIT.other)
  const put = (urls, ev) => Promise.allSettled(urls.map(url => Promise.race([
    publish([url], ev, { onauth: authFor(ctx, url) })[0],
    new Promise((_, no) => setTimeout(() => no(new Error("relay didn't answer")), ms)),
  ]))).then(r => r.some(x => x.status === "fulfilled"))
  // Theirs first: it counts as sent once every other member has it on a relay of theirs (a note to self: yours).
  const others = members.filter(pk => pk !== me)
  const took = await Promise.all(others.map(async pk => put(dmSendRelays(await relaysOf(pk).catch(() => [])), wraps.get(pk))))
  if (others.length && !took.some(Boolean)) { keepOwnReaction(entry, [], { drop: true }); throw fixed(REACT_FAILED.relays) }
  const partial = others.length && !took.every(Boolean)
  const mine = await relaysOf(me).catch(() => [])
  await Promise.all([put(uniq([...dmSendRelays(mine, { keepLocal: true }), ...extraRelays()]), self), (chat ?? chatStore(ctx.vault)).event(self).catch(() => {})])
  // Some members have it: it stays (theirs can't be taken back from here), and the screen says who may not see it.
  if (partial) throw fixed(REACT_FAILED.partial)
  return rumor.id
}
