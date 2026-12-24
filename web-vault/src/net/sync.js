// Network -> in-page Haven. Every event that comes in is written to Haven (the user's own events to the
// outbox route, follows' notes to /feed); the screens read only from Haven.
import { recordOwnList } from "./list-wipe-alarm.js"
import { verifyEvent } from "nostr-tools/pure"
import { normalizeURL } from "nostr-tools/utils"
import { pool, publishRelays, relayLists, oneAsk, uniq } from "./pool.js"
import { appendClientTag } from "./client-tag.js"
import { neverConnectUrls } from "./never-connect.js"
import { withImportLock } from "./import-lock.js"
import { planFor } from "./feed-outbox-plan.js"
import { pageRelays } from "./feed-probe.js"
import { relayMarks, relaySince } from "./feed-marks.js"
import { askRelay, OVER_LIMIT } from "./relay-ask.js"
import { noteRelayFailure, noteRelayOk } from "./relay-health.js"
import { reachableRead } from "./feed-fallback.js"
import { sendToInboxes } from "./inbox-targets.js"
import { unhinted, withRelayHints } from "./relay-hints.js"
import { untilCancelled } from "../signer/signer-retry.js"

// Notes and reposts, plus the articles, polls, highlights, comments, pictures and generic reposts the iPhone shows in
// Following (FeedServiceTypes.timelineKinds). feed-kinds.js timelineShows decides which comments and kind 16s draw.
export const FEED_KINDS = [1, 6, 30023, 1068, 9802, 1111, 16, 20]
const now = () => Math.floor(Date.now() / 1000)
const newest = evs => evs.reduce((a, e) => (!a || e.created_at > a.created_at ? e : a), undefined)

// Profile, follows, relay list and Never Connect list (10006: the pool refuses those relays).
const ACCOUNT_KINDS = [0, 3, 10002, 10006]

/** The account as Haven has it: ACCOUNT_KINDS from the outbox route. Works offline. */
export async function readAccount(vault, pubkey) {
  const evs = await vault.outbox.query({ kinds: ACCOUNT_KINDS, authors: [pubkey] })
  return account(evs)
}

function account(evs) {
  const by = k => newest(evs.filter(e => e.kind === k))
  const k3 = by(3)
  return {
    profileEvent: by(0),
    contacts: k3,
    follows: uniq((k3?.tags ?? []).filter(t => t[0] === "p" && /^[0-9a-f]{64}$/.test(t[1] ?? "")).map(t => t[1])),
    relays: relayLists(by(10002)),
    neverConnect: by(10006) ? neverConnectUrls(by(10006)) : null, // null: no list here yet, keep what the pool has
  }
}

/** The account from a relay answer's events, before Haven holds them (screens/EarlyPerson.jsx). */
export const accountFrom = evs => account(evs)

const norm = url => { try { return normalizeURL(url) } catch { return url } }

/** A relay that has the account's profile (kind 0) or follow list (kind 3) has the account. */
const hasAccount = evs => evs.some(e => e.kind === 0 || e.kind === 3)
/** How long the relays still to answer get after the first one that has the account, before the account is used. */
export const ACCOUNT_GRACE_MS = 400
/** The backstop: a relay that never answers is given up on at this point (the same 6 s as before). */
export const ACCOUNT_MAX_WAIT_MS = 6000

/**
 * The account's ACCOUNT_KINDS from `relays`, one relay at a time. -> { events, all }
 * `events` resolves on the first relay that has the account plus ACCOUNT_GRACE_MS for the relays still to answer (a
 * newer kind 0 or 3 on another relay still wins), instead of holding every answer until the last relay answers or
 * times out. One relay whose socket never connected (relay.primal.net) otherwise held the account 2.5 s on every cold
 * start: 5.37 s in, 9 of 11 runs (NV_HEALTH_F_WEB).
 * `all` is every relay's answer, once the last one has answered or timed out (maxWait): the relays still going when
 * the grace ends are not in `events`, so a caller that stores the account takes `all` as well, or a Never Connect list
 * that only a slow relay has would be dropped for that refresh. Nothing waits on it.
 */
export const accountQuery = (relays, pubkey, { graceMs = ACCOUNT_GRACE_MS, maxWait = ACCOUNT_MAX_WAIT_MS } = {}) => {
  const urls = uniq(relays.filter(Boolean)), events = []
  let left = urls.length, grace, done = false, settle
  const all = new Promise(r => { settle = r })
  const eventsP = new Promise(resolve => {
    const finish = () => { if (done) return; done = true; clearTimeout(grace); resolve(events.slice()) }
    if (!left) { settle([]); return finish() }
    for (const url of urls) {
      pool.querySync([url], { kinds: ACCOUNT_KINDS, authors: [pubkey] }, { maxWait }).then(evs => {
        events.push(...evs)
        // The first relay with the account starts the grace period; the relays still to answer have that long.
        if (!done && grace === undefined && hasAccount(evs)) grace = setTimeout(finish, graceMs)
      }, () => {}).then(() => { if (--left === 0) { finish(); settle(events.slice()) } })
    }
  })
  return { events: eventsP, all }
}

/**
 * The account's ACCOUNT_KINDS from `relays`, asked before Haven is up: boot starts this while haven.wasm
 * downloads, so the relays are connected and the answer is in hand when Haven starts. Hand it to refreshAccount.
 */
export function fetchAccount(pubkey, relays) {
  const q = accountQuery(relays, pubkey)
  const events = q.events.catch(() => [])
  // The feed asks the account's read relays next: open them now as well, from the early answer and from what a slow
  // relay adds later (a read list only that relay has).
  const opened = new Set()
  const open = evs => {
    for (const url of account(evs).relays.read) {
      if (opened.has(url)) continue
      opened.add(url)
      pool.ensureRelay(url, { connectionTimeout: 5000 }).catch(() => {})
    }
  }
  events.then(open)
  q.all.then(open)
  return { relays, events, all: q.all }
}

/**
 * Fetch the account's replaceable events from the network into Haven, then read it back from Haven. `early`, a
 * fetchAccount already under way, counts as asking its relays: only the hint relays it didn't ask are asked now.
 * `onLate(account)`: when the account comes back with no follow list, it is called once every relay has answered (or
 * timed out), with the account read again. The grace starts on the first relay with a profile or a follow list, so a
 * fast relay with only the profile used to end the wait before a slower one sent the follow list: a first sign-in
 * opened on "No Following Feed", and nothing read the list that landed after. A caller that passes `onLate` can say
 * "Loading your follows…" until then.
 */
