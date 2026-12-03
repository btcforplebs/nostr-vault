// NAP-DM for napplets (plan P7, napplet/naps NAP-DM draft): the Messages napplet reads and sends the user's direct
// messages through the shell's own DM stack (net/dms.js). Keys, decryption, NIP-42 AUTH and NIP-17 sealing and gift
// wrapping all stay here; a napplet only ever sees decrypted text it was allowed to see, and never an event, a wrap or
// a key. Pure apart from `deps`, so node tests drive it with fakes.
//   dm.status          -> { available, ownerPubkey, implementations, capabilities }
//   dm.conversations   -> newest first, blocked people out, { id: peer pubkey, participants, unread, updatedAt } plus
//                         our extensions `request` (a stranger's: the classic Requests list), `last` (preview) and
//                         `follows` (you follow them: their photos load without a tap, as on the classic thread).
//                         Our query extensions: `query` (the classic on-device search, net/dm-search.js: names and
//                         message text, nothing asked of a relay; a row's `hit` is the newest matching message) and
//                         `ids` (these people's rows even with no message yet: a brand-new conversation's name), and
//                         `people` (a name typed in New message: matching people as rows, follows first, then a
//                         NIP-50 search; never someone blocked; a stranger's row has no avatar, so nothing loads).
//   dm.messages        -> one conversation, oldest first, a page from the newest end; reading it marks it read
//   dm.send            -> one recipient (NIP-17 direct; no groups, as on the classic page), through sendMessage. Our
//                         extension `photo` (a Blob): the shell redraws it without its metadata, uploads it to your
//                         media servers and sends its link after the text, the classic thread's own path (dm-photo.js).
//                         Our extension `retry` (a failed message's id): Try again, the classic thread's own resend
//                         (net/dms.js); with `discard: true`, Remove instead (the bubble goes, nothing is sent).
//                         Only your own failed messages to that recipient.
//                         A send that fails answers ok: false with the reason on the message (`message.error`), never
//                         as the result's `error`: the shim drops the whole answer for that, the failed id with it,
//                         and a Try again would have nothing to name.
//   dm.subscribe/unsubscribe, and dm.message pushed for each new message after the subscription began
// DMs are vault-private: only our own (first-party) napplet, the Messages screen itself, reads or sends them. An outside
// napplet gets nothing, whatever it was granted (Logen, 2026-11-14). The ask before a send stays as a second wall.
import { seesPrivate } from "./policy.js"
import { conversations, threadShown } from "../net/dms.js"
import { splitConversations } from "../net/dm-trust.js"
import { searchChats } from "../net/dm-search.js"
import { isPeerId, isRoom, membersOf } from "../net/dm-room.js"
import { knownNames } from "../net/mention-refs.js"
import { dmReactionsFor, pickAction } from "../net/msg-reactions.js"

const HEX = /^[0-9a-f]{64}$/
export const PAGE = 50, MAX_PAGE = 200, MAX_TEXT = 20000, MAX_DM_SUBS = 4, MAX_QUERY = 200, MAX_IDS = 20
export const MAX_PHOTO = 50 * 1024 * 1024 // a picked photo before it's redrawn; what goes up is far smaller
export const MAX_VIDEO = 100 * 1024 * 1024 // a video goes up as it is, encrypted (+16 bytes): dm-file.js MAX_FILE
// Several photos picked at once go as one send each, in order. A message's time is whole seconds, so two in the same
// second could sort either way on their side: a send waits until the clock is past the newest one it sent that
// person (the kind 15 of a "words + photo" is stamped +1 s, net/dms.js), never longer than this.
export const MAX_SPACING_MS = 2500
const sleep = ms => new Promise(r => setTimeout(r, ms))

export const statusOf = m => (m.failed ? "failed" : m.pending ? "sent" : null)
/** A message as NAP-DM has it. Our extension `names`: { pubkey: name } for the people its text names
 *  (nostr:npub / nprofile) whose profile is already in memory (`profile`, deps.profile: never a fetch), so the
 *  Messages napplet can draw "@name" and leave a stranger as a short stub, as the classic thread does. */
