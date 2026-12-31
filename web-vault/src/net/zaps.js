// Zaps (NIP-57), as the iPhone app sends them (ZapService.zapNote, LNURLService): the recipient's lightning address
// -> their LNURL pay endpoint -> a kind 9734 zap request signed by the user -> an invoice from the endpoint -> paid
// by the connected wallet (net/wallet.js). Totals are the kind 9735 receipts that tag a note, as the iPhone counts
// them (PostEngagementQuery), a receipt from anyone but the recipient's own zap service left out (ZapValidationService).
// Unlike the iPhone, a receipt whose zap service can't be looked up is left out too (fails closed): anyone can publish
// a 9735, so one nobody can check proves nothing.
import { withItemTags } from "../readers/audio-zap-item.js"
import { queryMany } from "./query-many.js"
import { isPublicRelayUrl } from "./public-relay.js"
import { pool, DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "./pool.js"
import { checkSigned } from "./sync.js"
import { getProfile } from "./profiles.js"
import { freshLightningAddress } from "./profile-reach.js"
import { bolt11Sats, zapRequest } from "./notifications.js"
import { WalletChanged, WalletTimeout, isMinibits, mayBePaid, payInvoice, stillLinked, walletApp, walletState } from "./wallet.js"
import { invoiceMsat } from "./bolt11.js"
import { logSentZap } from "./zaps-sent.js"
import { untilCancelled } from "../signer/signer-retry.js"

export { invoiceMsat }

const HEX64 = /^[0-9a-f]{64}$/
/** The iPhone's limits (ZapService.zapNote). */
export const MAX_ZAP_SATS = 10_000_000
/** A zap carries only what the user wrote: no app text (Logen, 11-01). Longest comment the picker takes. */
export const ZAP_COMMENT_MAX = 280
/** What the zap request carries for `typed`: trimmed, capped, or "" (ZapComment on iPhone and Android). */
export const zapComment = typed => Array.from(String(typed ?? "").trim()).slice(0, ZAP_COMMENT_MAX).join("")
/** The iPhone's quick amounts (CustomZapSheet). */
export const PRESET_SATS = [21, 100, 500, 1_000, 5_000, 10_000, 50_000]

/**
 * A profile's lightning address, the one place the web app picks it: lud16 when set, otherwise lud06. lud16 is what
 * people change; an old lud06 left in the profile paid the old wallet after they moved (Logen 8884cdf6).
 * Every zap and every "can take zaps" check goes through here.
 */
export function lightningOf(profile) {
  const lud06 = (profile?.lud06 ?? "").trim(), lud16 = (profile?.lud16 ?? "").trim()
  if (lud16) return { lud16 }
  if (lud06) return { lud06: lud06.toLowerCase() }
  return null
}

// LUD-01: only https, or plain http to a Tor onion service. Anything else could be rewritten on the way, and an
// invoice swapped for the same amount pays someone else (LNURLService.isAllowedEndpoint).
export function isAllowedEndpoint(u) {
  let url
  try { url = new URL(u) } catch { return false }
  return url.protocol === "https:" || (url.protocol === "http:" && url.hostname.endsWith(".onion"))
}

const B32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
function polymod(values) {
  const G = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
  let chk = 1
  for (const v of values) {
    const top = chk >>> 25
    chk = ((chk & 0x1ffffff) << 5) ^ v
    for (let i = 0; i < 5; i++) if ((top >>> i) & 1) chk ^= G[i]
  }
  return chk
}
/** A bech32 LNURL (lud06) -> the URL inside it, checksum checked; null when it isn't one. */
export function decodeLnurl(s) {
  const str = (s ?? "").trim().toLowerCase().replace(/^lightning:/, "")
  const sep = str.lastIndexOf("1")
  if (str.slice(0, sep) !== "lnurl" || str.length - sep < 7) return null
  const data = [...str.slice(sep + 1)].map(c => B32.indexOf(c))
  if (data.includes(-1)) return null
  const hrp = [...str.slice(0, sep)].map(c => c.charCodeAt(0))
  if (polymod([...hrp.map(c => c >> 5), 0, ...hrp.map(c => c & 31), ...data]) !== 1) return null
  let acc = 0, bits = 0
  const bytes = []
  for (const v of data.slice(0, -6)) {
    acc = (acc << 5) | v; bits += 5
    while (bits >= 8) { bits -= 8; bytes.push((acc >> bits) & 255) }
  }
  try { return new TextDecoder("utf-8", { fatal: true }).decode(new Uint8Array(bytes)) } catch { return null }
}

/**
 * A person's lightning address from their newest kind 0: Haven /feed first, then their profile relays. The profile
 * address is lightningOf's pick: lud16 first, then lud06. -> { lud06 } | { lud16 } | null
 */
export const lightningAddressOf = async (ctx, pubkey, opts) => (await lightningAddressesOf(ctx, [pubkey], opts)).get(pubkey)

/** How many authors one profile read asks for. */
const AUTHORS_PER_ASK = 250
/**
 * lightningAddressOf for many people in one read: Haven /feed once, then one relay ask per AUTHORS_PER_ASK of the
 * rest, not one ask per person (each waits up to 6 s on the slowest relay). -> Map(pubkey -> { lud06 } | { lud16 } | null)
 */
export async function lightningAddressesOf(ctx, pubkeys, { query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  const want = new Set(pubkeys), newest = new Map()
  const keep = evs => {
    for (const e of evs) if (e?.kind === 0 && want.has(e.pubkey) && !(newest.get(e.pubkey)?.created_at >= e.created_at)) newest.set(e.pubkey, e)
  }
  keep(await ctx.vault.feed.query({ kinds: [0], authors: [...want] }).catch(() => []))
  const missing = [...want].filter(pk => !newest.has(pk))
  if (missing.length && globalThis.navigator?.onLine !== false) {
    const relays = uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS, ...PROFILE_RELAYS])
    const asks = []
    for (let i = 0; i < missing.length; i += AUTHORS_PER_ASK)
      asks.push(query(relays, { kinds: [0], authors: missing.slice(i, i + AUTHORS_PER_ASK) }, { maxWait: 6000 }).catch(() => []).then(keep))
    await Promise.all(asks)
  }
  return new Map([...want].map(pk => {
    let content = null
    try { content = JSON.parse(newest.get(pk)?.content ?? "null") } catch {}
    return [pk, lightningOf(content ?? getProfile(pk))]
  }))
}

