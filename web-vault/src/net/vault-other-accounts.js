// The Vault's search over the other accounts signed in on this browser (Logen 2026-12-25). Haven runs for the account
// in use only, and keeps each account's notes in its own IndexedDB ("haven:<pubkey>:<route>", haven/vault.js), so the
// others' are read here straight from there: read only, closed right after each read (a sign-out deletes them), and
// nothing about them is asked of a relay or a signer. On a box (NV for Linux) one vault holds every account's notes.
import { BOX } from "../box/mode.js"
import { matchesNote, terms } from "./vault-search.js"

const AUTHOR_KIND = "pk_k_ca" // haven-go/idbstore idxAuthorKind: [pubkey, kind, created_at]
const newestFirst = (a, b) => b.created_at - a.created_at
const done = req => new Promise((res, rej) => { req.onsuccess = () => res(req.result); req.onerror = () => rej(req.error) })
const eventOf = row => { try { const ev = JSON.parse(row?.j); return ev?.id === row.id ? ev : null } catch { return null } }

/** One read of a database that exists; null when there is none. An open never makes one, nor changes its version. */
async function read(idb, name, run) {
  if (!idb) return null
  if (typeof idb.databases === "function" && !(await idb.databases().catch(() => [])).some(d => d.name === name)) return null
  const db = await new Promise(res => {
    const r = idb.open(name)
    r.onsuccess = () => res(r.result); r.onerror = () => res(null); r.onupgradeneeded = () => r.transaction.abort()
  })
  if (!db) return null
  db.onversionchange = () => db.close()
  try { return db.objectStoreNames.contains("events") ? await run(db.transaction("events").objectStore("events")) : null } finally { db.close() }
}

/** An account's kept notes as a store the search can ask: query({ ids } | { kinds, authors, "#d", search, until, limit })
 *  -> [event] newest first. What the account itself wrote is read once and kept in memory while the search is open. */
export function keptStore(pubkey, route, idb = globalThis.indexedDB) {
  const name = `haven:${pubkey}:${route}`, kept = new Map() // kind -> Promise<[event]>
  const written = (author, kind) => read(idb, name, async store => {
    const rows = await done(store.index(AUTHOR_KIND).getAll(IDBKeyRange.bound([author, kind], [author, kind, []])))
    return rows.map(eventOf).filter(ev => ev?.pubkey === author && ev.kind === kind).sort(newestFirst)
  }).then(evs => evs ?? [])
  const own = kind => { if (!kept.has(kind)) kept.set(kind, written(pubkey, kind)); return kept.get(kind) }
  return {
    async query(f) {
      if (f.ids) return (await read(idb, name, store => Promise.all(f.ids.map(id => done(store.get(id)))))) ?.map(eventOf).filter(Boolean) ?? []
      const words = f.search ? terms(f.search) : null
      if (f.search && !words) return []
      const lists = await Promise.all((f.authors ?? []).flatMap(a => (f.kinds ?? []).map(k => (a === pubkey ? own(k) : written(a, k)))))
      return lists.flat()
        .filter(ev => (f.until == null || ev.created_at <= f.until) && (!f["#d"] || f["#d"].includes(ev.tags?.find(t => t[0] === "d")?.[1] ?? "")) && (!words || matchesNote(words, ev)))
        .sort(newestFirst).slice(0, f.limit ?? Infinity)
    },
  }
}

/** The stores holding `pubkey`'s things: this vault's for the account in use (and for every account on a box). */
export const storesOf = (vault, me, pubkey, { box = BOX, idb } = {}) =>
  (pubkey === me || box ? [vault.outbox, vault.inbox, vault.feed] : ["outbox", "inbox", "feed"].map(r => keptStore(pubkey, r, idb)))

/** Posts by the other accounts that match, for the Web of Trust search's "N in your Vault". -> [event] */
export async function othersMatching(vault, me, accounts, text, { limit = 100, ...opts } = {}) {
  const others = accounts.filter(pk => pk !== me)
  return (await Promise.all(others.map(pk => storesOf(vault, me, pk, opts)[0].query({ kinds: [1], authors: [pk], search: text, limit }).catch(() => [])))).flat()
}
