// Profiles of other people opened in this browser, kept across page loads: their newest notes and reposts and their
// relay and follow lists, for the PEOPLE_KEEP opened most recently. A revisit after a reload draws them at once and
// asks the relays behind them (profile-load audit 2026-12-07 #3). Haven /feed can't hold them: it is the Following
// feed's store, and opening a stranger's profile mustn't fill it (net/person.js). Only events that came through
// pool.js (verified) are put here. Named "haven:<pubkey>:people" so sign-out's store wipe takes it
// (haven/vault.js PAGE_STORES). A failed read or write keeps nothing: this is only a cache.
import { loadSession } from "../session.js"
import { pack, unpack } from "./wot-store.js"
import { isReply } from "./profile-tabs.js"

export const peopleDbName = pubkey => `haven:${pubkey}:people`
/** Profiles kept; the one opened longest ago goes past this. */
export const PEOPLE_KEEP = 50
/** Notes, replies and reposts kept per profile: one opening page, newest first. */
export const PEOPLE_NOTES = 50
/** Their own notes (not replies or reposts) kept on top of those, so the Notes tab of someone who mostly replies or
 *  reposts isn't empty on a revisit while older pages load. */
export const PEOPLE_OWN_NOTES = 20

/** A record as kept: their notes (newest first, at most PEOPLE_NOTES), their lists with the follow list packed. */
export function toRecord(pubkey, { notes, lists } = {}, at = Date.now()) {
  const rec = { pubkey, at }
  if (notes) {
    const sorted = [...notes].sort((a, b) => b.created_at - a.created_at)
    const top = sorted.slice(0, PEOPLE_NOTES), ids = new Set(top.map(e => e.id))
    const own = sorted.filter(e => e.kind === 1 && !isReply(e) && !ids.has(e.id)).slice(0, PEOPLE_OWN_NOTES)
    rec.notes = [...top, ...own]
  }
  if (lists) rec.lists = { relays: lists.relays, found: !!lists.found, ...(lists.contacts ? { contacts: pack(lists.contacts) } : {}) }
  return rec
}
/** Back to { notes, lists } as person.js holds them; the follow list comes back as a FollowList (tags, created_at). */
export function fromRecord(rec) {
  if (!rec) return null
  const lists = rec.lists && { relays: rec.lists.relays, found: rec.lists.found, contacts: rec.lists.contacts ? unpack(rec.lists.contacts) : undefined }
  return { notes: rec.notes ?? [], lists }
}

/** A store in memory, with the same calls: for tests, and where there is no IndexedDB. */
export function memoryPeople(keep = PEOPLE_KEEP) {
  const rows = new Map()
  return {
    async get(pk) { return fromRecord(rows.get(pk)) },
    async put(pk, part) {
      const had = rows.get(pk)
      const rec = toRecord(pk, part)
      rows.set(pk, { ...had, ...rec })
      const old = [...rows.values()].sort((a, b) => b.at - a.at).slice(keep)
      for (const r of old) rows.delete(r.pubkey)
    },
    size: () => rows.size,
  }
}

const none = { get: async () => null, put: async () => {} }
const stores = new Map()
const signedInNow = () => globalThis.localStorage ? loadSession(globalThis.localStorage)?.pubkey : undefined

/** The signed-in account's store, or one that keeps nothing (no IndexedDB, nobody signed in). */
export function peopleStore(pubkey = signedInNow(), idb = globalThis.indexedDB) {
  if (!idb || !pubkey) return none
  if (!stores.has(pubkey)) stores.set(pubkey, openStore(pubkey, idb))
  return stores.get(pubkey)
}

function openStore(pubkey, idb) {
  // `gone` once the database is deleted under us (sign-out, here or in another tab): no write may create it again.
  let db = null, gone = false, existed = false
  const open = () => db ??= new Promise((resolve, reject) => {
    if (gone || signedInNow() !== pubkey) { gone = true; return reject(new Error("signed out")) }
    const req = idb.open(peopleDbName(pubkey), 1)
    req.onupgradeneeded = () => {
      if (existed) { gone = true; req.transaction.abort(); return }
      req.result.createObjectStore("people", { keyPath: "pubkey" }).createIndex("at", "at")
    }
    req.onsuccess = () => {
      existed = true
      req.result.onversionchange = () => { req.result.close(); db = null; gone = true }
      resolve(req.result)
    }
    req.onerror = () => { db = null; reject(req.error) }
  })
  const tx = (mode, f) => open().then(d => new Promise((resolve, reject) => {
    const t = d.transaction("people", mode)
    let out
    f(t.objectStore("people"), v => { out = v })
    t.oncomplete = () => resolve(out)
    t.onerror = t.onabort = () => reject(t.error)
  }))
  return {
    async get(pk) {
      try { return fromRecord(await tx("readonly", (s, set) => { s.get(pk).onsuccess = e => set(e.target.result) })) } catch { return null }
    },
    async put(pk, part) {
      try {
        await tx("readwrite", s => {
          s.get(pk).onsuccess = e => {
            s.put({ ...e.target.result, ...toRecord(pk, part) })
            // Past PEOPLE_KEEP, the ones opened longest ago go (oldest first on the "at" index).
            s.count().onsuccess = c => {
              let extra = (c.target.result ?? 0) - PEOPLE_KEEP
              if (extra <= 0) return
              s.index("at").openCursor().onsuccess = cur => {
                const k = cur.target.result
                if (!k || extra-- <= 0) return
                k.delete(); k.continue()
              }
            }
          }
        })
      } catch {}
    },
  }
}