/** The LNURL pay endpoint behind a lightning address, or null. */
export function payEndpoint(ln) {
  if (ln?.lud06) return decodeLnurl(ln.lud06)
  const [name, domain, extra] = (ln?.lud16 ?? "").split("@")
  if (!name || !domain || extra !== undefined || !/^[a-z0-9.-]+$/i.test(domain)) return null
  return `https://${domain.toLowerCase()}/.well-known/lnurlp/${encodeURIComponent(name.toLowerCase())}`
}

/** The most a zap service may answer with. A pay request or an invoice is a few KB; this is generous. */
export const MAX_REPLY_BYTES = 64 * 1024

/**
 * The reply's JSON, read with a byte cap. `res.json()` would buffer whatever the lightning host sends — a hostile
 * one can answer with a gigabyte — so a declared length over the cap is refused unread and a streamed body is cut
 * off the moment it passes it. A fetch with no readable stream (the tests' doubles) falls back to `res.json()`.
 */
async function replyJson(res) {
  const tooBig = new Error("Their zap service sent an answer too large to read, so the wallet stopped.")
  const declared = Number(res.headers?.get?.("content-length"))
  if (Number.isFinite(declared) && declared > MAX_REPLY_BYTES) throw tooBig
  if (typeof res.body?.getReader !== "function") return res.json().catch(() => null)
  const reader = res.body.getReader(), chunks = []
  let total = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    total += value?.byteLength ?? 0
    if (total > MAX_REPLY_BYTES) {
      await reader.cancel().catch(() => {})
      throw tooBig
    }
    if (value?.byteLength) chunks.push(value)
  }
  const bytes = new Uint8Array(total)
  let at = 0
  for (const c of chunks) { bytes.set(c, at); at += c.byteLength }
  try { return JSON.parse(new TextDecoder().decode(bytes)) } catch { return null }
}

