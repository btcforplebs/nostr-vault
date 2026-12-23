// Editing the account's own lists, as the iPhone's Relays and Media Servers pages do: kind 10002 (NIP-65 relays,
// RelayMatrixView) and kind 10063 (BUD-03 media servers, BlossomSettingsView). An edit starts from the newest copy
// anywhere, Haven's outbox or the relays, so a stale or missing local copy never gets published over the real one.
import { pool, publishRelays, uniq, DEFAULT_RELAYS, PROFILE_RELAYS } from "./pool.js"
import { checkSigned } from "./sync.js"
import { serverUrl } from "./upload.js"
import { askRelay, followListKnown, INDEX_RELAY, MAX_SKEW } from "./follows.js"
import { verifyEvent } from "nostr-tools/pure"
import { keepUndoCopy } from "./list-merge-save.js"
import { relayKey } from "./own-relays.js"
import { isPublicRelay } from "./never-connect.js"
import { RELAY_WARNINGS } from "./relay-warnings.js"
import { relayRejected } from "./relay-status.js"
import { INDEXERS } from "./relay-directory.js"

const newest = evs => evs.reduce((a, e) => (!a || e.created_at > a.created_at ? e : a), undefined)
const now = () => Math.floor(Date.now() / 1000)
/** verifyEvent on a fresh copy: it trusts a "verified" flag an event object carries (follows.js does the same). */
const verifiedCopy = ({ id, pubkey, created_at, kind, tags, content, sig }) => {
  try { return verifyEvent({ id, pubkey, created_at, kind, tags, content, sig }) } catch { return false }
}

/** Where a list is looked for: the account's relays, the defaults, the profile index (purplepag.es) and the list
 *  indexers (user.kindpag.es too, as on iPhone and Android): a list made in another app may live only there. */
const listRelays = ctx => uniq([...ctx.account.relays.read, ...ctx.account.relays.write, ...DEFAULT_RELAYS, ...PROFILE_RELAYS, ...INDEXERS])

/** How long each relay gets to answer a list lookup. user.kindpag.es takes ~7.4 s to say "none" for an account with
 *  no list (measured 2026-12-16), past follows.js's 6 s, so a first list could never be checked. The lookup still
 *  settles as soon as the copy is known. */
export const LIST_ASK_MS = 10_000
const askList = (url, filter) => askRelay(url, filter, LIST_ASK_MS)

/** The relay list and the DM inbox (Logen 2026-12-16, 98fe1822): a copy found on any relay is known, so it can be
 *  edited and published without waiting for silent indexers or own relays; the newest created_at wins. */
export const FOUND_ANYWHERE_KINDS = new Set([10002, 10050])
/** Once a relay sent a copy of such a list, how long the others still get to send a newer one. */
export const FOUND_GRACE_MS = 1000

/**
 * Whether the newest list is known: the follow list's rule (follows.js followListKnown, Logen 2026-11-27 b6e725ef),
 * counting the account's own relays: its 10002's write relays (`asked`), those that connected (`reached`: an own
 * relay whose socket failed drops out, so a dead relay in the list never blocks the edit that removes it), and those
 * that sent their EOSE (`answered`).
 *  - At least 2 own relays answering, always. One reached own relay may count purplepag.es (`indexAnswered`) as its
 *    second answer: an account with one relay listed (Logen 2026-11-27 b219c87b), or one whose other relays are all
 *    dead (W1, Tidy's relays review 2026-11-28). The second case is for a found copy only: "none" still needs the
 *    dead relays (Tron, PR 2748 review).
 *  - A found copy: more than half of the reached own relays answering; it is the newest among them.
 *  - "No list at all": every own relay answering, dead ones too: the one that didn't may hold the only copy.
 * `standIns`: the account has no 10002, so the relays asked for one are the defaults it uses meanwhile, not its own:
 * "none" then needs every one of them that connected to answer (a dead default holds nobody's list; W1c).
 */
