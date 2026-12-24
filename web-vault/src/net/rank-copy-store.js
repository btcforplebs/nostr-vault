// This browser's copy of a desktop Vault's trust rank, one per account (net/trust-rank-copy.js): the web twin of Apple
// Services/TrustRankCopyStore.swift. The user adds it as a file (components/RankFileRow.jsx, checked by
// net/rank-copy-import.js): the page has no mesh to fetch it over, and nothing sends it over the web. On a box, the
// page the box serves gets the box's own by itself (box/box-rank.js). It is kept in
// IndexedDB, read back the first time a screen asks, and goes on Remove and with the account's stores on sign-out.
// With no copy the globe's far rings stay faint and Hop 3/4/5 stay greyed.
//
// A test build (NV_RANK_FIXTURES=1, vite.config.js) adds `globalThis.__nvSetRankCopy(account, json)`, so a headless
// check can hand the globe a copy. A real build leaves that code out (__NV_RANK_FIXTURES__ is false).
import { parse } from "./trust-rank-copy.js"
import { loadSession, ownPubkeys } from "../session.js"

const copies = new Map() // account hex -> copy
const listeners = new Set()
const keyOf = account => String(account ?? "").toLowerCase()
const tell = key => { for (const f of listeners) f(key) }

/** Named so sign-out's store wipe takes it (haven/vault.js PAGE_STORES). */
export const rankDbName = pubkey => `haven:${pubkey}:rankcopy`

const signedInNow = () => globalThis.localStorage ? loadSession(globalThis.localStorage)?.pubkey : undefined
const isHere = account => !!globalThis.localStorage && ownPubkeys(globalThis.localStorage).has(account)

/**
 * Where the copies are kept: { read(account) -> text or null, write(account, text or null) }. Each call opens and
 * closes its own connection, so sign-out's delete never waits on one, and none opens for an account that isn't signed
 * in: opening would create the database again after sign-out deleted it. Another tab can still sign out while a call
 * runs, so it looks again once open and once done; if this browser no longer has the account (`here`), it deletes the
 * database and rejects with { gone: true }. Switching to another account isn't that: the ranking stays for the first.
 */
export function rankDisk(idb = globalThis.indexedDB, signedIn = signedInNow, here = isHere) {
  const wipe = (account, reject) => {
    const req = idb.deleteDatabase(rankDbName(account))
    req.onsuccess = req.onerror = () => reject(Object.assign(new Error("signed out"), { gone: true }))
  }
  const run = (account, mode, f) => new Promise((resolve, reject) => {
    if (!idb || signedIn() !== account) return reject(new Error("no store"))
    const req = idb.open(rankDbName(account), 1)
    req.onupgradeneeded = () => req.result.createObjectStore("copy")
    req.onerror = () => reject(req.error)
    req.onsuccess = () => {
      const db = req.result
      db.onversionchange = () => db.close()
      if (!here(account)) { db.close(); return wipe(account, reject) }
      try {
        const t = db.transaction("copy", mode), out = f(t.objectStore("copy"))
        t.oncomplete = () => { db.close(); here(account) ? resolve(out.result) : wipe(account, reject) }
        t.onerror = t.onabort = () => { db.close(); here(account) ? reject(t.error) : wipe(account, reject) }
      } catch (e) { db.close(); reject(e) }
    }
  })
  return {
    read: async account => (await run(account, "readonly", s => s.get("file"))) ?? null,
    write: (account, text) => run(account, "readwrite", s => (text === null ? s.delete("file") : s.put(text, "file"))),
  }
}

let disk = rankDisk()
const asked = new Set() // accounts read from disk already
const turns = new Map() // account -> how many times its copy was set here: a slow read never undoes a newer change
const reading = new Map() // account -> the first read of its kept copy
const turnOf = key => turns.get(key) ?? 0

/** For tests: another place to keep copies, with nothing read yet. */
export function useRankDisk(d) { disk = d; asked.clear(); copies.clear(); reading.clear() }

// The page's other tabs hear of a change and read it again. unref (node only): a test process may still end.
const channel = globalThis.indexedDB && globalThis.BroadcastChannel ? new BroadcastChannel("nv-rank-copy") : null
channel?.unref?.()
if (channel) channel.onmessage = e => { if (typeof e.data === "string" && asked.has(e.data)) readBack(e.data) }

async function readBack(key) {
  const turn = turnOf(key)
  let text
  try { text = await disk.read(key) } catch { return } // can't be read: whatever is here stays
  if (turn !== turnOf(key)) return
  setRankCopy(key, text !== null && parse(text, key) ? text : null)
}

/** The copy for `account`, or null. The first call also starts reading the kept one; onRankCopy says when it is in. */
export function rankCopyFor(account) {
  const key = keyOf(account)
  if (key && !asked.has(key)) { asked.add(key); reading.set(key, readBack(key)) }
  return copies.get(key) ?? null
}

/** The copy for `account` once the kept one has been read, or null. */
export async function storedRankCopy(account) {
  rankCopyFor(account)
  await reading.get(keyOf(account))
  return rankCopyFor(account)
}

/** Shows `input` (file text or object) as `account`'s copy when it parses, for this page only; a copy that doesn't is
 *  refused and the last good one stays, as on the apps. null clears it. -> true when shown or cleared */
export function setRankCopy(account, input) {
  const key = keyOf(account)
  const copy = input === null ? null : parse(input, key)
  if (input !== null && !copy) return false
  turns.set(key, turnOf(key) + 1)
  if (copy) copies.set(key, copy)
  else if (!copies.delete(key)) return true
  tell(key)
  return true
}

/** Shows and keeps a checked copy (rank-copy-import.js `data`). -> { shown, kept, older }: kept false when the
 *  browser wouldn't store it, and it lasts until the page reloads; `older` when an earlier one is still stored and comes
 *  back then. Not shown when another tab signed the account out meanwhile. */
export async function keepRankCopy(account, data) {
  const key = keyOf(account)
  asked.add(key)
  if (!setRankCopy(key, data)) return { shown: false, kept: false }
  try { await disk.write(key, JSON.stringify(data)) } catch (e) {
    if (e?.gone) { setRankCopy(key, null); return { shown: false, kept: false } }
    return { shown: true, kept: false, older: await disk.read(key).then(t => t !== null, () => false) }
  }
  channel?.postMessage(key)
  return { shown: true, kept: true }
}

/** Remove: gone from this browser, then from the page. Throws, with the copy still showing, when it couldn't be. */
export async function removeRankCopy(account) {
  const key = keyOf(account)
  await disk.write(key, null)
  setRankCopy(key, null)
  channel?.postMessage(key)
}

/** Calls `f(account)` on every change. -> unsubscribe */
export function onRankCopy(f) {
  listeners.add(f)
  return () => listeners.delete(f)
}

const fixtures = typeof __NV_RANK_FIXTURES__ !== "undefined" && __NV_RANK_FIXTURES__ === true
if (fixtures) globalThis.__nvSetRankCopy = setRankCopy