// Every LNURL request goes through here: the URL asked for and the one it ended on after redirects.
async function getJson(u, fetchImpl) {
  if (!isAllowedEndpoint(u)) throw new Error("Their zap service doesn't use a secure (https) connection, so the wallet won't pay it.")
  const res = await fetchImpl(u, { headers: { accept: "application/json" }, signal: AbortSignal.timeout(10_000) })
  if (res.url && !isAllowedEndpoint(res.url)) throw new Error("Their zap service redirected to an insecure address, so the wallet won't pay it.")
  const body = await replyJson(res)
  if (body?.status?.toUpperCase?.() === "ERROR") throw new Error(`Their zap service said: ${String(body.reason ?? "no").slice(0, 200)}`)
  if (!res.ok || !body) throw new Error("Their zap service didn't answer properly.")
  return body
}

/** The LNURL pay request for a lightning address -> { callback, minMsat, maxMsat, nostrPubkey, lnurl }. */
export async function resolvePay(ln, fetchImpl = globalThis.fetch) {
  const url = payEndpoint(ln)
  if (!url) throw new Error("Their lightning address isn't one this app can read.")
  const p = await getJson(url, fetchImpl)
  if (p.tag !== "payRequest" || typeof p.callback !== "string") throw new Error("Their lightning address isn't set up to receive payments.")
  return {
    callback: p.callback, minMsat: Number(p.minSendable) || 1000, maxMsat: Number(p.maxSendable) || MAX_ZAP_SATS * 1000,
    nostrPubkey: p.allowsNostr && HEX64.test(p.nostrPubkey ?? "") ? p.nostrPubkey : null,
    lnurl: ln.lud06 ?? ln.lud16,
  }
}

const isPublicRelay = u => isPublicRelayUrl(u, { plain: true })

/** Where the zap service should publish the receipt: relays it can reach and that get read (ZapService.receiptRelays). */
export const receiptRelays = account =>
  uniq([...account.relays.read, ...account.relays.write, ...DEFAULT_RELAYS].map(u => u.trim().replace(/\/+$/, ""))).filter(isPublicRelay).slice(0, 10)

/** The kind 9734 zap request, tagged as the iPhone tags it. A profile zap has no `e` tag. */
/** `itemTags`: the song or podcast item an Audio zap names (Audio plan B8, readers/audio-zap-item.js), before `lnurl`;
 *  without them the request is exactly as before. */
export const zapRequestTemplate = ({ recipient, noteId, address, amountMsat, relays, lnurl, content = "", itemTags = [] }) => ({
  kind: 9734, created_at: Math.floor(Date.now() / 1000), content: zapComment(content),
  tags: withItemTags([["p", recipient], ["relays", ...relays], ["amount", String(amountMsat)], ...(noteId ? [["e", noteId]] : []), ...(address ? [["a", address]] : []), ["lnurl", lnurl]], itemTags),
})

/**
 * Zap `recipient` (and `note`, when it is a note zap) `sats` from the connected wallet. Nothing is paid unless the
 * invoice asks for exactly the amount the user chose. `tapped`: the wallet linked at the tap. It pays, or nothing is
 * sent: once it's disconnected or switched this throws WalletChanged. `wallet` is a test's own, never checked. -> { preimage }
 */