/*  `reactions`: the message's chips (msg-reactions.js chipsFor: { emoji, url, count, mine, from }), when it has any. */
export const dmMessage = (m, me, profile, chips = []) => ({
  id: m.id, conversationId: m.peer, senderPubkey: m.from, createdAt: m.at, content: String(m.content ?? ""),
  status: m.failed ? "failed" : m.from === me ? "sent" : "received",
  ...(m.failed && m.missed?.length ? { missed: [...m.missed] } : {}), // a room message: who it didn't reach
  ...namesOf(m.content, profile),
  ...(chips.length ? { reactions: chips.map(c => ({ emoji: c.emoji, count: c.count, mine: c.mine, from: [...c.from], ...(c.url ? { url: c.url } : {}) })) } : {}),
})
const namesOf = (content, profile) => { const names = profile ? knownNames(content, profile) : {}; return Object.keys(names).length ? { names } : {} }
const page = (n, fallback = PAGE) => Math.min(Number.isInteger(n) && n > 0 ? n : fallback, MAX_PAGE)
const offset = c => { const n = Number(c); return Number.isInteger(n) && n >= 0 ? n : 0 }

/**
 * deps: { me, messages() -> Map, blocked() -> Set, trusted() -> Set, unread(messages) -> Map peer -> n,
 * profile(pk) -> { name, picture } | null, searchName(pk) -> text, follows(pk) -> bool, lookup(pks) (fetch names),
 * findPeople(query) -> Promise<[pk]> (dm-people.js),
 * onChange(cb) -> off, send(peer, text, photo?) -> Promise<message>, retry(id) -> Promise<message>, discard(id), markRead(list), ask({ napplet, what, detail }) -> bool,
 * randomId(), now() -> ms and sleep(ms) (tests) }
 */