export async function refreshAccount(vault, pubkey, hintRelays, { log = () => {}, early, onLate } = {}) {
  const asked = new Set(early?.relays.map(norm))
  const rest = hintRelays.filter(u => !asked.has(norm(u)))
  const q = rest.length ? accountQuery(rest, pubkey) : null
  const evs = (await Promise.all([early?.events ?? [], q?.events ?? []])).flat()
  // A relay slower than the grace is not in `evs`: what it sends is saved when it lands, without holding the account
  // up for it (Haven keeps the newest of each kind, so a late older answer changes nothing). Without this a Never
  // Connect list or a read-relay list that only that relay had would be dropped for this refresh.
  const seen = new Set(evs.map(e => e.id))
  const late = Promise.all([early?.all, q?.all].filter(Boolean))
    .then(l => storeAccount(vault, l.flat().filter(e => !seen.has(e.id)), log)).catch(() => [])
  // A save Haven doesn't answer (it runs on the page's thread and can be slow: "no answer to EVENT in 15000 ms") is
  // skipped and logged, not thrown: thrown, it ended the whole boot and the app stopped refreshing (Logen, 2026-11-03).
  // What wasn't saved still counts for this visit; Haven gets it on the next refresh. A refusal stays out, as before.
  const unsaved = await storeAccount(vault, evs, log)
  const readBack = async extra => {
    const held = await vault.outbox.query({ kinds: ACCOUNT_KINDS, authors: [pubkey] })
      .catch(e => { log("account-read-failed", { err: String(e?.message ?? e) }); return [] })
    return account([...held, ...extra])
  }
  const got = unsaved.length ? await readBack(unsaved) : await readAccount(vault, pubkey)
  if (onLate && !got.contacts) late.then(lateUnsaved => readBack([...unsaved, ...lateUnsaved]))
    .then(onLate, e => log("account-late-failed", { err: String(e?.message ?? e) }))
  return got
}

/** Saves the newest of each ACCOUNT_KIND in `evs` to Haven -> the ones it didn't take. */
async function storeAccount(vault, evs, log) {
  const unsaved = []
  for (const k of ACCOUNT_KINDS) {
    const ev = newest(evs.filter(e => e.kind === k))
    if (!ev) continue
    let r
    try { r = await vault.outbox.event(ev) } catch (e) {
      log("account-store-failed", { kind: k, err: String(e?.message ?? e) })
      unsaved.push(ev)
      continue
    }
    if (!r.ok && !/^duplicate:/.test(r.message)) log("account-store-refused", { kind: k, message: r.message })
  }
  return unsaved
}

/** The Following feed from Haven /feed, newest first. */
export async function readFeed(vault, follows, { limit = 100, until } = {}) {
  if (!follows.length) return []
  const evs = await vault.feed.query({ kinds: FEED_KINDS, authors: follows, limit, ...(until ? { until } : {}) })
  return evs.sort((a, b) => b.created_at - a.created_at)
}

/**
 * Pull follows' notes into Haven /feed: each relay from its own scroll-back point less FEED_OVERLAP_S (feed-marks.js;
 * the last two days for a relay with none). `onProgress({ done, of, stored, read })`: `done` counts the follows a relay
 * that has their notes was read to the end for (or every relay settled on); `read` is true, once, when that is all of
 * them and nothing new came for FEED_BEHIND_MS while a slow relay is still being waited on, so a screen can say so and
 * carry on. `onFirstPage` runs once a relay's notes for the first group of follows are stored, before the
 * rest are asked. `tally` counts { failed: stores Haven didn't answer, capped: relay pages cut at FEED_MAX_PAGES,
 * relaysFailed: relays that didn't answer }. `outboxes`: the follows' own write relays to read too (a Map url ->
 * [pubkey], a Promise of one, or a function returning either: feed-outbox-plan.js sharedFollowingPlan); a function is
 * called again after an outbox relay fails, so its follows are read from their next relay in the same sync. `me`: the
 * account whose relay points are read and moved (none: every relay starts as a new one and nothing is kept).
 * -> notes stored
 */