export async function zap(ctx, { recipient, note, sats, address, comment, item }, { fetchImpl = globalThis.fetch, pay = payInvoice, tapped = walletState(), wallet = tapped, lnOf = pk => freshLightningAddress(ctx, pk, lightningOf) } = {}) {
  const signer = untilCancelled(ctx.signer)
  // The address is read fresh from their write relays and the profile indexers, not the copy held: a changed lud16
  // paid the old one (net/profile-reach.js).
  if (wallet.status !== "ready") throw new Error("Connect a wallet first.")
  const check = () => { if (wallet === tapped && !stillLinked(tapped)) throw new WalletChanged() }
  check()
  if (!(Number.isInteger(sats) && sats >= 1 && sats <= MAX_ZAP_SATS)) throw new Error("A zap is 1 to 10,000,000 sats.")
  const ln = await lnOf(recipient)
  if (!ln) throw new Error("They haven't set up a lightning address.")
  const amountMsat = sats * 1000
  const lnurl = await resolvePay(ln, fetchImpl)
  if (amountMsat < lnurl.minMsat || amountMsat > lnurl.maxMsat)
    throw new Error(`Their zap service takes ${Math.ceil(lnurl.minMsat / 1000)} to ${Math.floor(lnurl.maxMsat / 1000)} sats.`)
  // `address`: a live stream's (NIP-53), so its chat shows the zap and names the payer; `comment`, said with it.
  // `item`: what an Audio zap is about (Audio plan B8): the song (a), the podcast item (i/k), the comment (e).
  const noteId = note?.id ?? item?.commentId ?? undefined
  const template = zapRequestTemplate({ recipient, noteId, address, amountMsat, relays: receiptRelays(ctx.account), lnurl: lnurl.lnurl, content: zapComment(comment), itemTags: item?.tags ?? [] })
  check() // before the signer is asked
  const request = checkSigned(await signer.signEvent(template), template, ctx.session.pubkey)
  const cb = new URL(lnurl.callback)
  // The one JSON string of the request: the zap service hashes it into the invoice, and the wallet gets the same bytes
  // (payInvoice zapRequest), or its hash check drops the note.
  const requestJson = JSON.stringify(request)
  cb.searchParams.set("amount", String(amountMsat))
  cb.searchParams.set("nostr", requestJson)
  cb.searchParams.set("lnurl", lnurl.lnurl)
  const { pr } = await getJson(cb.href, fetchImpl)
  if (invoiceMsat(pr) !== amountMsat) throw new Error("Their zap service sent an invoice for a different amount, so nothing was paid.")
  check()
  // Paid, now or when a late receipt says so: the note's total, and the Dashboard's log of zaps sent.
  const paid = () => { logSentZap(ctx.session.pubkey, sats, pr); if (note?.id) markZapped(note.id, sats) }
  let preimage
  try { preimage = await pay(wallet.conn, pr, { zapRequest: requestJson, check }) } catch (e) {
    // No answer in time, or an answer with no preimage yet (WalletPending): what the receipt watch needs (net/zap-receipt-watch.js), and what to do when it turns up.
    // An error that doesn't rule it out counts too, but then the wallet did get it: it isn't named as one that never did.
    if (mayBePaid(e)) e.zap = {
      request, invoice: pr, recipient, noteId, address, publisher: lnurl.nostrPubkey || null, relays: template.tags.find(t => t[0] === "relays").slice(1),
      ...(e instanceof WalletTimeout ? { minibits: isMinibits(wallet.conn), app: walletApp(wallet.conn) } : { minibits: false, app: "other" }), found: paid,
    }
    throw e
  }
  paid()
  return { preimage }
}

// Totals per note: { sats, mine } from the receipts seen, plus what this browser just zapped. One store, so the same
// note shown twice reads the same. Cards ask through wantTotals; asks within a moment go out together.
const totals = new Map()
const seen = new Map() // note id -> Set of receipt ids already counted
const zappers = new Map() // note id -> [{ id, sender, sats, comment, created_at }], from receipts with a valid zap request
const listeners = new Set()
export const zapTotal = id => totals.get(id) ?? { sats: 0, mine: false }
/** Who zapped note `id` (ZappersListView): biggest first, then newest. */
export const zappersOf = id => [...(zappers.get(id) ?? [])].sort((a, b) => b.sats - a.sats || b.created_at - a.created_at)
export function onZapTotals(f) { listeners.add(f); return () => listeners.delete(f) }
function add(id, sats, mine) {
  const t = zapTotal(id)
  totals.set(id, { sats: t.sats + sats, mine: t.mine || mine })
  for (const f of listeners) f(id)
}
function markZapped(id, sats) { add(id, sats, true) }

