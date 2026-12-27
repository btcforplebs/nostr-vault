// The inbox kept between reloads and tabs (Logen, 2026-10-31): without it every reload asked the signer to open every
// message again, two requests each. What is kept is the opened messages, and the ids of wraps found not to be the
// user's, in chunks the signer encrypts to the user's own key (NIP-44, as a self-copy's seal is): never plain text.
// A reload asks the signer once per chunk instead of twice per message, and only that signer can open them.
// - Where: localStorage "nv-dm-cache:<pubkey>", one per account. Sign-out (haven/vault.js accountKeys: every key ending
//   ":<pubkey>"), removing the account and Reset Everything (net/reset-all.js isAppKey) delete it.
// - A chunk that doesn't open (the signer refused or didn't answer, or it isn't what was written) is dropped. Its
//   messages are opened from their wraps again as if never seen, and kept anew.
// - Written only while this account is still the signed-in one: a tab still running after another tab signed out
//   doesn't write it back.
import { loadSession } from "../session.js"
import { dmTime } from "./dm-time.js"
import { isPeerId } from "./dm-room.js"
import { emojiMap } from "./custom-emoji.js"
import { savedCopies } from "./dm-repeats.js"

const KEY = "nv-dm-cache"
const HEX64 = /^[0-9a-f]{64}$/
/**
 * A chunk's size, counted as it travels inside a JSON string (quotes and backslashes escaped). NIP-44 takes at most
 * 65,535 bytes. Through a bunker (NIP-46) a chunk rides inside a request, and its ciphertext comes back in the answer,
 * each NIP-44 again in a kind 24133 that relays cap at about 64 KB: there a chunk must stay small enough that both
 * the request and the answer fit (Tron, #1376). test/dm-cache.test.mjs measures it with the real BunkerSigner.
 */
export const CHUNK_BYTES = { nip46: 24_000, other: 60_000 }
export const chunkBytesFor = method => (method === "nip46" ? CHUNK_BYTES.nip46 : CHUNK_BYTES.other)
/** At most this many chunks (about 1.3 MB stored); past it the oldest goes, and its messages are opened again. */
export const MAX_CHUNKS = 16
/** How long a chunk gets to open before it counts as failed: the inbox doesn't wait on a signer that's away. */
export const OPEN_WAIT = 10_000
/** New messages are written this long after the last one arrived, so a burst is one signer request. */
export const WRITE_AFTER = 1500