export async function syncFeed(vault, follows, relays, { onProgress = () => {}, onFirstPage = () => {}, tally = { failed: 0, capped: 0 }, outboxes = null, me = null,
  marks = relayMarks(me), behindMs = FEED_BEHIND_MS, sleep = ms => new Promise(r => setTimeout(r, ms)?.unref?.()),
  query = (r, f, o) => askRelay(r[0], f, o), reach = urls => Promise.any(urls.map(url => pool.ensureRelay(url, { connectionTimeout: 5000 }))) } = {}) {
  if (!follows.length) return 0
  tally.failed ??= 0; tally.capped ??= 0; tally.relaysFailed ??= 0
  // querySync treats a relay it can't reach as an empty answer, so check that at least one relay is up first. The
  // first one up is enough: the rest join the query as they connect, rather than the slowest connect (up to 5 s for
  // a host that never answers) holding back every relay's notes.
  // None of the account's own up (a new account's two, say): the defaults stand in rather than an empty feed for good
  // (feed-fallback.js). Throws "no relay reachable" only when none of either opens.
  relays = await reachableRead(relays, reach)
  const top = (await readFeed(vault, follows, { limit: 1 }))[0]
  const started = now()
  let newestSeen = null // the newest note any relay sent this sync (bounds the points, below)
  const sinceOf = url => relaySince(marks.get(url), { top: top?.created_at ?? null, now: started })
  let stored = 0, done = 0, storedAt = Date.now()
  const sent = new Map() // note id -> the save it is in
  const ask = oneAsk() // every relay's read is one ask for the quick cap (pool.js QUICK_CONNECT_MS)
  const asked = new Set(), failed = new Set() // relays asked this sync, and those that didn't answer (after a retry)
  const onFailed = url => { if (!failed.has(url)) { failed.add(url); tally.relaysFailed++ } }
  const chunk = i => {
    // Each relay's answer is stored as it lands, so the fastest relay's notes show without waiting for the slowest
    // (up to maxWait). A note two relays send is written once: Haven takes one request per id at a time.
    // A relay whose notes Haven refused doesn't stop the others; the sync fails once they have all finished.
    // A relay that sends a full page has more: it is paged back (until = the page's oldest) until a page comes back
    // short, so a busy group of follows isn't cut at 500. FEED_MAX_PAGES is the backstop. Every relay gets a small
    // first page at once; the first to send notes is paged to the end, the others on only while a page brings a note
    // not in hand (feed-probe.js, LAUNCH-6a): they used to send the same 500 notes each.
    const filter = { kinds: FEED_KINDS, authors: follows.slice(i, i + FEED_AUTHORS_PER_REQ), limit: FEED_PAGE }
    // The groups after it don't wait for a slow relay (2026-12-24: one bad relay held them back 8 to 18 s): they start
    // once the first relay to have this group's notes is read, and `all` settles when every relay is.
    let counted = false
    const count = () => { if (!counted) { counted = true; done += filter.authors.length; onProgress({ done, of: follows.length, stored }) } }
    let leadIn, readIn
    const lead = new Promise(r => { leadIn = r }), read = new Promise(r => { readIn = r })
    const all = pageRelays(relays, (url, o) => pageOf(url, filter, o), { pageSize: FEED_PAGE, maxPages: FEED_MAX_PAGES, since: sinceOf, onCapped, onFailed,
      onLead: leadIn, onRead: () => { count(); readIn() } }).then(count)
    return { lead: Promise.race([lead, all]), read: Promise.race([read, all]), all }
  }
  // A relay cut at FEED_MAX_PAGES wasn't read to its point: like a failed one, its point stays (Tron, #3467).
  const capped = new Set()
  const onCapped = url => { tally.capped++; if (url) capped.add(url) }
  // One page of `filter` from `url` (from that relay's own start), stored as it lands. A page that fails (closed,
  // "slow down", no EOSE, no connection) is asked once more after FEED_RETRY_MS; failing again, it is `failed` and the
  // relay's point stays where it was. What came before a failure is still stored. A relay that already failed this sync
  // isn't asked again until the next one: a relay saying "slow down" gets a rest, and a down one doesn't cost every
  // group of follows a retry. -> what pageRelays reads
  // One page at a time from a relay until it has answered once, then FEED_CHUNKS_AT_ONCE: the groups a slow or refusing
  // relay is behind on queue up here, not at the relay.
  const turns = new Map() // url -> { busy, most, queue }
  const pageOf = async (url, filter, o) => {
    const t = turns.get(url) ?? turns.set(url, { busy: 0, most: 1, queue: [] }).get(url)
    if (t.busy < t.most) t.busy++
    else await new Promise(r => t.queue.push(r))
    try {
      const r = await askPageOf(url, filter, o)
      if (!r.failed) t.most = FEED_CHUNKS_AT_ONCE
      return r
    } finally {
      t.busy--
      while (t.busy < t.most && t.queue.length) { t.busy++; t.queue.shift()() }
    }
  }
  const askPageOf = async (url, filter, { until, limit, since }) => {
    asked.add(url)
    if (failed.has(url)) return { ids: [], n: 0, oldest: Infinity, failed: true }
    const f = { ...filter, since: since ?? sinceOf(url), limit, ...(until === undefined ? {} : { until }) }
    let page, bad = false
    try { page = await query([url], f, { maxWait: 8000, ask }) } catch (e) {
      // The retry waits for the relay's whole connect (a follow's outbox is usually a cold socket, slower than the quick
      // cap), and a relay that refused a kind is asked for notes and reposts alone rather than lost whole.
      await sleep(FEED_RETRY_MS)
      const again = KIND_REFUSED.test(String(e?.reason ?? e?.message ?? "")) ? { ...f, kinds: [1, 6] } : f
      try { page = await query([url], again, { maxWait: 8000, ask, quickConnect: false }) } catch (e2) { page = [...(e?.events ?? []), ...(e2?.events ?? [])]; bad = true; onFailed(url) }
    }
    // Only what was asked for: a relay (a follow's own outbox above all, whose address a follow's 10002 chose) can
    // answer with anyone's notes, and /feed takes any author's feed kinds and prunes by age only (Tron, #2773).
    const want = new Set(filter.authors)
    // A note whose time isn't a whole number is skipped: Haven never answers for one (client.js), and the next page's
    // `until` or the relay's point would be read from it. It still counts in `n`: the page was as full as it was.
    const good = page.filter(e => Number.isSafeInteger(e?.created_at))
    const wanted = good.filter(e => want.has(e.pubkey) && FEED_KINDS.includes(e.kind))
    const evs = [...new Map(wanted.filter(e => !sent.has(e.id)).map(e => [e.id, e])).values()]
    for (const e of wanted) if (e.created_at <= started + 600) newestSeen = Math.max(newestSeen ?? 0, e.created_at) // not a note dated ahead
    // A store Haven doesn't answer is counted, not thrown: one timeout no longer fails the whole sync (Tidy 6).
    const save = storeAll(vault.feed, evs, { tally })
    for (const e of evs) sent.set(e.id, save.catch(() => {}))
    const k = await save
    if (k) storedAt = Date.now()
    if (k) onProgress({ done, of: follows.length, stored: (stored += k) })
    // A page is in once its notes are, whichever relay's copy is being saved: else a group counts before it can be read.
    await Promise.all(new Set(wanted.map(e => sent.get(e.id))))
    // In the order the relay sent them: a later note after an earlier one means this isn't its newest page (feed-probe.js).
    const unordered = good.some((e, i) => i > 0 && e.created_at > good[i - 1].created_at)
    // A relay cut off for ignoring the limit (relay-ask.js), and in no order: reading it in windows would bring the same
    // flood each time (2026-12-24: 40 s). What it sent is kept, and it isn't asked again this sync.
    if (unordered && page.length >= limit + OVER_LIMIT) { bad = true; onFailed(url) }
    return { ids: wanted.map(e => e.id), n: page.length, oldest: good.reduce((m, e) => Math.min(m, e.created_at), Infinity), failed: bad, unordered }
  }
  // A follow's own outbox relay alone, paged to the end of its window (no other relay to compare it with).
  const pageFrom = (url, filter) => pageRelays([url], (u, o) => pageOf(u, filter, o), { pageSize: FEED_PAGE, probe: FEED_PAGE, maxPages: FEED_MAX_PAGES, since: sinceOf, onCapped, onFailed })
  // The follows' own outboxes (feed-outbox-plan.js), beside your relays: each extra relay asked only for the follows it
  // was picked for, FEED_AUTHORS_PER_REQ at a time. The plan may still be arriving; it never holds the first page, and
  // an extra relay failing never fails the sync. A relay that failed is noted (relay-health.js) and, when `outboxes`
  // can plan again, the follows it was asked for are read from the relays the new plan puts them under, and again
  // while those fail too, until OUTBOX_TRIES relays have been asked about a follow.
  const outboxAsked = new Map() // url -> the follows it was asked about, so a swap asks only who it wasn't
  const readPlan = (plan, only = null) => Promise.all([...(plan ?? new Map())].flatMap(([url, authors]) => {
    const before = outboxAsked.get(url) ?? new Set()
    const a = authors.filter(pk => (!only || only.has(pk)) && !before.has(pk))
    for (const pk of a) before.add(pk)
    outboxAsked.set(url, before)
    const out = []
    for (let i = 0; i < a.length; i += FEED_AUTHORS_PER_REQ) out.push(pageFrom(url, { kinds: FEED_KINDS, authors: a.slice(i, i + FEED_AUTHORS_PER_REQ), limit: FEED_PAGE }).catch(() => {}))
    return out
  }))
  const planNow = () => Promise.resolve(typeof outboxes === "function" ? outboxes() : outboxes)
  const tries = pk => [...outboxAsked.values()].filter(who => who.has(pk)).length
  const extra = planNow().then(async plan => {
    const noted = new Set()
    for (let only = null; ;) {
      await readPlan(plan, only)
      const lost = [...outboxAsked.keys()].filter(url => failed.has(url) && !noted.has(url))
      for (const url of lost) { noted.add(url); noteRelayFailure(url) }
      only = new Set(lost.flatMap(url => [...outboxAsked.get(url)]).filter(pk => tries(pk) < OUTBOX_TRIES))
      if (!only.size || typeof outboxes !== "function") return
      plan = await planNow()
    }
  }).catch(() => {})
  // The first group of follows alone, so the first screen isn't slowed by the rest, then FEED_CHUNKS_AT_ONCE groups at a
  // time, not one after another: 1,000 follows took ~43 s in turn.
  const groups = [chunk(0)]
  await groups[0].lead
  onFirstPage()
  const starts = Array.from({ length: Math.ceil(follows.length / FEED_AUTHORS_PER_REQ) - 1 }, (_, k) => (k + 1) * FEED_AUTHORS_PER_REQ).values()
  await Promise.all(Array.from({ length: FEED_CHUNKS_AT_ONCE }, async () => { for (const i of starts) { const g = chunk(i); groups.push(g); await g.read.catch(() => {}) } }))
  let over = false
  Promise.all(groups.map(g => g.read)).then(async () => {
    const read = Date.now()
    for (let left = behindMs; left > 0 && !over; left = Math.max(storedAt, read) + behindMs - Date.now()) await new Promise(r => setTimeout(r, left)?.unref?.())
    if (!over) onProgress({ done, of: follows.length, stored, read: true })
  }).catch(() => {})
  const errors = await Promise.allSettled(groups.map(g => g.all))
  await extra
  over = true
  // Every relay that answered every page moves its point to when this sync began; one that failed keeps its old one.
  const answered = [...asked].filter(url => !failed.has(url))
  // Never past the newest note any relay sent (or Haven held): a browser clock running fast would otherwise put the
  // points in the future, and every later sync would start after notes it never asked for (Tron, #3467).
  marks.set(answered.filter(url => !capped.has(url)), Math.min(started, newestSeen ?? top?.created_at ?? started))
  for (const url of answered) noteRelayOk(url)
  const bad = errors.find(r => r.status === "rejected")
  if (bad) throw bad.reason
  return stored
}

