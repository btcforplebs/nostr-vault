// One open Vault search (screens/VaultSearch.jsx, the desktop Reader's Vault): your own posts are shown as soon as this
// browser has searched them, and what you reposted, liked and bookmarked fills in below as it is read. Nothing waits on
// a relay. In the background, for the account in use only: the newest bookmark list, its notes, and the liked and
// reposted notes this browser no longer holds (vault-mine.js catchUp), saved so the next search finds them here.
// - Every account signed in on this browser is searched. The others' things come only from what this browser keeps
//   (vault-other-accounts.js): asking a relay for them would tie the accounts together.
// - A signer is never asked. Private bookmarks count once the account in use has opened them (Vault › Bookmarks);
//   another account's never do, since what it opened isn't kept.
// - Your posts still coming into this browser (a first sign-in, an import) show as they are stored: the stores are
//   searched again, nothing more is asked of a relay. What is on screen keeps its place, new matches go after it.
import { NOTE_KINDS, keepOrder, ownMatches, shapeVault, terms } from "./vault-search.js"
import { onSaved, throttle } from "./vault-saved.js"
import { watchOwnPosts } from "./own-posts-loading.js"
import { byIds, catchUp, missingOf, readMine, resolveMine } from "./vault-mine.js"
import { entries } from "./bookmark-entries.js"
import { BOOKMARKS_KIND } from "./bookmarks.js"

const newest = evs => evs.filter(ev => ev?.kind === BOOKMARKS_KIND).sort((a, b) => b.created_at - a.created_at)[0] ?? null

/** The stores are searched again at most this often while your posts come in. */
export const ARRIVE_GAP_MS = 1000

/** The stores' copy of each bookmark. -> Map(entry -> event) */
async function markedHere(stores, list) {
  const out = new Map(), ids = await byIds(stores, list.filter(e => e.startsWith("e:")).map(e => e.slice(2)))
  for (const e of list) if (e.startsWith("e:") && ids.has(e.slice(2))) out.set(e, ids.get(e.slice(2)))
  await Promise.all(list.filter(e => e.startsWith("a:")).map(async e => {
    const [kind, pubkey, ...d] = e.slice(2).split(":")
    const evs = (await Promise.all(stores.map(s => s.query({ kinds: [Number(kind)], authors: [pubkey], "#d": [d.join(":")], limit: 10 }).catch(() => [])))).flat()
    const ev = evs.sort((a, b) => b.created_at - a.created_at)[0]
    if (ev) out.set(e, ev)
  }))
  return out
}

/**
 * `accounts`: [{ pubkey, stores }], the account in use first. `net` (its background work; null offline): {
 * latestBookmarks() -> Promise<event|null>, privateMarks() -> Set of entries already opened, onPrivate(cb) -> off,
 * marks(publicEntries, privateEntries) -> Promise<Map(entry -> event)>, notes(ids) -> Promise<[event]>, save(event) }.
 * `onUpdate({ query, pending, loading, accounts, ...shapeVault })` as results land; `pending`: reposts, likes and
 * bookmarks are still being read; `loading`: your own posts are still coming into this browser. -> { find(text), blocked(set), close() }
 */