export function dmHandler({ grant, who, deps, push }) {
  const subs = new Map() // subscriptionId -> { conversationId, seen: Set, off }
  const priv = seesPrivate(grant)
  const out = (m, body) => ({ type: `${m.type}.result`, id: m.id, ...body })
  const refuse = (m, error) => out(m, { error })
  // peer -> the newest created_at a send from here stamped: the next one to them waits until the clock is past it.
  const lastAt = new Map()
  const spaced = async peer => {
    const last = lastAt.get(peer)
    if (last === undefined) return
    const wait = Math.min(MAX_SPACING_MS, (last + 1) * 1000 - (deps.now?.() ?? Date.now()))
    if (wait > 0) await (deps.sleep ?? sleep)(wait)
  }
  const stamped = (peer, r) => {
    const at = Number(r.message?.createdAt)
    if (Number.isFinite(at)) lastAt.set(peer, Math.max(lastAt.get(peer) ?? 0, at))
    return r
  }

  // A message as the napplet gets it: its known names and its reactions' chips (deps.reactions: the DM state's).
  const msgOut = x => dmMessage(x, deps.me, deps.profile, deps.reactions ? dmReactionsFor(deps.reactions(), x.peer, { me: deps.me, blocked: deps.blocked() })(x.rid) : [])
  const participant = pk => {
    const p = deps.profile(pk)
    return { pubkey: pk, ...(p?.name ? { label: String(p.name).slice(0, 80) } : {}), ...(/^https:\/\//i.test(p?.picture ?? "") ? { avatar: p.picture } : {}) }
  }
  // Closed to sending: the person blocked, or in a room everyone else (a blocked member is still sent to: Apple #2948).
  const allBlocked = id => { const b = deps.blocked(); return membersOf(id).every(pk => b.has(pk)) }
  const nameOfConv = id => membersOf(id).map(pk => deps.profile(pk)?.name ?? "").filter(Boolean).join(", ")
  const line = x => ({ content: String(x.content ?? "").slice(0, 160), senderPubkey: x.from, createdAt: x.at })

  async function peoplePage(m) {
    if (typeof m.people !== "string" || m.people.length > MAX_QUERY) return refuse(m, `people: text, at most ${MAX_QUERY} characters`)
    const blocked = deps.blocked()
    const pks = (await (deps.findPeople?.(m.people) ?? [])).filter(pk => HEX.test(pk) && !blocked.has(pk))
    return out(m, { conversations: pks.map(pk => {
      const follows = !!deps.follows(pk), p = participant(pk)
      return { id: pk, kind: "direct", participants: [follows || pk === deps.me ? p : { pubkey: p.pubkey, ...(p.label ? { label: p.label } : {}) }], unread: 0, updatedAt: 0, follows, person: true }
    }) })
  }

  function conversationsPage(m) {
    if (m.people !== undefined) return peoplePage(m)
    if (m.query !== undefined && (typeof m.query !== "string" || m.query.length > MAX_QUERY)) return refuse(m, `query: text, at most ${MAX_QUERY} characters`)
    if (m.ids !== undefined && (!Array.isArray(m.ids) || m.ids.length > MAX_IDS || !m.ids.every(x => HEX.test(x ?? "")))) return refuse(m, `ids: at most ${MAX_IDS} hex pubkeys`)
    const all = deps.messages(), blocked = deps.blocked()
    const list = conversations(all, blocked)
    const { requests } = splitConversations(list, all, deps.me, deps.trusted())
    const isRequest = new Set(requests.map(c => c.peer))
    const unread = deps.unread(all)
    // A room (net/dm-room.js) is a "group" of its members, each with whether you follow them (their picture loads).
    const row = c => ({
      id: c.peer, kind: isRoom(c.peer) ? "group" : "direct",
      participants: isRoom(c.peer) ? membersOf(c.peer).map(pk => ({ ...participant(pk), follows: !!deps.follows(pk) })) : [participant(c.peer)],
      unread: unread.get(c.peer) ?? 0, updatedAt: c.last?.at ?? 0,
      request: isRequest.has(c.peer), follows: membersOf(c.peer).some(pk => !!deps.follows(pk)), last: c.last ? line(c.last) : null,
      ...(c.hit ? { hit: line(c.hit) } : {}),
    })
    // These people, with or without messages (a new conversation's name and face); a blocked one isn't offered.
    if (m.ids) {
      const ids = [...new Set(m.ids)].filter(pk => !blocked.has(pk))
      const unnamed = ids.filter(pk => !deps.profile(pk)?.name)
      if (unnamed.length) deps.lookup(unnamed)
      const by = new Map(list.map(c => [c.peer, c]))
      return out(m, { conversations: ids.map(pk => row(by.get(pk) ?? { peer: pk, last: null })) })
    }
    const shown = m.query ? searchChats(list, all, m.query, deps.searchName) : list
    const at = offset(m.cursor), n = page(m.limit)
    return out(m, { conversations: shown.slice(at, at + n).map(row), ...(at + n < shown.length ? { cursor: String(at + n) } : {}) })
  }

  function messagesPage(m) {
    if (!isPeerId(m.conversationId)) return refuse(m, "unknown conversation")
    const list = threadShown(deps.messages(), m.conversationId, { blocked: deps.blocked(), me: deps.me })
    const from = offset(m.cursor), n = page(m.limit)
    const end = list.length - from, start = Math.max(0, end - n)
    const slice = list.slice(start, end)
    if (!from) deps.markRead(list)
    return out(m, { messages: slice.map(x => msgOut(x)), ...(start > 0 ? { cursor: String(from + n) } : {}) })
  }

  // Our extension: dm.send { react: { messageId, emoji } } reacts to a message, or takes back your reaction with that
  // emoji (pickAction), as a held bubble does in the classic thread (dm-react.js). First-party napplets only.
  async function reactIn(m, peer) {
    if (!grant.firstParty || !deps.react) return refuse(m, "reactions: only Nostr Vault's own napplets")
    const { messageId, pick = false } = m.react ?? {}
    let emoji = m.react?.emoji, custom = null
    const msg = deps.messages().get(messageId)
    if (!msg || msg.peer !== peer || msg.pending || msg.failed || !msg.rid) return refuse(m, "react: a message in this conversation")
    if (allBlocked(peer)) return refuse(m, "you blocked them")
    // `pick`: the shell's own emoji picker (the feed's, your custom emoji included) chooses it.
    if (pick === true) {
      const got = await deps.pickEmoji?.()
      if (!got?.emoji) return out(m, { ok: false, message: { ...msgOut(msg), error: "no emoji picked" } })
      emoji = got.emoji; custom = got.custom ?? null
    }
    if (typeof emoji !== "string" || !emoji.trim() || [...emoji].length > 64) return refuse(m, "react: an emoji")
    const chips = dmReactionsFor(deps.reactions(), peer, { me: deps.me, blocked: deps.blocked() })(msg.rid)
    const a = pickAction(chips, emoji.trim())
    try {
      if (a.remove) await deps.unreact(peer, a.remove); else await deps.react(peer, msg, a.react, custom)
      return out(m, { ok: true, message: msgOut(msg) })
    } catch (e) { return out(m, { ok: false, message: { ...msgOut(msg), error: String(e?.message ?? e) } }) }
  }

  async function send(m) {
    const to = Array.isArray(m.recipients) ? [...new Set(m.recipients)] : []
    // A room: conversationId names it and the recipients are exactly its members (one wrap each, net/dms.js).
    const room = isRoom(m.conversationId) ? m.conversationId : null
    if (room) {
      const members = membersOf(room)
      if (!isPeerId(room) || to.length !== members.length || !members.every(pk => to.includes(pk))) return refuse(m, "recipients must be the conversation's members")
    } else {
      if (to.length !== 1 || !HEX.test(to[0])) return refuse(m, "one recipient (a hex pubkey), or a conversation's members")
      if (m.conversationId !== undefined && m.conversationId !== to[0]) return refuse(m, "conversationId must be the recipient")
    }
    const peer = room ?? to[0]
    if (m.retry !== undefined) return again(m, peer)
    if (m.react !== undefined) return reactIn(m, peer)
    const text = typeof m.content === "string" ? m.content.trim() : ""
    const photo = m.photo ?? null
    const video = photo instanceof Blob && /^video\//.test(photo.type)
    if (photo !== null && !(photo instanceof Blob && photo.size > 0 && (video ? photo.size <= MAX_VIDEO : photo.size <= MAX_PHOTO && (!photo.type || /^image\//.test(photo.type)))))
      return refuse(m, "photo: one image (at most 50 MB) or one video (at most 100 MB)")
    if ((!text && !photo) || text.length > MAX_TEXT) return refuse(m, "a message needs text or a photo, text at most 20000 characters")
    if (allBlocked(peer)) return refuse(m, "you blocked them")
    const shownText = photo ? `${text ? `${text}\n` : ""}(${video ? "video" : "photo"})` : text // as the classic thread shows one in flight
    if (!grant.firstParty && !(await deps.ask({ napplet: who, what: "dm-send", detail: { to: peer, name: nameOfConv(peer), content: shownText } })))
      return out(m, { ok: false, message: { id: `refused:${deps.randomId()}`, conversationId: peer, senderPubkey: deps.me, createdAt: Math.floor(Date.now() / 1000), content: shownText, status: "failed", error: "the user said no" } })
    await spaced(peer)
    try {
      const sent = await deps.send(peer, text, photo)
      return stamped(peer, out(m, { ok: true, message: msgOut(sent) }))
    } catch (e) {
      const kept = e?.failedId ? deps.messages().get(e.failedId) : null
      return stamped(peer, out(m, { ok: false, message: { ...(kept?.missed?.length ? { missed: [...kept.missed] } : {}), id: e?.failedId ?? `failed:${deps.randomId()}`, conversationId: peer, senderPubkey: deps.me, createdAt: Math.floor(Date.now() / 1000), content: shownText, status: "failed", error: String(e?.message ?? e) } }))
    }
  }

  // Try again (or Remove) a failed message of yours: the shell's own bubble, with the resend it keeps.
  async function again(m, peer) {
    const old = typeof m.retry === "string" ? deps.messages().get(m.retry) : null
    if (!old || old.from !== deps.me || !old.failed || old.pending || old.peer !== peer) return refuse(m, "no failed message of yours with that id")
    if (allBlocked(peer)) return refuse(m, "you blocked them")
    if (m.discard === true) { deps.discard(old.id); return out(m, { ok: true, message: { ...msgOut(old), removed: true } }) }
    if (!grant.firstParty && !(await deps.ask({ napplet: who, what: "dm-send", detail: { to: peer, name: nameOfConv(peer), content: String(old.content ?? "") } })))
      return out(m, { ok: false, message: { ...msgOut(old), error: "the user said no" } })
    await spaced(peer)
    try {
      return stamped(peer, out(m, { ok: true, message: msgOut(await deps.retry(old.id)) }))
    } catch (e) {
      const kept = e?.failedId ? deps.messages().get(e.failedId) : null
      return out(m, { ok: false, message: { ...msgOut(old), ...(kept?.missed?.length ? { missed: [...kept.missed] } : {}), id: e?.failedId ?? old.id, status: "failed", error: String(e?.message ?? e) } })
    }
  }

  function subscribe(m) {
    if (subs.size >= MAX_DM_SUBS) return refuse(m, `at most ${MAX_DM_SUBS} subscriptions`)
    if (m.conversationId !== undefined && !isPeerId(m.conversationId)) return refuse(m, "unknown conversation")
    const subscriptionId = deps.randomId()
    const seen = new Set(deps.messages().keys())
    const seenReactions = new Set(deps.reactions?.().keys() ?? [])
    const off = deps.onChange(() => {
      const blocked = deps.blocked()
      const shown = msg => !msg.pending && !(m.conversationId && msg.peer !== m.conversationId) && !(blocked.has(msg.from) && msg.from !== deps.me)
      for (const [id, msg] of deps.messages()) {
        if (seen.has(id)) continue
        seen.add(id)
        if (shown(msg)) push({ type: "dm.message", subscriptionId, message: msgOut(msg) })
      }
      // A reaction that landed: the message it names again, with its chips (the napplet redraws a message by id).
      const named = new Set()
      for (const [id, r] of deps.reactions?.() ?? []) {
        if (seenReactions.has(id)) continue
        seenReactions.add(id)
        if (r?.reaction?.target) named.add(`${r.peer} ${r.reaction.target}`)
        // A take-back: the messages its reactions were on (their chips lose one).
        if (r?.deletion) for (const x of deps.reactions().values()) if (x.peer === r.peer && x.reaction?.target && r.deletion.ids.includes(x.rid)) named.add(`${x.peer} ${x.reaction.target}`)
      }
      if (named.size) for (const msg of deps.messages().values()) if (named.has(`${msg.peer} ${msg.rid}`) && shown(msg)) push({ type: "dm.message", subscriptionId, message: msgOut(msg) })
    })
    subs.set(subscriptionId, { off })
    return out(m, { subscriptionId })
  }

  const handle = async m => {
    if (typeof m?.type !== "string" || typeof m.id !== "string") return undefined
    switch (m.type) {
      case "dm.status":
        return out(m, { available: priv, ...(priv ? { ownerPubkey: deps.me } : {}), implementations: priv ? ["nip17", "nip04-read"] : [], capabilities: priv ? ["conversations", "messages", "send", "subscribe"] : [] })
      case "dm.conversations": return priv ? conversationsPage(m) : refuse(m, "private: only Nostr Vault's own napplets")
      case "dm.messages": return priv ? messagesPage(m) : refuse(m, "private: only Nostr Vault's own napplets")
      case "dm.send": return priv ? send(m) : refuse(m, "private: only Nostr Vault's own napplets")
      case "dm.subscribe": return priv ? subscribe(m) : refuse(m, "private: only Nostr Vault's own napplets")
      case "dm.unsubscribe": { const s = subs.get(m.subscriptionId); s?.off(); subs.delete(m.subscriptionId); return out(m, { ok: !!s }) }
      default: return refuse(m, "unsupported")
    }
  }
  const close = () => { for (const s of subs.values()) try { s.off() } catch {} subs.clear() }
  return { handle, close }
}