export function listKnown({ asked, reached = asked, answered, found, indexAnswered = false, standIns = false }) {
  if (!asked) return false
  if (standIns && !found) return reached > 0 && answered === reached && answered + (indexAnswered ? 1 : 0) >= 2
  return followListKnown({ asked: found && reached === 1 ? 1 : asked, reached, answered, found, indexAnswered })
}

/**
 * The newest `kind` list the account signed. -> { event, checked, asked, reached, answered, noRelayList, noneFound };
 * `noneFound`: no copy anywhere, neither in Haven nor from any relay, and at least one relay answered (false offline or
 * with every relay silent: a device that reached nobody must never publish over a real list). `checked`
 * is listKnown. Offline, or with the user's relays not answering, it is false, and a page must not save: its copy may
 * be old, or "no list" may be a list nobody could reach. Each relay is asked with follows.js's askRelay, which counts
 * only a real EOSE (a relay that never connected, closed the subscription or timed out is not an answer) and says when
 * its socket failed. Copies dated MAX_SKEW or more ahead are skipped, as follows.js does, so one bad clock can't pin the
 * list in the future. A newer copy from the relays is kept in Haven.
 * Each relay is asked on its own: `on({ event })` gets Haven's copy at once and each newer one as a relay sends it, so
 * a page can draw before the slowest relay answers. The promise settles as soon as the copy is known, counting every
 * own relay still asking as reached and silent, so one relay that never answers no longer holds the page for its whole
 * timeout (Trix's perf review 1: 6.0 s to edit, 10.5 s to save). Until then it waits for every relay. A slower relay's
 * newer copy after that is still kept in Haven, and Save's own read (publishList) finds it and refuses the stale edit.
 * `ask` and `at` are for tests.
 */
export async function latestList(ctx, kind, { ask = askList, online = globalThis.navigator?.onLine !== false, on, at = now(), graceMs = FOUND_GRACE_MS } = {}) {
  const me = ctx.session.pubkey
  const filter = { kinds: [kind], authors: [me] }
  const ok = e => e?.kind === kind && e.pubkey === me && e.created_at < at + MAX_SKEW && verifiedCopy(e)
  // The user's own relays: the write relays their 10002 names (pool.js relayLists `listed`): under NIP-65 your lists
  // live on your outbox relays, so a read-only inbox relay that never holds them doesn't count (W1b). With no 10002
  // there are none, and a list is unknown (`noRelayList`) rather than decided by the defaults. The 10002 itself is
  // looked for where it lives when the account has none yet: the account's relays as they stand (the defaults, as
  // stand-ins) and the index relays.
  const listed = uniq(ctx.account.relays.listed ?? [])
  const standIns = kind === 10002 && !listed.length
  const own = kind === 10002 ? (standIns ? uniq(ctx.account.relays.write ?? []) : listed) : listed
  const noRelayList = !own.length
  const local = newest((await ctx.vault.outbox.query(filter).catch(() => [])).filter(ok))
  if (!online) return { event: local, checked: false, asked: own.length, reached: own.length, answered: 0, noRelayList }
  if (local) on?.({ event: local })
  const relays = listRelays(ctx)
  let best = local, answered = 0, failed = 0, left = relays.length, indexAnswered = false, settled = false, eose = 0, fromRelay = false, grace
  // Found anywhere (FOUND_ANYWHERE_KINDS): a copy a relay sent, or Haven's copy once any relay answered, is known.
  const anywhere = FOUND_ANYWHERE_KINDS.has(kind)
  const foundAnywhere = () => anywhere && !!best && (fromRelay || eose > 0)
  const ownKnown = (reached = own.length - failed) => listKnown({ asked: own.length, reached, answered, found: !!best, indexAnswered, standIns })
  const known = reached => foundAnywhere() || ownKnown(reached)
  // `everyAnswered`: every relay asked sent its EOSE (none failed or timed out), so an absent list is absent everywhere
  // this page looks (relays-open-cache.js keeps that answer; a relay that failed gets asked again next open).
  const result = () => ({ event: best, checked: known(), asked: own.length, reached: own.length - failed, answered, noRelayList, everyAnswered: relays.length > 0 && eose === relays.length, noneFound: !best && eose > 0 })
  return new Promise(resolve => {
    const finish = () => {
      if (settled) return
      settled = true
      clearTimeout(grace)
      if (best && best !== local) ctx.vault.outbox.event(best).catch(() => {})
      resolve(result())
    }
    if (!relays.length) return finish()
    for (const relay of relays) {
      Promise.resolve().then(() => ask(relay, filter)).catch(() => ({ events: [], answered: false })).then(r => {
        const mine = own.includes(relay)
        if (r?.answered) eose++
        if (r?.answered) { if (mine) answered++; else if (relay === INDEX_RELAY) indexAnswered = true }
        else if (mine && r?.connected === false) failed++
        const ev = newest((r?.events ?? []).filter(ok))
        if (ev) fromRelay = true
        if (ev && (!best || ev.created_at > best.created_at)) {
          best = ev
          if (settled) ctx.vault.outbox.event(ev).catch(() => {}) // a straggler's newer copy: kept for Save's re-read
          else on?.({ event: ev })
        }
        left--
        // Early: a found copy is known even if every own relay still asking turns out silent. Found anywhere: the
        // other relays get FOUND_GRACE_MS to send a newer copy, then it settles without them.
        if (!left || (best && ownKnown())) finish()
        else if (best && anywhere && !settled && grace === undefined && foundAnywhere()) grace = setTimeout(finish, graceMs)
      })
    }
  })
}