/** Authors per REQ: relay.btcforplebs.com never answered 1,067 at once, and big REQs are the ones relays cut or refuse. */
export const FEED_AUTHORS_PER_REQ = 100
/** The most of a follow's own relays one sync asks, two at a time, while the ones before fail. */
export const OUTBOX_TRIES = 10
/** How long nothing new has to come, once every follow is read, before a sync counts as done but for its slow relays. */
export const FEED_BEHIND_MS = 3000
/** How many groups of follows syncFeed asks the relays for at once: one REQ each per relay. */
export const FEED_CHUNKS_AT_ONCE = 3
/** One page of follows' notes from one relay, and how many pages a group may take since the last sync. */
export const FEED_PAGE = 500
export const FEED_MAX_PAGES = 20
/** A relay's CLOSED saying it won't serve one of the kinds asked for ("kind not allowed", "unsupported kind"). */
const KIND_REFUSED = /kind[^]*(not allowed|unsupported|blocked|not accepted)|(unsupported|blocked|disallowed) kind/i
/** A failed page is asked once more after this (a "slow down" wants a pause, not the same REQ at once). */
export const FEED_RETRY_MS = 1500

/**
 * The user's own notes and articles from their write relays into Haven's outbox route. Each relay is asked on its
 * own and its answer kept as it lands, then `on()` is called when it brought something new, so Profile draws the
 * notes from the first relay instead of after the slowest (10 s vs 1.4 s for someone else's, Ted's web sweep
 * 2026-11-01). -> how many were stored
 */
export async function syncOwn(vault, pubkey, relays, { on, since, query = (r, f, o) => pool.querySync(r, f, o) } = {}) {
  let stored = 0
  const group = oneAsk() // see syncFeed
  const ask = filter => Promise.all(uniq(relays).map(async url => {
    const evs = await query([url], filter, { maxWait: 8000, ask: group }).catch(() => [])
    const n = evs.length ? await storeAll(vault.outbox, evs) : 0
    stored += n
    if (n) await on?.()
  }))
  // Articles get their own filter: with one shared limit, a busy account's notes fill it and no article comes back.
  // `since`: only what came after it (a profile opened again, net/profile-live.js), not the whole first page again.
  const from = since ? { since } : {}
  await Promise.all([ask({ kinds: [1], authors: [pubkey], limit: 300, ...from }), ask({ kinds: [30023], authors: [pubkey], limit: 50, ...from })])
  return stored
}

/** The phone's Import window and default start date: haven-go/import.go importOwnerNotes, HavenConfig.importStartDate. */
export const IMPORT_WINDOW = 10 * 86400
export const IMPORT_START_DATE = "2023-01-01"
const day = t => new Date(t * 1000).toISOString().slice(0, 10)

// Moving in's limits, the same as haven-go/import_owner.go and import_paging.go (master a572c1b0).
/** Asked for per page; a relay that caps lower sends fewer and the paging goes on from its oldest. */
export const IMPORT_PAGE_LIMIT = 500
/** A page that hears nothing (no note, no EOSE) for this long ends with what it got; each note restarts it. */
export const IMPORT_IDLE_MS = 20_000
/** The most one page may take, however it trickles. */
export const IMPORT_PAGE_MAX_MS = 2 * 60_000
/** One relay's whole-history lane: past this it is read window by window instead, where every window ends. */
export const IMPORT_LANE_DEADLINE_MS = 15 * 60_000
/** A whole-history lane's backstop (2M notes); a window's is 200. */
export const IMPORT_LANE_MAX_PAGES = 4000
export const IMPORT_WINDOW_MAX_PAGES = 200
/** How long a relay may stay silent after NEG-OPEN before it counts as not speaking NIP-77. */
export const IMPORT_NEG_OPEN_MS = 8000
/** One relay's whole negentropy session. */
export const IMPORT_NEG_TIMEOUT_MS = 3 * 60_000
/** A relay silent (nothing, no EOSE) for this many windows in a row is dropped. */
export const IMPORT_SILENT_WINDOWS = 3
/** A relay found not to speak NIP-77 isn't asked again for a day (haven-go negCapRetryTTL). */
const NEG_RETRY_MS = 24 * 3600_000
const negUnsupported = new Map() // normalized url -> ms when it said no

