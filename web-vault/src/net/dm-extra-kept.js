// The old-style messages (kind 4) an extra relay had. Haven's /chat takes only gift wraps, and that relay isn't asked
// about that date again, so they are kept here: as they came, still encrypted. Messages opens them with the rest
// (dms.js load), and they show or hide by its own rules (blocked, Requests).
// Everyone the account trusts or has written to is kept. From strangers and blocked people, at most 500 messages, 2 MB and 90 days, as in
// the apps: anyone can send them. Named "haven:<pubkey>:extradms", so a sign-out deletes it (haven/vault.js PAGE_STORES).
import { loadSession } from "../session.js"

export const STRANGERS = { messages: 500, bytes: 2 << 20, seconds: 90 * 86400 }
/** Until Messages has opened everything, someone the account wrote to can look like a stranger: only a flood is cut. */
export const UNSURE = { messages: 5000, bytes: 20 << 20, seconds: Infinity }
export const extraDmsName = pubkey => `haven:${pubkey}:extradms`

/** The ids that go from `rows` ({ id, from, size, saved }): strangers' past the limits, the longest here first. */
export function overStrangers(rows, trusted, now, max = STRANGERS) {
  const out = []
  let n = 0, bytes = 0
  for (const r of rows.filter(r => !trusted(r.from)).sort((a, b) => b.saved - a.saved || b.at - a.at)) {
    n++; bytes += r.size
    if (n > max.messages || bytes > max.bytes || now - r.saved > max.seconds) out.push(r.id)
  }
  return out
}

const signedInNow = () => { try { return loadSession(globalThis.localStorage)?.pubkey } catch { return undefined } }
const stores = new Map()
export function extraDms(pubkey, idb = globalThis.indexedDB) {
  if (!stores.has(pubkey)) stores.set(pubkey, open(pubkey, idb))
  return stores.get(pubkey)
}

function open(pubkey, idb) {
  // Deleted under us (a sign-out, here or in another tab): no write may make it again.
  let db = null, gone = false
  const opened = () => db ??= new Promise((resolve, reject) => {
    const no = why => { db = null; reject(why) }
    if (!idb || gone || signedInNow() !== pubkey) return no(new Error("no store"))
    const req = idb.open(extraDmsName(pubkey), 1)
    req.onupgradeneeded = () => { req.result.createObjectStore("events", { keyPath: "id" }) }
    req.onsuccess = () => {
      req.result.onversionchange = () => { req.result.close(); db = null; gone = true }
      req.result.onclose = () => { db = null }
      resolve(req.result)
    }
    req.onerror = () => no(req.error)
  })
  const run = async (mode, f) => {
    const d = await opened()
    return new Promise((resolve, reject) => {
      const t = d.transaction("events", mode)
      let out
      f(t.objectStore("events"), v => { out = v })
      t.oncomplete = () => resolve(out)
      t.onerror = t.onabort = () => reject(t.error ?? new Error("not saved"))
    })
  }
  return {
    /** Every kept message. [] when there are none, or they can't be read. */
    async all() { try { return (await run("readonly", (s, set) => { s.getAll().onsuccess = e => set(e.target.result) })).map(r => r.event) } catch { return [] } },
    /** Keeps `events`. Throws when one of them couldn't be. `trusted(pubkey)`: whose messages are never dropped;
     *  `sure`: whether it knows everyone the account wrote to. */
    async add(events, { trusted = () => false, sure = true, now = Math.floor(Date.now() / 1000) } = {}) {
      await run("readwrite", s => {
        s.getAll().onsuccess = e => {
          const rows = new Map(e.target.result.map(r => [r.id, r]))
          for (const ev of events) {
            if (rows.has(ev.id)) continue
            const row = { id: ev.id, from: ev.pubkey, at: ev.created_at, saved: now, size: JSON.stringify(ev).length, event: ev }
            rows.set(ev.id, row); s.put(row)
          }
          for (const id of overStrangers([...rows.values()], trusted, now, sure ? STRANGERS : UNSURE)) s.delete(id)
        }
      })
    },
  }
}