// The pubkey a recipient's zap service publishes receipts with; null when it can't be known. A key, once found, is
// kept for the session. A miss is kept PUBLISHER_RETRY_MS and then asked again: receipts fail closed on a miss, so a
// lookup that failed once (a slow relay, a flaky host) must not hide that person's zaps for the rest of the visit.
export const PUBLISHER_RETRY_MS = 5 * 60_000
const publishers = new Map() // recipient -> { p: Promise<pubkey|null>, at, ok }
const publisherHeld = (recipient, now = Date.now()) => {
  const hit = publishers.get(recipient)
  return !!hit && (hit.ok || now - hit.at < PUBLISHER_RETRY_MS)
}
function publisherOf(recipient, lnOf, fetchImpl, now = Date.now()) {
  if (publisherHeld(recipient, now)) return publishers.get(recipient).p
  const entry = { at: now, ok: false }
  entry.p = Promise.resolve().then(() => lnOf(recipient))
    .then(ln => ln ? resolvePay(ln, fetchImpl).then(p => p.nostrPubkey) : null).catch(() => null)
    .then(pk => { entry.ok = !!pk; return pk ?? null })
  publishers.set(recipient, entry)
  return entry.p
}
/** Whether `ev` was published by the payee's zap service, `publisher` (null when unknown: never). */
const fromPublisher = (ev, publisher) => !!publisher && publisher === ev.pubkey

/**
 * Count the receipts in `events` toward the notes in `ids`. A receipt counts once, on the note its `e` tag names,
 * for the sats its invoice states; one published by anyone but the recipient's zap service is skipped, and so is one
 * whose recipient's zap service can't be resolved (fails closed; the iPhone fails open here).
 */
export async function countReceipts(events, ids, me, lnOf, fetchImpl = globalThis.fetch) {
  const want = new Set(ids)
  for (const ev of events) {
    if (ev?.kind !== 9735) continue
    const target = ev.tags.find(t => t[0] === "e" && want.has(t[1]))?.[1]
    const recipient = ev.tags.find(t => t[0] === "p" && HEX64.test(t[1] ?? ""))?.[1]
    const sats = bolt11Sats(ev.tags.find(t => t[0] === "bolt11")?.[1])
    if (!target || !recipient || sats <= 0) continue
    if (!seen.has(target)) seen.set(target, new Set())
    const counted = seen.get(target)
    if (counted.has(ev.id)) continue
    const publisher = await publisherOf(recipient, lnOf, fetchImpl)
    if (!fromPublisher(ev, publisher)) continue
    if (counted.has(ev.id)) continue // counted while the publisher was being resolved
    counted.add(ev.id)
    // Who zapped is the zap request's signer, never the receipt's publisher; a receipt without a valid request still
    // counts toward the total (as on the iPhone) but names nobody in the list.
    const req = zapRequest(ev)
    if (req) {
      if (!zappers.has(target)) zappers.set(target, [])
      zappers.get(target).push({ id: ev.id, sender: req.pubkey, sats, comment: (req.content ?? "").trim(), created_at: ev.created_at })
    }
    add(target, sats, req?.pubkey === me)
  }
}