/**
 * One page from one relay: what it sent, and whether it ended with EOSE (false: it went quiet, closed or failed).
 * Ends at EOSE, CLOSED, a full page, IMPORT_PAGE_MAX_MS, idleMs without a note, or `stop` (an AbortSignal), always with
 * what came so far. `onBeat` runs for each note.
 */
async function askPage(url, filter, idleMs = IMPORT_IDLE_MS, { stop, onBeat = () => {} } = {}) {
  let relay
  try { relay = await Promise.race([pool.ensureRelay(url, { connectionTimeout: 5000 }), stopped(stop)]) } catch { return { events: [], eose: false } }
  return new Promise(resolve => {
    const events = []
    let sub, done = false, idle
    const finish = eose => {
      if (done) return
      done = true
      clearTimeout(idle); clearTimeout(max)
      try { sub?.close() } catch {}
      resolve({ events, eose })
    }
    const restart = () => { clearTimeout(idle); idle = setTimeout(() => finish(false), idleMs) }
    const max = setTimeout(() => finish(false), IMPORT_PAGE_MAX_MS)
    restart()
    stop?.addEventListener("abort", () => finish(false), { once: true })
    try {
      sub = relay.subscribe([filter], {
        onevent: e => { onBeat(); events.push(e); if (filter.limit && events.length >= filter.limit) finish(true); else restart() },
        oneose: () => finish(true),
        onclose: () => finish(false),
        eoseTimeout: IMPORT_PAGE_MAX_MS,
      })
    } catch { finish(false) }
  })
}

/** Rejects once `stop` (an AbortSignal, or none) is aborted. */
const stopped = stop => new Promise((_, reject) => {
  const no = () => reject(Object.assign(new Error("stopped"), { stopped: true }))
  if (stop?.aborted) no(); else stop?.addEventListener("abort", no, { once: true })
})

const UNSUPPORTED_NOTICE = /negentropy|NEG-OPEN|could not parse|unknown message|bad msg/i

/**
 * NIP-77 against one relay, download only: the ids it holds for `filter` that `have` (the vault's {id, created_at}
 * for the same filter) lacks. Throws { unsupported } when it says it doesn't speak NIP-77 (with `silent` when it
 * just didn't answer in time), { refused } on NEG-ERR.
 */
async function negentropyNeeds(url, filter, have, { openMs = IMPORT_NEG_OPEN_MS, timeoutMs = IMPORT_NEG_TIMEOUT_MS, stop, onBeat = () => {} } = {}) {
  // nostr-tools has no nip77 entry of its own: its root, loaded only when a Vault fill reconciles (not on every visit).
  const [{ nip77 }, relay] = await Promise.race([Promise.all([import("nostr-tools"), pool.ensureRelay(url, { connectionTimeout: 5000 })]), stopped(stop)])
  const storage = new nip77.NegentropyStorageVector()
  for (const e of have) storage.insert(e.created_at, e.id)
  storage.seal()
  return new Promise((resolve, reject) => {
    const need = new Set()
    let answered = false, refused = false, ended = false, sync
    const prevNotice = relay.onnotice
    const end = (err, closed) => {
      if (ended) return
      ended = true
      clearTimeout(openT); clearTimeout(allT)
      relay.onnotice = prevNotice
      if (!closed) try { sync?.close() } catch {}
      if (err) reject(err); else resolve([...need])
    }
    relay.onnotice = msg => {
      if (!answered && UNSUPPORTED_NOTICE.test(msg)) end(Object.assign(new Error(`no NIP-77: ${msg}`), { unsupported: true }))
      prevNotice?.(msg)
    }
    const openT = setTimeout(() => { if (!answered) end(Object.assign(new Error("no NIP-77 answer"), { unsupported: true, silent: true })) }, openMs)
    const allT = setTimeout(() => end(new Error("negentropy timed out")), timeoutMs)
    stop?.addEventListener("abort", () => end(new Error("stopped")), { once: true })
    try {
      sync = new nip77.NegentropySync(relay, storage, filter, {
        onneed: id => need.add(id),
        onclose: reason => end(refused || reason ? Object.assign(new Error(`negentropy refused: ${reason ?? "NEG-ERR"}`), { refused: true }) : null, true),
      })
      const custom = sync.subscription.oncustom
      sync.subscription.oncustom = data => { onBeat(); answered = true; if (data[0] === "NEG-ERR") refused = true; custom(data) }
      sync.start().catch(e => end(e))
    } catch (e) { end(e) }
  })
}

/** The network seams, replaced in tests: one page from one relay, and a NIP-77 session's needed ids. */
export const importNet = { page: askPage, negentropy: negentropyNeeds }

/**
 * The phone's Import (haven-go/import_owner.go, master a572c1b0): everything the account wrote since `startDate`
 * (yyyy-mm-dd, UTC), no kinds in the filter. Each relay on its own, all at once, one request in flight each:
 *  1. a relay that speaks NIP-77 hands over every id the vault lacks in one negentropy session; those notes are
 *     fetched by id, asked for again once if any don't come, and the relay is paged as in 2 if any still lack;
 *  2. every other relay pages its whole history newest first (no ten-day windows);
 *  3. a lane that stops partway, never answers, or runs past IMPORT_LANE_DEADLINE_MS is read the old way, ten days
 *     at a time, and dropped after IMPORT_SILENT_WINDOWS silent windows.
 * Then the notes that tag the account (replies, reactions, zaps to you) into the inbox, paged the same way per relay
 * (haven-go importTaggedNotes; Tidy 3). Messages (kinds 4, 13, 14, 1059) are left to the chat sync.
 * Download only: nothing is sent to a relay but requests. A note counts only once its id is the hash of its content
 * and its signature holds (and, for the owner lane, the account wrote it); stores run one batch at a time across every
 * relay, deletions after the rest of their batch, so a note and its deletion can't both get through Haven's check. A
 * note counts as had only once Haven has answered for it (Tidy 5), and a write Haven doesn't answer is counted, not
 * thrown (Tidy 6). Holds the import lock (import-lock.js): a second import in any tab is refused at once.
 * onProgress({ progress 0..1, from: "yyyy-mm-dd", found, stored, empty, tagged }).
 * -> { found, stored, failed, cut: relays that didn't finish, tagged: { found, stored }, result }, where result is
 *    "complete" (every relay finished and every write landed), "partial" or "failed" (nothing came in), as the apps.
 */
export function importOwn(vault, pubkey, relays, opts = {}) {
  return withImportLock(() => importOwnUnlocked(vault, pubkey, relays, opts))
}

/** The outcome the apps show: every relay finished and every write landed, or some of it, or nothing. */
export function importResult({ relays, cut, failed, stored, found }) {
  if (!cut.length && !failed) return "complete"
  if (cut.length < relays || stored > 0 || found > 0) return "partial"
  return "failed"
}