/** What a list page says when the account has no relay list (kind 10002) yet, so its own relays aren't known. */
export const NO_RELAY_LIST = "Your own relays aren't known: you have no relay list yet, or every relay in it is unreachable, so your newest copy of this list can't be checked. Fix your relays in Settings › Relays and save them first."

/** Thrown by publishList instead of signing: the list couldn't be read just now, or it changed since the page read it.
 *  `latest` is the newest copy found (to start the edit again from), `checked` whether it can be trusted. */
export class ListNotSaved extends Error {
  constructor(message, latest, checked) { super(message); this.name = "ListNotSaved"; this.latest = latest; this.checked = checked }
}

/** Throws when `fresh` (latestList's answer) may not be the newest list, so nothing may be built on it. */
export function refuseUnread(fresh) {
  if (fresh.checked) return
  if (fresh.noRelayList) throw new ListNotSaved(`Not saved. ${NO_RELAY_LIST} Nothing was changed.`, fresh.event, false)
  throw new ListNotSaved("Not saved: your relays didn't answer, so your newest list couldn't be read. Nothing was changed. Try again when you're online.", fresh.event, false)
}

/** How long Save waits for the other relays once one took the list (Trix's perf review 1: a relay that never sends
 *  its OK held Save 4.4 s more). The sends carry on after; the page says how many are still going. */
export const PUBLISH_GRACE_MS = 1500

/**
 * Each relay's answer to a list send: -> [{ url, ok, message, pending }]. Waits for every relay, or, once one has
 * taken it, `graceMs` more: a relay still sending then is `pending` (not ok, not refused). With none taken it waits
 * for every answer, so "no relay took it" is never said early.
 */
export async function sendList(urls, sends, { graceMs = PUBLISH_GRACE_MS } = {}) {
  const out = urls.map(url => ({ url, ok: false, pending: true, message: "still sending" }))
  const each = sends.map((p, i) => Promise.resolve(p).then(
    v => { out[i] = { url: urls[i], ok: true, message: v } },
    e => { out[i] = { url: urls[i], ok: false, message: String(e?.message ?? e) }; relayRejected(urls[i], out[i].message, "list save") }))
  const all = Promise.all(each)
  const firstOk = new Promise(resolve => { sends.forEach(p => Promise.resolve(p).then(resolve, () => {})); all.then(resolve) })
  await firstOk
  let timer
  await Promise.race([all, new Promise(r => { timer = setTimeout(r, graceMs) })])
  clearTimeout(timer)
  return out.map(r => ({ ...r }))
}