export const cacheKey = me => `${KEY}:${me}`
const bytes = s => new TextEncoder().encode(JSON.stringify(s)).length // as it travels in a JSON string
// [id, from, peer, content, at, legacy, rid?, extra?]: the rumor id (what a reaction names) and a kind 7's
// { target, emoji, url }, a kind 5's { ids } (msg-reactions.js) or a message's { re: parent rid } (dm-reply.js) and
// { em: [[shortcode, url]] } (message-emoji.js) ride at the end, so rows kept before them still read.
const row = m => {
  const r = [m.id, m.from, m.peer, m.content, m.at, m.legacy ? 1 : 0]
  if (HEX64.test(m.rid ?? "")) r.push(m.rid)
  if (r.length === 7 && m.reaction) r.push({ t: m.reaction.target, e: m.reaction.emoji, ...(m.reaction.url ? { u: m.reaction.url } : {}) })
  else if (r.length === 7 && m.deletion) r.push({ d: m.deletion.ids })
  else if (r.length === 7) {
    const re = HEX64.test(m.replyTo ?? "") && m.replyTo, em = m.emoji?.map(t => t.slice(1, 3))
    if (re || em) r.push({ ...(re ? { re } : {}), ...(em ? { em } : {}) })
  }
  return r
}
const reactionOf = x => x && HEX64.test(x.t ?? "") && typeof x.e === "string" ? { target: x.t, emoji: x.e, ...(/^https:\/\//i.test(x.u ?? "") ? { url: x.u } : {}) } : null
const replyOf = x => HEX64.test(x?.re ?? "") ? x.re : null
const emojiOf = x => Array.isArray(x?.em) ? messageTags(x.em.slice(0, 50)) : null
const messageTags = em => { const tags = Array.from(emojiMap(em.map(e => ["emoji", e?.[0], e?.[1]])), ([code, url]) => ["emoji", code, url]); return tags.length ? tags : null }
const deletionOf = x => Array.isArray(x?.d) && x.d.length && x.d.every(id => HEX64.test(id ?? "")) ? { ids: x.d } : null
const fromRow = r => {
  if (!(Array.isArray(r) && HEX64.test(r[0] ?? "") && HEX64.test(r[1] ?? "") && isPeerId(r[2]) && typeof r[3] === "string" && Number.isFinite(r[4]))) return null
  const m = { id: r[0], from: r[1], peer: r[2], content: r[3], at: dmTime(r[4]), legacy: r[5] === 1 }
  if (HEX64.test(r[6] ?? "")) m.rid = r[6]
  if (r[7] !== undefined) {
    const reaction = reactionOf(r[7]), deletion = !reaction && deletionOf(r[7]), replyTo = !reaction && !deletion && replyOf(r[7]), emoji = !reaction && !deletion && emojiOf(r[7])
    if (reaction) m.reaction = reaction; else if (deletion) m.deletion = deletion; else if (replyTo || emoji) Object.assign(m, replyTo ? { replyTo } : {}, emoji ? { emoji } : {}); else return null
  }
  return m
}
// Among the ids that aren't messages: "<wrap id>:<id>", a wrap that repeats the message kept under that id (dm-repeats.js).
const PAIR = /^([0-9a-f]{64}):([0-9a-f]{64})$/
const chunkText = (me, c) => JSON.stringify({ v: 1, me, m: c.m, j: c.j })
const timeout = ms => new Promise((_, no) => setTimeout(() => no(new Error("timed out")), ms))

const rawStored = (storage, me) => { try { return storage?.getItem(cacheKey(me)) ?? null } catch { return null } }
function readStored(storage, me) {
  try {
    const s = JSON.parse(storage?.getItem(cacheKey(me)) ?? "null")
    return s?.v === 1 && Array.isArray(s.chunks) ? s.chunks.filter(c => typeof c === "string") : []
  } catch { return [] }
}

/**
 * One account's kept inbox. `crypto` is the session's (dms.js cryptoFor): encrypt / decrypt with NIP-44.
 * restore() -> { messages, junk } from what was kept (a message's `also`: the wraps that repeat it); add(message), junk(id)
 * and repeat(id, of) keep more, written shortly after.
 */
export function dmCache(me, crypto, { chunkBytes = CHUNK_BYTES.other, storage = globalThis.localStorage, wait = OPEN_WAIT, writeAfter = WRITE_AFTER, signedIn = () => !!storage && loadSession(storage)?.pubkey === me } = {}) {
  let sealed = [] // full chunks, as stored
  let tail = { m: [], j: [] } // the last chunk, still filling, in memory only
  const known = new Set() // ids in the cache
  let timer = null
  let writing = Promise.resolve()
  let dirty = false
  // Copies of one message saved as messages of their own (savedCopies) go once, after a load: a stored chunk -> what it
  // holds without them. `seen` is the store as this cache last read or wrote it.
  const redo = new Map()
  let seen = null
  // The signer is on another account (signer audit 2026-11-05 #2): this cache stops. Nothing is opened, saved, or
  // dropped as unreadable, so the stored inbox is still there, untouched, when the right account is back.
  let frozen = false
  const freeze = () => { frozen = true; dirty = false; redo.clear(); clearTimeout(timer); timer = null }

  const restore = async () => {
    const stored = readStored(storage, me)
    seen = rawStored(storage, me)
    let wrong = false
    const opened = await Promise.all(stored.map(ct => Promise.race([crypto.decrypt(me, ct), timeout(wait)]).catch(e => {
      if (e?.wrongAccount) wrong = true
      throw e
    }).then(text => {
      const c = JSON.parse(text)
      if (c?.v !== 1 || c.me !== me || !Array.isArray(c.m) || !Array.isArray(c.j)) return null
      return { ct, rows: c.m, m: c.m.map(fromRow).filter(Boolean), j: c.j.filter(id => HEX64.test(id ?? "") || PAIR.test(id ?? "")) }
    }).catch(() => null)))
    if (wrong) { freeze(); return { messages: [], junk: [] } }
    const good = opened.filter(Boolean)
    // Kept while this was opening (a live message): it goes after what was stored, once.
    const inStore = new Set(good.flatMap(c => [...c.m.map(m => m.id), ...c.j]))
    const early = { m: tail.m.filter(r => !inStore.has(r[0])), j: tail.j.filter(id => !inStore.has(id)) }
    const messages = [], junk = []
    for (const c of good) {
      for (const m of c.m) if (!known.has(m.id)) { known.add(m.id); messages.push(m) }
      for (const id of c.j) if (HEX64.test(id) && !known.has(id)) { known.add(id); junk.push(id) }
    }
    // Every chunk without its copies: each one's id becomes a repeat of the copy that stays, beside where it was.
    const gone = savedCopies(messages)
    for (const c of good) {
      const pairs = c.m.filter(m => gone.has(m.id)).map(m => `${m.id}:${gone.get(m.id)}`)
      if (!pairs.length) continue
      c.m = c.m.filter(m => !gone.has(m.id))
      c.j = [...c.j, ...pairs]
      redo.set(c.ct, { m: c.rows.filter(r => !gone.has(r?.[0])), j: c.j })
    }
    // A repeat counts only while the message it repeats is here: without it, that wrap may be all there is, and opens again.
    const byId = new Map(messages.filter(m => !gone.has(m.id)).map(m => [m.id, m]))
    const pairs = new Map(good.flatMap(c => c.j).map(p => PAIR.exec(p)).filter(Boolean).map(([, id, of]) => [id, of]))
    for (const [id, of] of pairs) {
      // What it repeated may be a copy that went since: on to the one that stayed.
      let to = of
      for (const past = new Set(); !byId.has(to) && pairs.has(to) && !past.has(to); to = pairs.get(to)) past.add(to)
      const m = byId.get(to)
      if (m && !byId.has(id) && (gone.has(id) || !known.has(id))) { known.add(id); m.also = [...(m.also ?? []), id] }
    }
    // The last chunk keeps filling; the others stay as they were stored. A chunk that didn't open is dropped.
    const last = good.at(-1)
    if (last && last === opened.at(-1) && bytes(chunkText(me, { m: last.m.map(row), j: last.j })) < chunkBytes) {
      sealed = good.slice(0, -1).map(c => c.ct)
      tail = { m: [...last.m.map(row), ...early.m], j: [...last.j, ...early.j] }
      if (redo.delete(last.ct)) { dirty = true; schedule() }
    } else { sealed = good.map(c => c.ct); tail = early }
    if (good.length !== stored.length || early.m.length || early.j.length) { dirty = true; schedule() }
    if (redo.size) schedule()
    return { messages: messages.filter(m => !gone.has(m.id)), junk }
  }

  // An empty answer is no chunk: stored as one, it would take the place of what it was made from.
  const seal = async c => {
    const ct = await crypto.encrypt(me, chunkText(me, c))
    if (typeof ct !== "string" || !ct) throw new Error("not sealed")
    return ct
  }

  // Seal what's in `tail`: full chunks become sealed ones, the rest is the new last chunk. One signer request per chunk.
  const write = async () => {
    if (frozen || !dirty || !signedIn()) return
    dirty = false
    // What `tail` holds now is what this write seals. Anything add() or junk() puts in it while the signer encrypts
    // (seconds through a bunker) is kept after it, for the next write: it used to be dropped (bug hunt 2026-11-05 #6).
    const taken = { m: tail.m.length, j: tail.j.length }
    const full = []
    let cur = { m: [], j: [] }
    for (const r of tail.m.slice(0, taken.m)) {
      if (cur.m.length && bytes(chunkText(me, { m: [...cur.m, r], j: cur.j })) > chunkBytes) { full.push(cur); cur = { m: [], j: [] } }
      cur.m.push(r)
    }
    for (const id of tail.j.slice(0, taken.j)) {
      if (bytes(chunkText(me, { m: cur.m, j: [...cur.j, id] })) > chunkBytes) { full.push(cur); cur = { m: [], j: [] } }
      cur.j.push(id)
    }
    try {
      const done = await Promise.all(full.map(seal))
      const last = cur.m.length || cur.j.length ? await seal(cur) : null
      if (!signedIn()) return
      sealed = [...sealed, ...done].slice(-(MAX_CHUNKS - 1))
      tail = { m: [...cur.m, ...tail.m.slice(taken.m)], j: [...cur.j, ...tail.j.slice(taken.j)] }
      const chunks = last ? [...sealed, last] : sealed
      if (!chunks.length) { storage.removeItem(cacheKey(me)); return }
      for (let n = chunks.length; n >= 1; n--) {
        const keep = chunks.slice(-n)
        try { const all = JSON.stringify({ v: 1, chunks: keep }); storage.setItem(cacheKey(me), all); seen = all; sealed = last ? keep.slice(0, -1) : keep; return } catch {} // full: drop the oldest
      }
    } catch (e) { if (e?.wrongAccount) freeze(); else dirty = true } // the signer didn't encrypt: try with the next change
  }
  // Seal the chunks that held copies again, without them, and put all of them in the store in one go. Until then the
  // store is as it was: a signer that doesn't seal one, a full store or another tab's write leaves every copy there, and
  // the next load does this again. The messages on screen are already without them.
  const tidy = async () => {
    if (frozen || dirty || !redo.size) return
    const todo = [...redo]
    redo.clear()
    if (!signedIn() || rawStored(storage, me) !== seen) return
    try {
      const swap = new Map(await Promise.all(todo.map(async ([ct, c]) => [ct, await seal(c)])))
      if (frozen || !signedIn() || rawStored(storage, me) !== seen) return
      const all = JSON.stringify({ v: 1, chunks: readStored(storage, me).map(ct => swap.get(ct) ?? ct) })
      storage.setItem(cacheKey(me), all)
      seen = all
      sealed = sealed.map(ct => swap.get(ct) ?? ct)
    } catch (e) { if (e?.wrongAccount) freeze() }
  }
  const save = () => { writing = writing.then(write, write).then(tidy); return writing }
  const schedule = () => {
    clearTimeout(timer)
    timer = setTimeout(() => { timer = null; save() }, writeAfter)
  }

  return {
    me,
    restore,
    /** True once the signer was found on another account: this cache does nothing more. */
    get frozen() { return frozen },
    /** Keep an opened message (not a pending or failed bubble). One too big for a chunk isn't kept. */
    add(m) {
      if (frozen || !m?.id || m.pending || m.failed || known.has(m.id) || !HEX64.test(m.id)) return
      const r = row(m)
      if (bytes(chunkText(me, { m: [r], j: [] })) > chunkBytes) return
      known.add(m.id); tail.m.push(r); dirty = true; schedule()
    },
    /** Keep the id of a wrap that isn't the user's, so it isn't asked about again. */
    junk(id) {
      if (frozen || !HEX64.test(id ?? "") || known.has(id)) return
      known.add(id); tail.j.push(id); dirty = true; schedule()
    },
    /** Keep the id of a wrap that repeats the message kept under `of`: not asked about again while that one is here. */
    repeat(id, of) {
      if (frozen || !HEX64.test(id ?? "") || !HEX64.test(of ?? "") || known.has(id) || !known.has(of)) return
      known.add(id); tail.j.push(`${id}:${of}`); dirty = true; schedule()
    },
    /** For tests: write now. */
    flush() { clearTimeout(timer); timer = null; return save() },
    /** Stop writing (another account, or signed out). */
    close() { clearTimeout(timer); timer = null; dirty = false; redo.clear() },
  }
}
