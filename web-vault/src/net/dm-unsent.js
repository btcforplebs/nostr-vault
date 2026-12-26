// Private messages that haven't gone out, kept so a phone closing the tab doesn't lose them (Logen, 2026-12-25): what is
// half-written in each conversation's box, and what was still sending or "Not sent". On the next open the words are back
// in that conversation's box, to be sent or not: nothing here ever sends.
// - Never readable on the device. Each conversation is encrypted (NIP-44) with a random key made for this. That key is
//   kept only encrypted by the signer to the account's own key, as the kept inbox is (dm-cache.js), and is in the clear
//   in this page's memory alone. One signer request a visit: to make the key, or to open what was kept.
// - What can't be encrypted isn't saved: no signer, a signer that says no, or a message over NIP-44's 65,535 bytes. Nor
//   is a message with a secret key in it.
// - Where: localStorage "nv-dm-unsent:<pubkey>", one per account. Sign-out, removing the account and Reset Everything
//   delete it, as they do "nv-dm-cache:<pubkey>". It goes as soon as nothing is unsent.
// - Two tabs share one record, and each box has an entry of its own in it. A box filled from an entry follows it: once
//   the other tab has sent or emptied it, it is emptied here too, instead of being kept again from here. A box changed
//   here since stays as it is, as an entry of its own.
// - Picked photos and videos aren't kept, only words, @ names, the reply and Vault links.
import * as nip44 from "nostr-tools/nip44"
import { bytesToHex, hexToBytes } from "nostr-tools/utils"
import { loadSession } from "../session.js"
import { chatDraft, chatDraftKey, onChatDrafts, putChatDraft } from "./chat-drafts.js"
import { cryptoFor, getMessages, onMessages } from "./dms.js"
import { isPeerId } from "./dm-room.js"
import { containsSecretKey } from "./secret-key-leak.js"

const KEY = "nv-dm-unsent"
const MAX_BYTES = 65_535
const HEX64 = /^[0-9a-f]{64}$/
/** Typing is written this long after the last key; leaving the page writes at once. */
export const WRITE_AFTER = 400
/** After the signer didn't open or make the key: not asked again for this long. */
export const ASK_AGAIN = 60_000
export const unsentKey = me => `${KEY}:${me}`
export const NOT_SENT_BEFORE = "This message wasn't sent before the page closed. Send it again if you still want to."
export const SOME_HAVE_IT = "This message didn't reach everyone before the page closed. Sending it again sends it to everyone here."

const read = (storage, me) => {
  try { const s = JSON.parse(storage.getItem(unsentKey(me)) ?? "null"); return s?.v === 1 && typeof s.key === "string" && Array.isArray(s.box) ? s : null } catch { return null }
}
// What a bubble says for its file, not words anyone wrote: "(photo)" alone, or on the last line under the words.
const wordsOf = content => String(content ?? "").replace(/(^|\n)\((photo|video)\)$/, "").trim()
const replyRow = r => (HEX64.test(r?.rid ?? "") ? { id: r.id, rid: r.rid, from: r.from, content: r.content, at: r.at } : null)

/** One conversation's unsent words, or null. `rows`: the account's bubbles there that are sending or failed; `parentOf(rid)`:
 *  the message one of them answers. */
export function unsentOf(draft, rows, parentOf = () => null) {
  const links = draft.items.filter(i => i.hosted?.url).map(i => ({ hosted: i.hosted, video: !!i.video }))
  const text = draft.text.trim() ? draft.text : ""
  const bubbles = rows.map(m => ({ c: wordsOf(m.content), at: m.at, ...(m.replyTo ? { re: replyRow(parentOf(m.replyTo)) } : {}), ...(m.missed?.length ? { some: 1 } : {}) })).filter(b => b.c)
  if (!text && !links.length && !bubbles.length) return null
  if ([text, ...bubbles.map(b => b.c)].some(containsSecretKey)) return null
  return { ...(text ? { t: text, n: draft.tokens } : {}), ...(links.length ? { l: links } : {}), ...(text || links.length ? { re: replyRow(draft.replying) } : {}), ...(bubbles.length ? { b: bubbles } : {}) }
}