/** The line Settings and the Dashboard show when an import ends, complete / partial / failed as the apps. */
export function importLine({ result, found, stored, failed = 0, cut = [], tagged }) {
  const counts = `${found} found, ${stored} new` + (tagged?.found ? `, ${tagged.stored} new that tag you` : "")
  if (result === "complete") return `Import Complete! ${counts}.`
  if (result === "partial") {
    const why = [cut.length && `${cut.length} relay${cut.length === 1 ? "" : "s"} didn't finish`, failed && `${failed} couldn't be saved here`].filter(Boolean).join("; ")
    return `Import partly done: ${counts}${why ? `. ${why}` : ""}. Run it again to fill the gaps.`
  }
  return "Import failed: nothing came in from your relays. Check your connection and run it again."
}

const DM_KINDS = new Set([4, 13, 14, 1059, 1060])

/** The importer without the lock, in parts, for the Vault jobs (import-jobs.js), which hold the lock themselves.
 *  `phases`: { lanes, walk, tagged } (all on by default, as importOwn). `walkFrom`: Map url -> unix seconds a walk
 *  starts down from (older_relays' cursor); with lanes off, only those relays are walked. `taggedSkip`: relays whose
 *  tagged lane is already done (replies' cursor). `signal` cuts the run between pages. `onWalk(url, until)`: a window
 *  read. `graceMs`: once one lane is done and the account's own notes were found, a lane whose relay then sends nothing
 *  for this long is stopped with what it brought ("overran"), instead of holding up the run (0: never). Adds to the result: lanes { url: { how, oldest } }, walked { url: until reached }, taggedHow { url: how }. */
export const importParts = (...a) => importOwnUnlocked(...a)