/**
 * `events` without the zap receipts their payee's zap service didn't publish (the iPhone's ZapValidationService):
 * the receipt's author must be the `nostrPubkey` of the LNURL endpoint in the payee's profile, and its zap request
 * must hold up (notifications.js zapRequest). Other kinds pass untouched. A payee whose zap service can't be resolved
 * (no lightning address, no nostrPubkey, a lookup that failed) has its receipts left out: both checks fail closed.
 * Each payee is looked up once per call, side by side, before any receipt is judged. `lnOfMany(pubkeys)` -> Map
 * (lightningAddressesOf) reads every payee not already known in one go; without it each is read with `lnOf`.
 */
export async function trustedReceipts(events, lnOf, fetchImpl = globalThis.fetch, { lnOfMany } = {}) {
  const payeeOf = ev => ev.tags.find(t => t[0] === "p" && HEX64.test(t[1] ?? ""))?.[1]
  // Every payee's zap service before any receipt is judged: their profiles in one read (lnOfMany), then the LNURL
  // requests TRUST_PARALLEL at a time. A profile read per payee, 8 at a time, kept Popular waiting 3 to 49 s on ~70
  // payees (live relays, 2026-11-10): each read waits up to 6 s on the slowest relay.
  const payees = [...new Set(events.filter(ev => ev?.kind === 9735 && zapRequest(ev)).map(payeeOf).filter(Boolean))]
  const due = lnOfMany ? payees.filter(pk => !publisherHeld(pk)) : []
  const read = due.length ? lnOfMany(due).catch(() => new Map()) : null
  const ln = read ? async pk => (await read).get(pk) ?? null : lnOf
  const next = payees.values(), resolved = new Map()
  await Promise.all(Array.from({ length: Math.min(TRUST_PARALLEL, payees.length) }, async () => {
    for (const payee of next) resolved.set(payee, await publisherOf(payee, ln, fetchImpl))
  }))
  return events.filter(ev => ev?.kind !== 9735 || (zapRequest(ev) && fromPublisher(ev, resolved.get(payeeOf(ev)))))
}
/** How many payees' zap services trustedReceipts asks at once. */
export const TRUST_PARALLEL = 16
/** The zap service pubkey that publishes `recipient`'s receipts (their LNURL's nostrPubkey), or null when it doesn't
 *  resolve. Asked once per recipient per session. */
export const zapPublisherOf = (ctx, recipient, fetchImpl = globalThis.fetch) => publisherOf(recipient, pk => lightningAddressOf(ctx, pk), fetchImpl)
/** trustedReceipts for this account's screens. Without a ctx the payee's zap service can't be looked up, so every
 *  receipt is left out (fails closed), without asking: a miss recorded here would hide that payee's zaps from the
 *  screens that do have a ctx until the retry window ran out. */
export const receiptTrust = ctx => async evs =>
  ctx ? trustedReceipts(evs, pk => lightningAddressOf(ctx, pk), undefined, { lnOfMany: pks => lightningAddressesOf(ctx, pks) })
    : evs.filter(ev => ev?.kind !== 9735)

let queue = new Set(), timer = null
/** Ask for `id`'s zap total from the account's read relays. Asked once per note per session. */
export function wantTotals(ctx, id, { query = (r, f, o) => pool.querySync(r, f, o), many = queryMany, delayMs = 300 } = {}) {
  if (!HEX64.test(id ?? "") || seen.has(id)) return
  seen.set(id, new Set())
  queue.add(id)
  timer ??= setTimeout(async () => {
    const ids = [...queue]
    queue = new Set(); timer = null
    const relays = uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS])
    // Small groups, since a relay applies `limit` per filter: every group a filter of the same REQ, one REQ per relay
    // at once (query-many.js), not one REQ per group per relay in turn (profile perf review 11-27, finding 8).
    const groups = []
    for (let i = 0; i < ids.length; i += 10) groups.push(ids.slice(i, i + 10))
    const evs = await many(relays, groups.map(group => ({ kinds: [9735], "#e": group, limit: 500 })), { maxWait: 6000 }).catch(() => [])
    await countReceipts(evs, ids, ctx.session.pubkey, pk => lightningAddressOf(ctx, pk, { query })).catch(() => {})
  }, delayMs)
}