export function vaultSearchSession({ accounts, net = null, blocked = new Set(), onUpdate, watch = watchOwnPosts, gapMs = ARRIVE_GAP_MS }) {
  const held = accounts.map((a, i) => ({ ...a, active: i === 0, raw: null, list: null, marked: new Map(), mine: null }))
  let query = "", seq = 0, own = null, started = false, reading = 0, open = true, off = () => {}
  let finding = null, shown = null, hold = false // the search being read; what is on screen; keep its order
  const stale = new Set() // accounts with posts stored since their last read
  const mineOf = a => (a.mine ??= { ...(a.raw ? resolveMine(a.raw) : { reposts: [], likes: [] }), bookmarks: marksOf(a).map(e => a.marked.get(e)).filter(Boolean) })
  const marksOf = a => [...new Set([...entries(a.list?.tags ?? []), ...(a.active ? net?.privateMarks() ?? [] : [])])]
  const publish = () => {
    if (!open || !own) return
    const next = shapeVault(held.map((a, i) => ({ pubkey: a.pubkey, own: own[i].notes, cut: own[i].cut, mine: mineOf(a) })), query, blocked)
    shown = hold && shown ? keepOrder(shown, next) : next
    onUpdate({ query, pending: reading > 0, loading: posts.loading(), accounts: accounts.length, ...shown })
  }
  const landed = a => { a.mine = null; publish() }
  const step = async work => { reading++; try { await work() } catch {} finally { reading--; publish() } }

  const readMarks = async (a, { ask = false } = {}) => {
    const list = marksOf(a), lacks = () => list.filter(e => !a.marked.has(e))
    for (const [e, ev] of await markedHere(a.stores, lacks())) a.marked.set(e, ev)
    landed(a)
    if (!ask || !lacks().length) return
    const priv = net.privateMarks(), pub = new Set(entries(a.list?.tags ?? []))
    for (const [e, ev] of await net.marks(lacks().filter(e => pub.has(e)), lacks().filter(e => !pub.has(e) && priv.has(e)))) a.marked.set(e, ev)
    landed(a)
  }
  // One read at a time per account, so an older one can't land over a newer one; notes the relays sent stay in hand.
  const readLiked = a => step(async () => {
    await (a.liked = (a.liked ?? Promise.resolve()).then(() => readMine(a.stores, a.pubkey)).then(raw => {
      for (const [id, ev] of a.raw?.notes ?? []) if (!raw.notes.has(id)) raw.notes.set(id, ev)
      a.raw = raw
    }))
    landed(a)
    if (!a.active || !net || !open) return
    const missing = missingOf(a.raw)
    if (missing.length) step(() => catchUp(missing, { ask: net.notes, live: () => open, onFound: evs => { for (const ev of evs) { a.raw.notes.set(ev.id, ev); net.save(ev) } landed(a) } }))
  })
  const listHere = async a => newest((await Promise.all(a.stores.map(s => s.query({ kinds: [BOOKMARKS_KIND], authors: [a.pubkey], limit: 5 }).catch(() => [])))).flat())
  const start = () => {
    started = true
    for (const a of held) {
      readLiked(a)
      step(async () => {
        a.list = await listHere(a)
        await readMarks(a)
        if (!a.active || !net || !open) return
        step(async () => {
          const later = await net.latestBookmarks().catch(() => null)
          if (later && later.created_at > (a.list?.created_at ?? 0)) a.list = later
          await readMarks(a, { ask: true })
        })
      })
    }
    // Opened while the search is up (Vault › Bookmarks beside it on the desktop): they count from then on.
    if (net) off = net.onPrivate(() => step(() => readMarks(held[0], { ask: true })))
  }

  // The posts stored since the last read, for the search that is up. A new search reads them itself.
  let turn = Promise.resolve()
  const refresh = () => (turn = turn.then(async () => {
    await finding
    if (!open || !own || !stale.size) return
    const n = seq, words = terms(query), which = [...stale]
    stale.clear()
    const got = await Promise.all(which.map(i => ownMatches(held[i].stores, words, held[i].pubkey)))
    if (n !== seq || !open) return
    hold = true
    // A store too busy to answer takes no row away.
    which.forEach((i, k) => { own[i] = got[k].failed ? { ...got[k], notes: [...new Map([...own[i].notes, ...got[k].notes].map(ev => [ev.id, ev])).values()] } : got[k] })
    publish()
  }).catch(() => {}))
  const soon = throttle(refresh, gapMs)
  const offSaved = onSaved((route, ev) => {
    if (!NOTE_KINDS.includes(ev?.kind) && ev?.kind !== 5) return
    const i = held.findIndex(a => a.pubkey === ev.pubkey)
    if (i >= 0 && started) { stale.add(i); soon.call() }
  })
  // All in: everything is read once more, the reposts, likes and bookmarks that came with your posts too.
  const allIn = a => {
    if (!started || !open) return
    stale.add(held.indexOf(a))
    hold = true
    step(refresh)
    readLiked(a)
    step(async () => {
      const later = await listHere(a)
      if (later && later.created_at > (a.list?.created_at ?? 0)) a.list = later
      await readMarks(a, { ask: !!net && open })
    })
  }
  const posts = watch(held[0].pubkey, ({ ended }) => { if (ended) allIn(held[0]); else publish() })

  return {
    async find(text) {
      const n = ++seq, words = terms(text)
      if (!words) { query = ""; own = null; return }
      if (!started) start()
      const read = finding = Promise.all(held.map(a => ownMatches(a.stores, words, a.pubkey)))
      const got = await read
      if (n !== seq || !open) return // the field has moved on
      query = text; own = got; shown = null; hold = false
      publish()
    },
    blocked(set) { if (set === blocked) return; blocked = set; publish() },
    close() { open = false; off(); offSaved(); soon.stop(); posts.stop() },
  }
}