async function importOwnUnlocked(vault, pubkey, relays, { startDate = IMPORT_START_DATE, onProgress = () => {}, maxWait = IMPORT_IDLE_MS,
  laneDeadlineMs = IMPORT_LANE_DEADLINE_MS, phases = {}, walkFrom = null, taggedSkip = new Set(), signal, onWalk = () => {}, graceMs = 0 } = {}) {
  const P = { lanes: true, walk: true, tagged: true, ...phases }
  const start = Date.parse(`${startDate}T00:00:00Z`) / 1000
  if (!Number.isFinite(start)) throw new Error(`not a date: ${startDate}`)
  await Promise.any(relays.map(url => pool.ensureRelay(url, { connectionTimeout: 5000 }))).catch(() => { throw new Error("no relay reachable") })
  const end = now()
  const tally = { failed: 0 }
  const cut = new Set()
  const tagged = { found: 0, stored: 0 }
  let found = 0, stored = 0

  const verified = e => { const { id, pubkey: pk, created_at, kind, tags, content, sig } = e; return verifyEvent({ id, pubkey: pk, created_at, kind, tags, content, sig }) }
  const inRange = (e, since, until) => e && e.created_at >= since && (until === undefined || e.created_at <= until)
  const real = (e, since, until) => inRange(e, since, until) && e.pubkey === pubkey && verified(e)
  const tagsMe = (e, since, until) => inRange(e, since, until) && e.pubkey !== pubkey && !DM_KINDS.has(e.kind)
    && (e.tags ?? []).some(t => t?.[0] === "p" && t[1] === pubkey) && verified(e)

  // Per destination: what Haven holds (stored or duplicate), what is being written now, and every id ever seen (found).
  const sink = (route, count) => {
    const had = new Set(), writing = new Set(), sighted = new Set()
    const again = new Map() // id -> a copy another relay sent while the first was being written
    let storing = Promise.resolve()
    const keepNow = evs => {
      for (const e of evs) if (!sighted.has(e.id)) { sighted.add(e.id); count.found++ }
      // A copy is written only if no other copy is held or in flight. One that failed (a timeout) isn't in `had`, so
      // the next relay's copy is written (Tidy 5), and a copy that came while it was in flight gets one more try.
      for (const e of evs) if (writing.has(e.id) && !had.has(e.id)) again.set(e.id, e)
      const fresh = evs.filter(e => !had.has(e.id) && !writing.has(e.id) && writing.add(e.id))
      if (!fresh.length) return storing
      const saved = e => { had.add(e.id); again.delete(e.id) }
      const run = storing.then(async () => {
        count.stored += await storeAll(route, fresh.filter(e => e.kind !== 5), { tally, onSaved: saved })
        count.stored += await storeAll(route, fresh.filter(e => e.kind === 5), { tally, onSaved: saved })
      }).finally(() => {
        for (const e of fresh) writing.delete(e.id)
        const retry = fresh.map(e => again.get(e.id)).filter(Boolean)
        for (const e of retry) again.delete(e.id)
        if (retry.length) keepNow(retry)
      })
      storing = run.catch(() => {})
      return run
    }
    // Waits for every write, including a retry queued by the last one.
    keepNow.drain = async () => { for (let s; s !== storing;) { s = storing; await s } }
    return keepNow
  }
  const own = { get found() { return found }, set found(v) { found = v }, get stored() { return stored }, set stored(v) { stored = v } }
  const keep = sink(vault.outbox, own)
  const keepTagged = sink(vault.inbox ?? vault.outbox, tagged)

  // Progress: each relay's share of the history covered (1 when it's done), averaged; `from` the oldest day reached.
  const covered = new Map(relays.map(url => [url, 0]))
  const reached = new Map() // url -> the oldest second its lane got to
  let oldestDay = end
  const reachedAt = (url, t) => { if (t < (reached.get(url) ?? Infinity)) reached.set(url, t) }
  const report = (url, reached) => {
    if (reached !== undefined) {
      if (url) reachedAt(url, reached)
      covered.set(url, Math.max(covered.get(url), Math.min(1, (end - Math.max(reached, start)) / Math.max(1, end - start))))
      if (reached < oldestDay) oldestDay = Math.max(reached, start)
    }
    const progress = [...covered.values()].reduce((a, b) => a + b, 0) / Math.max(1, covered.size)
    onProgress({ progress, from: day(oldestDay), found, stored, empty: false, tagged: tagged.found })
  }

  // One relay paged from `until` (or now) back to `since`. -> "done" | "short" | "silent" | "overran"
  const page = async (url, since, until, maxPages, deadline, { base = { authors: [pubkey] }, check = real, put = keep, onPage = report, stop } = {}) => {
    let f = { ...base, since, limit: IMPORT_PAGE_LIMIT }
    if (until !== undefined) f.until = until
    const mine = new Set()
    let stepped = false
    for (let n = 0; ; n++) {
      if (signal?.aborted) return "cut"
      if (stop?.aborted || (deadline && Date.now() > deadline)) return "overran"
      if (n === maxPages) return "short"
      const { events, eose } = await importNet.page(url, f, maxWait, { stop, onBeat: () => beat(url) })
      // Checked before a note can count as new, or made-up notes keep a lane paging (Tron, PR 1663).
      const ok = events.filter(e => check(e, since, f.until))
      if (!ok.length) return stop?.aborted ? "overran" : eose ? "done" : n > 0 ? "short" : "silent"
      const oldest = ok.reduce((m, e) => Math.min(m, e.created_at), Infinity)
      const fresh = ok.filter(e => !mine.has(e.id) && mine.add(e.id))
      await saving(url, put(fresh))
      onPage(url, oldest)
      let u = oldest // inclusive: notes sharing that second come back and are skipped
      if (!fresh.length) {
        if (stepped) return "done"
        stepped = true
        u = oldest - 1
      } else stepped = false
      if (u < since) return "done"
      f = { ...f, until: u }
    }
  }

  // When each relay last sent something, for `graceMs`; Infinity while the vault is still writing what it sent.
  const beats = new Map()
  const beat = url => beats.set(url, Date.now())
  const saving = async (url, p) => { beats.set(url, Infinity); try { return await p } finally { beat(url) } }

  // The vault's own copy of the history, for the negentropy vector: paged, as Haven caps a query.
  const vaultHave = async () => {
    const have = new Map()
    let until
    for (;;) {
      const evs = await vault.outbox.query({ authors: [pubkey], since: start, ...(until !== undefined && { until }), limit: 5000 }).catch(() => [])
      const fresh = evs.filter(e => !have.has(e.id))
      for (const e of fresh) have.set(e.id, { id: e.id, created_at: e.created_at })
      if (!fresh.length) break
      until = evs.reduce((m, e) => Math.min(m, e.created_at), Infinity)
    }
    return [...have.values()]
  }
  let haveOnce
  const have = () => (haveOnce ??= vaultHave())

  // Fetch exactly `ids` from one relay; -> the ids it didn't hand over (or that failed the check).
  const byId = async (url, ids, stop) => {
    const left = []
    for (let i = 0; i < ids.length; i += IMPORT_PAGE_LIMIT) {
      const batch = ids.slice(i, i + IMPORT_PAGE_LIMIT)
      const want = new Set(batch)
      const { events } = await importNet.page(url, { ids: batch, limit: batch.length }, maxWait, { stop, onBeat: () => beat(url) })
      const ok = events.filter(e => want.has(e.id) && real(e, start))
      const got = new Set(ok.map(e => e.id))
      await saving(url, keep(ok))
      left.push(...batch.filter(id => !got.has(id)))
    }
    return left
  }

  // NIP-77 for one relay, if it may speak it. -> true when every id it listed is now in hand.
  const negentropy = async (url, stop) => {
    const key = norm(url)
    if (Date.now() - (negUnsupported.get(key) ?? -Infinity) < NEG_RETRY_MS) return false
    let need
    try {
      need = await importNet.negentropy(url, { authors: [pubkey], since: start }, await have(), { stop, onBeat: () => beat(url) })
    } catch (e) {
      // Only a relay that said no is skipped for a day. A silent one may just have been slow to answer while the
      // page was busy checking another relay's notes (relay.nos.social, live), so it's asked again next time.
      if (e?.refused || (e?.unsupported && !e.silent)) negUnsupported.set(key, Date.now())
      return false
    }
    let left = await byId(url, need, stop)
    if (left.length) left = await byId(url, left, stop) // asked once more, as the apps do
    if (left.length) return false
    report(url, start)
    return true
  }

  // Each relay's own lane: NIP-77 where it speaks it, else its whole history paged newest first.
  const lanes = new Map(), walked = new Map(), taggedHow = new Map()
  const redo = []
  if (P.lanes) {
    const stops = new Map(relays.map(url => [url, new AbortController()]))
    let doneAt = 0
    const quiet = graceMs && setInterval(() => {
      if (!doneAt || !found) return
      for (const [url, c] of stops) if (!lanes.has(url) && Date.now() - Math.max(doneAt, beats.get(url) ?? 0) >= graceMs) c.abort()
    }, Math.min(250, graceMs))
    await Promise.all(relays.map(async url => {
      const stop = stops.get(url).signal
      if (await negentropy(url, stop)) { lanes.set(url, { how: "done", oldest: start }); doneAt ||= Date.now(); return }
      const how = await page(url, start, undefined, IMPORT_LANE_MAX_PAGES, Date.now() + laneDeadlineMs, { stop })
      lanes.set(url, { how, oldest: reached.get(url) ?? end })
      if (how === "done") doneAt ||= Date.now()
      if (how === "done") report(url, start)
      else redo.push(url)
    })).finally(() => clearInterval(quiet))
  } else if (walkFrom) redo.push(...[...walkFrom.keys()])

  // The old walk, ten days at a time, for the lanes that didn't finish (or, for older_relays, from where each relay
  // was left). A relay finishes only if every window it was asked for ended on its own; a dropped one, or a window cut
  // short, leaves it in `cut` (the import is partial).
  if (P.walk && redo.length) {
    await Promise.all(redo.map(async url => {
      let silentRow = 0
      for (let until = walkFrom?.get(url) ?? end; until > start; until -= IMPORT_WINDOW) {
        if (signal?.aborted) { cut.add(url); return }
        const since = Math.max(start, until - IMPORT_WINDOW)
        const how = await page(url, since, until, IMPORT_WINDOW_MAX_PAGES)
        if (how !== "done") cut.add(url)
        if (how === "cut") return
        walked.set(url, since)
        onWalk(url, since)
        silentRow = how === "silent" ? silentRow + 1 : 0
        if (silentRow >= IMPORT_SILENT_WINDOWS) return
      }
      report(url, start)
    }))
  } else for (const url of redo) cut.add(url)

  // Notes that tag you, every relay at once, paged back to the start date (a lane that doesn't finish leaves it cut).
  if (P.tagged) await Promise.all(relays.filter(url => !taggedSkip.has(url)).map(async url => {
    const how = await page(url, start, undefined, IMPORT_LANE_MAX_PAGES, Date.now() + laneDeadlineMs,
      { base: { "#p": [pubkey] }, check: tagsMe, put: keepTagged, onPage: () => report() })
    taggedHow.set(url, how)
    // Only a finished lane is done: a relay that never answered the tagged filter (silent) didn't give its replies
    // and mentions either, so the import can't say complete (it did: Tron, 2026-11-05 first-run plan item 5).
    if (how !== "done") cut.add(url)
  }))
  await keep.drain()
  await keepTagged.drain()
  const out = { found, stored, failed: tally.failed, cut: [...cut], tagged: { ...tagged },
    lanes: Object.fromEntries(lanes), walked: Object.fromEntries(walked), taggedHow: Object.fromEntries(taggedHow) }
  return { ...out, result: importResult({ relays: relays.length, ...out, found: found + tagged.found, stored: stored + tagged.stored }) }
}

