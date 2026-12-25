// One open Vault search (screens/VaultSearch.jsx, the desktop Reader's Vault): your own posts are shown as soon as this
// browser has searched them, and what you reposted, liked and bookmarked fills in below as it is read. Nothing waits on
// a relay. In the background, for the account in use only: the newest bookmark list, its notes, and the liked and
// reposted notes this browser no longer holds (vault-mine.js catchUp), saved so the next search finds them here.
// - Every account signed in on this browser is searched. The others' things come only from what this browser keeps
//   (vault-other-accounts.js): asking a relay for them would tie the accounts together.
// - A signer is never asked. Private bookmarks count once the account in use has opened them (Vault › Bookmarks);
//   another account's never do, since what it opened isn't kept.
import { ownMatches, shapeVault, terms } from "./vault-search.js"
import { byIds, catchUp, missingOf, readMine, resolveMine } from "./vault-mine.js"
import { entries } from "./bookmark-entries.js"
import { BOOKMARKS_KIND } from "./bookmarks.js"

const newest = evs => evs.filter(ev => ev?.kind === BOOKMARKS_KIND).sort((a, b) => b.created_at - a.created_at)[0] ?? null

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
 * `onUpdate({ query, pending, accounts, ...shapeVault })` as results land; `pending`: reposts, likes and bookmarks are
 * still being read. -> { find(text), blocked(set), close() }
 */
export function vaultSearchSession({ accounts, net = null, blocked = new Set(), onUpdate }) {
  const held = accounts.map((a, i) => ({ ...a, active: i === 0, raw: null, list: null, marked: new Map(), mine: null }))
  let query = "", seq = 0, own = null, started = false, reading = 0, open = true, off = () => {}
  const mineOf = a => (a.mine ??= { ...(a.raw ? resolveMine(a.raw) : { reposts: [], likes: [] }), bookmarks: marksOf(a).map(e => a.marked.get(e)).filter(Boolean) })
  const marksOf = a => [...new Set([...entries(a.list?.tags ?? []), ...(a.active ? net?.privateMarks() ?? [] : [])])]
  const publish = () => {
    if (!open || !own) return
    onUpdate({ query, pending: reading > 0, accounts: accounts.length, ...shapeVault(held.map((a, i) => ({ pubkey: a.pubkey, own: own[i].notes, cut: own[i].cut, mine: mineOf(a) })), query, blocked) })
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
  const start = () => {
    started = true
    for (const a of held) {
      step(async () => {
        a.raw = await readMine(a.stores, a.pubkey)
        landed(a)
        if (!a.active || !net || !open) return
        const missing = missingOf(a.raw)
        if (missing.length) step(() => catchUp(missing, { ask: net.notes, live: () => open, onFound: evs => { for (const ev of evs) { a.raw.notes.set(ev.id, ev); net.save(ev) } landed(a) } }))
      })
      step(async () => {
        a.list = newest((await Promise.all(a.stores.map(s => s.query({ kinds: [BOOKMARKS_KIND], authors: [a.pubkey], limit: 5 }).catch(() => [])))).flat())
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

  return {
    async find(text) {
      const n = ++seq, words = terms(text)
      if (!words) { query = ""; own = null; return }
      if (!started) start()
      const got = await Promise.all(held.map(a => ownMatches(a.stores, words, a.pubkey)))
      if (n !== seq || !open) return // the field has moved on
      query = text; own = got
      publish()
    },
    blocked(set) { if (set === blocked) return; blocked = set; publish() },
    close() { open = false; off() },
  }
}