/** Keeps one account's unsent messages. `crypto`: its signer's (dms.js cryptoFor). -> { ready, flush(), stop() } */
export function keepUnsent(me, crypto, { storage = globalThis.localStorage, writeAfter = WRITE_AFTER, clock = Date.now, signedIn = () => loadSession(storage)?.pubkey === me } = {}) {
  let raw = null, sealed = "" // the key, and as the signer sealed it
  let asking = null, askedAt = -Infinity, timer = null, stopped = false, filling = false
  let loaded = !read(storage, me) // what was kept is back in its boxes: until then nothing is written over it
  let made = 0 // entries made in this tab
  const tab = bytesToHex(globalThis.crypto.getRandomValues(new Uint8Array(8)))
  const touched = new Set() // conversations changed in this tab and not written yet: another tab's are left as they are
  const typed = new Set() // of those, the ones whose box changed, not just their bubbles
  const sigs = new Map() // peer -> its box as last looked at
  const held = new Map() // peer -> { ids, box, view }: the entries its box says, the box then, and what they said then
  const waiting = [] // conversations given back messages that may have gone out after all: { peer, lost: [{ c, at }], typed, put }
  const prefix = chatDraftKey(me, "dm", "")
  const all = () => [...getMessages().messages.values()]
  const mine = () => all().filter(m => m.from === me && (m.pending || m.failed))
  const unsentAt = p => unsentOf(chatDraft(prefix + p), mine().filter(m => m.peer === p), rid => all().find(m => m.rid === rid))
  const boxOf = p => JSON.stringify(unsentOf(chatDraft(prefix + p), []))
  const EMPTY_BOX = "null"
  /** Some of a conversation's entries as one: a box's words, and messages that didn't go out. */
  const join = xs => ({
    t: [...new Set(xs.map(x => x.t).filter(t => typeof t === "string" && t))].join("\n"), n: Object.assign({}, ...xs.map(x => x.n)),
    l: xs.flatMap(x => Array.isArray(x.l) ? x.l : []).filter(l => typeof l?.hosted?.url === "string"), re: xs.find(x => x.re)?.re ?? null,
    b: xs.flatMap(x => Array.isArray(x.b) ? x.b : []).filter(b => typeof b?.c === "string"),
  })
  const entries = stored => { // peer -> its entries
    const by = new Map()
    for (const x of (stored?.box ?? []).map(unlock)) if (x) by.set(x.p, [...(by.get(x.p) ?? []), x])
    return by
  }
  const idOf = x => x.i ?? ""
  /** This tab's box and those entries say the same from here on. */
  const hold = (p, xs, box = boxOf(p)) => held.set(p, { ids: xs.map(idOf), box, view: JSON.stringify(join(xs)) })
  const drop = () => { try { storage.removeItem(unsentKey(me)) } catch {} }
  const unlock = ct => { // -> { p: peer, ... }, or null for one that isn't this account's or this key's
    try { const x = JSON.parse(nip44.decrypt(ct, raw)); return x.me === me && isPeerId(x.p) ? x : null } catch { return null }
  }

  /** The key: opened from what is kept, or made. False while there is none; what is kept then stays as it is. */
  const ask = async () => {
    const stored = read(storage, me)
    if (raw && (!stored || stored.key === sealed)) return true
    if (clock() - askedAt < ASK_AGAIN) return false
    askedAt = clock()
    try {
      if (stored) {
        const got = await crypto.decrypt(me, stored.key)
        let k = null
        try { k = JSON.parse(got) } catch {}
        if (k?.v === 1 && k.me === me && HEX64.test(k.k ?? "")) { raw = hexToBytes(k.k); sealed = stored.key; askedAt = -Infinity; return true }
        if (!got || typeof got !== "string") return false // no answer: what is kept stays
        if (read(storage, me)?.key === stored.key) drop() // opened, and it isn't a key of ours: nobody can read it
      }
      const fresh = globalThis.crypto.getRandomValues(new Uint8Array(32)), hex = bytesToHex(fresh)
      const ct = await crypto.encrypt(me, JSON.stringify({ v: 1, me, k: hex }))
      // Only what looks encrypted is kept: NIP-44 is base64 of version 2, and never holds the key itself.
      if (typeof ct !== "string" || ct.length < 132 || !/^A[g-v]/.test(ct) || !/^[A-Za-z0-9+/]+=*$/.test(ct) || ct.includes(hex)) return false
      raw = fresh; sealed = ct; askedAt = -Infinity
      return true
    } catch { return false }
  }
  const key = () => (asking ??= ask().finally(() => { asking = null }))

  /** Another tab changed what is kept: the boxes not changed here since follow it. */
  const sync = stored => {
    if (!raw || !loaded || stopped || !signedIn() || stored?.full || (stored && stored.key !== sealed) || !held.size) return
    const kept = entries(stored)
    for (const [p, was] of [...held]) {
      const xs = (kept.get(p) ?? []).filter(x => was.ids.includes(idOf(x))), x = join(xs)
      if (JSON.stringify(x) === was.view) continue
      held.delete(p)
      if (was.box === EMPTY_BOX || boxOf(p) !== was.box) continue
      filling = true
      putChatDraft(prefix + p, d => ({ text: boxText(x.b, x.t), tokens: x.n, replying: replyOf(x), status: noteOf(x.b), items: [...linkItems(x.l), ...d.items.filter(i => !i.hosted)] }))
      filling = false
      sigs.set(p, boxOf(p))
      if (xs.length) hold(p, xs)
    }
  }
  const onStorage = e => { if (e.key === unsentKey(me)) sync(read(storage, me)) }

  /** Writes what changed here, at once and without waiting for anything: also as the page goes. False: no key for it. */
  const write = () => {
    if (stopped || !touched.size || !signedIn()) return true
    if (!loaded) return false
    const stored = read(storage, me)
    if (!raw || (stored && stored.key !== sealed)) return false
    sync(stored)
    const kept = entries(stored), box = (stored?.box ?? []).filter(ct => { const x = unlock(ct); return x && !touched.has(x.p) })
    const put = x => {
      const text = JSON.stringify(x), fits = new TextEncoder().encode(text).length <= MAX_BYTES
      if (fits) box.push(nip44.encrypt(text, raw))
      return fits
    }
    for (const p of touched) {
      const { b, ...words } = unsentAt(p) ?? {}, ids = held.get(p)?.ids ?? [], bubbles = `${tab}/b`
      // Other tabs' entries stay, and so do this box's own when only its bubbles changed.
      for (const x of kept.get(p) ?? []) if (idOf(x) !== bubbles && !(typed.has(p) && ids.includes(idOf(x)))) put(x)
      if (b) put({ me, p, i: bubbles, b })
      if (!typed.has(p)) continue
      held.delete(p)
      if (!Object.keys(words).length) continue
      const x = { me, p, i: ids.find(i => i && !i.endsWith("/b")) ?? `${tab}/${++made}`, ...words }
      hold(p, put(x) ? [x] : [])
    }
    touched.clear(); typed.clear()
    if (!box.length) drop()
    else try { storage.setItem(unsentKey(me), JSON.stringify({ v: 1, key: sealed, box })) } catch {
      drop() // full: an old copy could hold what was sent since. `full`: gone for that, so other tabs' boxes stay
      try { storage.setItem(unsentKey(me), JSON.stringify({ v: 1, key: sealed, box: [], full: 1 })) } catch {}
      held.clear()
    }
    return true
  }
  const save = async () => { clearTimeout(timer); timer = null; if (!write() && await key()) { restore(); write() } }
  // With nothing kept and nothing unsent there is nothing to write, so the signer isn't asked for a key.
  const idle = () => !read(storage, me) && ![...touched].some(unsentAt)
  const soon = wait => { clearTimeout(timer); timer = setTimeout(() => { if (!stopped && !idle()) save() }, wait) }

  const replyOf = x => x.re ?? x.b.find(b => b.re)?.re ?? null
  const noteOf = lost => lost.some(b => b.some) ? SOME_HAVE_IT : lost.length ? NOT_SENT_BEFORE : ""
  let had = new Map() // the bubbles as last looked at: id -> its peer, and whether it failed
  const look = () => {
    settle()
    const now = new Map(mine().map(m => [m.id, { peer: m.peer, failed: !!m.failed }]))
    const changed = [...had, ...now].filter(([id]) => had.get(id)?.failed !== now.get(id)?.failed)
    had = now
    for (const [, m] of changed) touched.add(m.peer)
    if (changed.length) soon(0)
  }
  // A message given back to its box whose copy has turned up had gone out: it's taken out again, if the box still says
  // just what was put there.
  const isSent = (peer, { c, at }) => all().some(m => m.from === me && m.peer === peer && !m.pending && !m.failed && m.at >= at && wordsOf(m.content) === c)
  const linkItems = l => l.map((o, i) => ({ id: `kept-${i}`, hosted: o.hosted, preview: o.hosted.url, video: !!o.video }))
  const boxText = (lost, typed) => [...lost.map(b => b.c), typed].filter(Boolean).join("\n")
  function settle() {
    for (const w of [...waiting]) {
      const lost = w.lost.filter(b => !isSent(w.peer, b)), k = prefix + w.peer
      if (lost.length === w.lost.length) continue
      const put = boxText(lost, w.typed), same = chatDraft(k).text === w.put
      if (same) putChatDraft(k, { text: put, ...(lost.length ? {} : { status: "" }), ...(put ? {} : { replying: null }) })
      if (same && lost.length) Object.assign(w, { lost, put }); else waiting.splice(waiting.indexOf(w), 1)
    }
  }

  /** What was kept goes back in its boxes, ahead of anything typed since the page opened. Needs the key. */
  function restore() {
    if (loaded || stopped) return
    loaded = true
    filling = true
    for (const [p, xs] of entries(read(storage, me))) {
      const k = prefix + p, d = chatDraft(k), x = join(xs), words = x.t, links = x.l
      const lost = x.b.filter(b => !isSent(p, b)), text = boxText(lost, words)
      if ((!text && !links.length) || (text && d.text === text)) { hold(p, xs); continue } // nothing left of it, or it never left this page
      const put = d.text.trim() ? `${text}\n${d.text}` : text
      putChatDraft(k, { text: put, tokens: { ...x.n, ...d.tokens }, replying: d.replying ?? replyOf({ re: x.re, b: lost }), status: noteOf(lost),
        items: [...linkItems(links), ...d.items] })
      hold(p, xs, d.text.trim() || d.items.length ? "" : undefined) // "": it says more than was kept
      sigs.set(p, boxOf(p))
      if (lost.length) waiting.push({ peer: p, lost, typed: [words, d.text].filter(t => t.trim()).join("\n"), put })
    }
    filling = false
  }

  const offDrafts = onChatDrafts(k => {
    if (filling || !k.startsWith(prefix)) return
    const p = k.slice(prefix.length), box = boxOf(p)
    if (box === (sigs.get(p) ?? EMPTY_BOX)) return // only its note or its "sending" changed
    sigs.set(p, box); touched.add(p); typed.add(p); soon(writeAfter)
  })
  const offMessages = onMessages(look)
  // A phone tells a page it is being hidden, then may end it without another word.
  const hidden = () => { if (globalThis.document?.visibilityState === "hidden") write() }
  globalThis.document?.addEventListener?.("visibilitychange", hidden)
  globalThis.addEventListener?.("pagehide", write)
  globalThis.addEventListener?.("storage", onStorage)
  look()
  return {
    ready: loaded ? Promise.resolve() : key().then(ok => { if (ok) restore() }),
    flush: save,
    stop() {
      stopped = true; clearTimeout(timer); raw = null; offDrafts(); offMessages()
      globalThis.document?.removeEventListener?.("visibilitychange", hidden)
      globalThis.removeEventListener?.("pagehide", write)
      globalThis.removeEventListener?.("storage", onStorage)
    },
  }
}

let on = null // { me, keeper }
/** From the first conversation opened: keeps `ctx`'s account's unsent messages, once however many screens ask. */
export function startUnsent(ctx, opts) {
  const me = ctx.session.pubkey
  if (on?.me === me) return on.keeper
  on?.keeper.stop(); on = null
  const crypto = cryptoFor(ctx.session, { signer: ctx.signer })
  if (crypto.reason) return null
  on = { me, keeper: keepUnsent(me, crypto, opts) }
  return on.keeper
}
export function stopUnsent() { on?.keeper.stop(); on = null }