/**
 * Writes events into a Haven route 100 at a time, not one round trip after another: a first sync's 500 notes took
 * ~1 s in turn. Haven takes one request per id at a time, so a note another sync (Refresh, the background tick)
 * is writing right now counts as a duplicate here. `onSaved(ev)` for each Haven now holds (stored or duplicate);
 * `tally` counts failed writes instead of throwing. -> how many were stored
 */
export async function storeAll(route, evs, { tally, onSaved } = {}) {
  let stored = 0
  for (let i = 0; i < evs.length; i += 100) {
    const rs = await Promise.all(evs.slice(i, i + 100).map(ev => route.event(ev).then(r => {
      if (r?.ok || /^duplicate:/.test(r?.message ?? "")) onSaved?.(ev)
      return r
    }, e => {
      if (/already in flight/.test(e?.message)) return { ok: false }
      // With a tally, a write Haven didn't answer (a timeout) is counted and the rest go on (Tidy 6); without one it
      // throws, as before.
      if (tally) { tally.failed = (tally.failed ?? 0) + 1; return { ok: false } }
      throw e
    })))
    stored += rs.filter(r => r?.ok).length
  }
  return stored
}

export async function readOwn(vault, pubkey, kinds, limit = 100) {
  const evs = await vault.outbox.query({ kinds, authors: [pubkey], limit })
  return evs.sort((a, b) => b.created_at - a.created_at)
}

/**
 * What the signer sent back must be the event asked for, validly signed by the signed-in account. Haven doesn't
 * check the author on its own: the outbox connection is authed with the whitelisted device key, so an event from
 * another key (an extension switched to another account mid-session) would be stored and published as this one's.
 * Each throw carries `fixed`: our own sentence, which is safe for the Messages screen to show as it is (dms.js
 * sendFailure). A signer's or a relay's own text never does.
 */
export function checkSigned(event, template, pubkey) {
  if (event?.pubkey !== pubkey) throw Object.assign(new Error("Your signer signed with a different account than the one signed in here. Switch it back, or sign out and sign in again."), { fixed: true })
  if (event.kind !== template.kind || event.content !== template.content || event.created_at !== template.created_at || JSON.stringify(event.tags) !== JSON.stringify(template.tags))
    throw Object.assign(new Error("Your signer changed the note before signing it, so it wasn't posted."), { fixed: true })
  // A fresh copy: verifyEvent trusts a "verified" flag a signed event object carries, and that flag survives a spread.
  const { id, created_at, kind, tags, content, sig } = event
  const copy = { id, pubkey, created_at, kind, tags, content, sig }
  if (!verifyEvent(copy)) throw Object.assign(new Error("Your signer sent back a note with a bad signature, so it wasn't posted."), { fixed: true })
  // A list this browser signed is the owner's own edit: the wipe alarm stays quiet for it (list-wipe-alarm.js).
  recordOwnList(copy)
  return copy
}

/**
 * Sign, store in Haven's outbox, then send to the relays publishRelays picks. `tags`: a reply's or quote's (actions.js).
 * -> { event, local, relays: [{url, ok, message, local}], inbox } with `local` set on this machine's own relay; `inbox`:
 * the copies to tagged people's inboxes (inbox-targets.js sendToInboxes), a Promise that never rejects
 */
export async function publishNote(vault, signer, pubkey, content, writeRelays, tags = []) {
  return publishKind(vault, signer, pubkey, 1, content, writeRelays, tags)
}

/** Whether one of the first `count` publish results (the network relays; this machine's own relay comes after them)
 *  took the event. */
const reachedNetwork = (results, count) => results.slice(0, count).some(r => r.status === "fulfilled")

/** A signed event no relay took, sent again as it is: it is already in Haven, so a retry neither signs a second note
 *  nor leaves two copies in the vault (bug hunt 2026-11-05 #7). -> publishKind's shape */
export async function republish(event, writeRelays) {
  const { network, local: own } = publishRelays(writeRelays)
  const urls = [...network, ...own]
  const results = await Promise.allSettled(pool.publish(urls, event))
  const inbox = reachedNetwork(results, network.length) ? sendToInboxes(event, { relays: writeRelays, sentTo: urls }) : Promise.resolve([])
  return { event, inbox, local: { ok: true, message: "" }, relays: results.map((r, i) => ({ url: urls[i], ok: r.status === "fulfilled", message: r.status === "fulfilled" ? r.value : String(r.reason?.message ?? r.reason), local: i >= network.length })) }
}

/** Whether `event` (signed, no relay took it) is the post `built` would make: same kind 1, content and tags (the client
 *  tag and relay hints publishKind adds aside), so Post sends that one again instead of signing another. */
export function sameUnsent(event, built) {
  if (!event || event.kind !== 1 || event.content !== built.content) return false
  // Relay hints aside too: publishKind fills them from a lookup, which may have found a list the first time and not now.
  const tags = t => JSON.stringify(unhinted((t ?? []).filter(x => x[0] !== "client")))
  return tags(event.tags) === tags(built.tags)
}

/** publishNote for any kind: an article (30023) or a poll (1068) from Compose goes out the same way. */
export async function publishKind(vault, signer, pubkey, kind, content, writeRelays, tags = []) {
  signer = untilCancelled(signer) // Cancel during the lookup stops it too
  // Relay hints on e, q and p tags: where the note or person can be found (relay-hints.js, W-O4).
  const hinted = await withRelayHints(tags, kind, { vault, relays: writeRelays })
  const template = { kind, created_at: now(), tags: appendClientTag(hinted, kind), content }
  const event = checkSigned(await signer.signEvent(template), template, pubkey)
  const local = await vault.outbox.event(event)
  if (!local.ok) throw new Error(`Your vault refused the ${kind === 1 ? "note" : "post"}: ${local.message}`)
  const { network, local: own } = publishRelays(writeRelays)
  const urls = [...network, ...own]
  const results = await Promise.allSettled(pool.publish(urls, event))
  // The people it tags get a copy in their inboxes too (NIP-65), in the background: never counted as "sent". Only once
  // one of your network relays took it: a note Compose keeps as unsent must not already be on their inboxes.
  const inbox = reachedNetwork(results, network.length) ? sendToInboxes(event, { vault, relays: writeRelays, sentTo: urls }) : Promise.resolve([])
  return { event, inbox, local, relays: results.map((r, i) => ({ url: urls[i], ok: r.status === "fulfilled", message: r.status === "fulfilled" ? r.value : String(r.reason?.message ?? r.reason), local: i >= network.length })) }
}