/** "Published to 5 of 6 relays" for a Save's status line, with how many are still sending. */
export function publishedLine(relays) {
  const ok = relays.filter(r => r.ok).length, going = relays.filter(r => r.pending).length
  return `Published to ${ok} of ${relays.length} relays${going ? ` (${going} still sending)` : ""}.`
}

/** Lists whose save keeps the old version in the vault first and stores the new one there before relays: the emoji
 *  list (kind 10030), as on iPhone/Mac (ListVersionSave) and Android (EmojiListSave). */
const VAULT_FIRST_KINDS = new Set([10030])

/**
 * Sign the list with `tags` (the old copy's other tags kept) and send it out. Only on a Save tap, never by itself.
 * Right before signing it reads the list again: if the relays don't answer it refuses, and if a newer copy than
 * `previous` turned up (another app saved meanwhile) it refuses with that copy, so the edit is made again on top of
 * it rather than signed over it. Its time is after the old copy's, so relays take it as the newer one even with a slow
 * clock. Kept in Haven once a relay took it. `content`: a new private part (already encrypted); left out, the old
 * copy's content goes back as it was.
 * `confirmedNoList`: the user confirmed publishing a first list after the page found none anywhere (Logen
 * 2026-12-16, "No relay list found anywhere. Publish this one?"). An unchecked read is then accepted only while it
 * still finds no copy anywhere and the page had none either; a copy turning up refuses as before.
 * -> { event, relays: [{ url, ok, message, pending }] } (sendList); throws ListNotSaved, or when signing fails or no
 * relay took it.
 */
export async function publishList(ctx, kind, tags, { previous, also = [], latest, graceMs = PUBLISH_GRACE_MS, content, confirmedNoList = false } = {}) {
  // An empty relay list or DM inbox is never signed: nobody could find your relays or reach your DMs (Tron #1991).
  const relayTag = { 10002: "r", 10050: "relay" }[kind]
  if (relayTag && !(tags ?? []).some(t => t[0] === relayTag && t[1]))
    throw new ListNotSaved(`Not saved: that would leave your ${kind === 10002 ? "relay list" : "DM inbox"} with no relay, so nobody could find you. Keep at least one. Nothing was changed.`, previous ?? null, true)
  const fresh = latest ? await latest(ctx, kind) : await latestList(ctx, kind)
  const firstConfirmed = confirmedNoList && !fresh.checked && fresh.noneFound && !fresh.event && !previous
  if (!firstConfirmed) refuseUnread(fresh)
  if ((fresh.event?.id ?? null) !== (previous?.id ?? null))
    throw new ListNotSaved("Not saved: this list changed in another app since the page opened. It's reloaded below; make your change again.", fresh.event, true)
  // Vault-first lists: the version being replaced goes into the vault's list history first (nothing is signed when it
  // can't), and the new one is stored in the vault before any relay gets it (Logen 2026-11-14).
  const vaultFirst = VAULT_FIRST_KINDS.has(kind)
  if (vaultFirst) {
    const undo = await keepUndoCopy(ctx, fresh.event)
    if (undo) throw new ListNotSaved(`Not saved: the list you have now couldn't be kept first (${undo}), so nothing was changed.`, fresh.event, true)
  }
  const template = { kind, content: content ?? previous?.content ?? "", tags, created_at: Math.max(now(), (previous?.created_at ?? 0) + 1) }
  const event = checkSigned(await ctx.signer.signEvent(template), template, ctx.session.pubkey)
  if (vaultFirst) {
    const kept = await ctx.vault.outbox.event(event).catch(e => ({ ok: false, message: String(e?.message ?? e) }))
    if (!kept?.ok && !/^duplicate:/.test(kept?.message ?? "")) throw new Error(`Not saved: your vault refused the new list (${kept?.message || "no answer"}). Nothing was sent to your relays.`)
  }
  const urls = uniq([...publishRelays([...ctx.account.relays.write, ...also]).network, ...PROFILE_RELAYS])
  const relays = await sendList(urls, pool.publish(urls, event), { graceMs })
  if (!relays.some(r => r.ok)) throw new Error(`No relay took it (0 of ${urls.length})`)
  if (!vaultFirst) await ctx.vault.outbox.event(event).catch(() => {})
  return { event, relays }
}

// ---- Relays (kind 10002) ----

const loopback = h => { h = h.replace(/^\[|\]$/g, ""); return h === "localhost" || h === "::1" || /^127\./.test(h) }

/**
 * A typed relay address, as RelayMatrix.relayURL reads it: "relay.example.com" gets wss://, other schemes are
 * refused, the trailing slash goes. A loopback address names the browser's own machine, which nobody else can reach,
 * so it is refused for the public list (NostrService.isLoopbackRelay). -> url or null
 */
export function relayUrl(typed) {
  let s = String(typed ?? "").trim()
  if (!s || /\s/.test(s)) return null
  if (!/^wss?:\/\//i.test(s)) { if (s.includes("://")) return null; s = "wss://" + s }
  let u
  try { u = new URL(s) } catch { return null }
  if (!u.hostname || loopback(u.hostname) || u.username || u.password) return null
  return `${u.protocol}//${u.host}${u.pathname}`.replace(/\/+$/, "") + u.search
}

/** Why a typed address can't be added, for the page to say. */
export function relayUrlError(typed) {
  let host = ""
  try { host = new URL(/^wss?:\/\//i.test(String(typed).trim()) ? String(typed).trim() : `wss://${String(typed).trim()}`).hostname } catch {}
  return host && loopback(host)
    ? "That's this computer's own address. Nobody else can reach it, so it can't go in your public relay list."
    : "That isn't a relay address. Type one like relay.example.com or wss://relay.example.com."
}

/** One spelling per relay, for telling whether two addresses are the same relay (W2): lower-case host, no default
 *  port (:443 on wss, :80 on ws), no trailing slash (own-relays.js relayKey). The list keeps the spelling it has. */
export const sameRelay = (a, b) => (relayKey(a) ?? a) === (relayKey(b) ?? b)

/** The list's relays as rows, in its order, read and write marks merged per relay (however each is spelled; the
 *  first spelling stays). Nothing is dropped. */
export function relayEntries(ev) {
  const rows = new Map()
  for (const t of ev?.tags ?? []) {
    if (t[0] !== "r" || !/^wss?:\/\//i.test(t[1] ?? "")) continue
    const url = t[1].trim().replace(/\/+$/, "")
    const key = relayKey(url) ?? url
    const row = rows.get(key) ?? { url, read: false, write: false }
    if (t[2] !== "write") row.read = true
    if (t[2] !== "read") row.write = true
    rows.set(key, row)
  }
  return [...rows.values()]
}

/** Added with Read and Write, the jobs people mean by "add a relay" (RelayMatrix.adding). Already there, however it
 *  was spelled: both on, and its row keeps its spelling. */
export function addRelay(rows, url) {
  return rows.some(r => sameRelay(r.url, url)) ? rows.map(r => sameRelay(r.url, url) ? { ...r, read: true, write: true } : r) : [...rows, { url, read: true, write: true }]
}

/** Read or write switched; the last job a relay has can't be switched off (Remove takes it out). */
export function setJob(rows, url, job, on) {
  return rows.map(r => {
    if (r.url !== url) return r
    const next = { ...r, [job]: on }
    return next.read || next.write ? next : r
  })
}

export const removeRelay = (rows, url) => rows.filter(r => r.url !== url)

/** NIP-65 tags: no mark for both, "read" or "write" for one. The old copy's other tags stay. */
export function relayTags(rows, previous) {
  const other = (previous?.tags ?? []).filter(t => t[0] !== "r")
  // A relay switched off in the simple view (neither job) stays in the draft and leaves the list (RelaysSimple.jsx).
  return [...other, ...rows.filter(r => r.read || r.write).map(r => r.read && r.write ? ["r", r.url] : ["r", r.url, r.read ? "read" : "write"])]
}

/** Why the list can't be saved yet, or "" when it can: it needs a relay for your posts and one for mentions. */
export function relayProblem(rows) {
  // The approved warnings (outbox model §2): Mentions = read, My posts = write.
  if (!rows.some(r => r.write)) return RELAY_WARNINGS.noPosts
  if (!rows.some(r => r.read)) return RELAY_WARNINGS.noMentions
  return ""
}

export const sameRows = (a, b) => JSON.stringify(a) === JSON.stringify(b)

// ---- Media servers (kind 10063) ----

/** The list's servers, in its order (the first is where a photo is uploaded first), duplicates dropped. Servers
 *  upload.js won't use (not https, gone hosts) stay listed so an edit doesn't drop them unasked. */
export function serverEntries(ev) {
  const urls = (ev?.tags ?? []).filter(t => t[0] === "server" && typeof t[1] === "string" && t[1].trim()).map(t => serverUrl(t[1]) ?? t[1].trim())
  return uniq(urls)
}

/** BUD-03 tags, the old copy's other tags kept. */
export function serverTags(urls, previous) {
  return [...(previous?.tags ?? []).filter(t => t[0] !== "server"), ...urls.map(u => ["server", u])]
}

export const addServer = (urls, url) => urls.includes(url) ? urls : [...urls, url]
export const removeServer = (urls, url) => urls.filter(u => u !== url)
/** A NIP-F1 mesh vault entry (`fipsmesh://<npub>/`): listed with the servers, but nothing uploads to it from here. */
export const isMeshServer = url => /^fipsmesh:\/\//i.test(String(url ?? "").trim())
/** A list with only mesh vaults left isn't published (NIP-F1), so it needs a server besides them. */
export const serverProblem = urls => urls.some(u => !isMeshServer(u)) ? "" : "Keep at least one server, or photos have nowhere to go."

// ---- Plain relay lists: DM inbox (kind 10050, NIP-17) and Never Connect (kind 10006, NIP-51) ----

/** The list's relays from its `relay` tags, in order, trailing slash dropped, each relay once however it is spelled. */
export function urlEntries(ev, tag = "relay") {
  const out = []
  for (const t of ev?.tags ?? []) {
    if (t[0] !== tag || !/^wss?:\/\//i.test(t[1] ?? "")) continue
    const url = t[1].trim().replace(/\/+$/, "")
    if (!out.some(u => sameRelay(u, url))) out.push(url)
  }
  return out
}

/** `relay` tags, the old copy's other tags kept. */
export function urlTags(urls, previous, tag = "relay") {
  return [...(previous?.tags ?? []).filter(t => t[0] !== tag), ...urls.map(u => [tag, u])]
}

/** A relay added to a plain list, unless it is already there in another spelling (W2). */
export const addUrl = (urls, url) => urls.some(u => sameRelay(u, url)) ? urls : [...urls, url]
export const removeUrl = removeServer

/** Why a typed address can't go on Never Connect, or "" when it can (W5). The app never blocks a relay that isn't
 *  public (plain ws://, home network, loopback, .onion, .local, a one-word host: never-connect.js isPublicRelay):
 *  your own vault relay lives there, so such an entry would show as blocked while the app still connects to it. */
export function neverConnectProblem(url) {
  return isPublicRelay(url) ? "" : "Only public relays (wss:// with a full address like relay.example.com) can go on Never Connect. The app never blocks plain ws://, home-network, .onion or one-word addresses, because your own vault relay lives there."
}
