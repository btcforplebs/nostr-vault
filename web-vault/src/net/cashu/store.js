// Where the built-in wallet's engine keeps its state in this browser (design §2 "Local cache": AES-GCM IndexedDB, as
// net/wallet.js keeps the NWC link). One record per account in "haven:<pubkey>:cashu", so sign-out's store wipe takes
// it (haven/vault.js PAGE_STORES). The JSON is sealed under a non-extractable AES-GCM key kept beside it: that keeps
// it out of plain sight, it is not protection from script on this page. The copy on the user's Vault is the truth.
// save() settles only once the IndexedDB transaction has committed: the engine calls a mint only after it does.

export const cashuDbName = pubkey => `haven:${pubkey}:cashu`

export function cashuStore(pubkey, { idb = globalThis.indexedDB, subtle = globalThis.crypto?.subtle } = {}) {
  const open = () => new Promise((resolve, reject) => {
    const req = idb.open(cashuDbName(pubkey), 1)
    req.onupgradeneeded = () => req.result.createObjectStore("cashu")
    req.onsuccess = () => { req.result.onversionchange = () => req.result.close(); resolve(req.result) }
    req.onerror = () => reject(req.error)
  })
  const run = (mode, f) => open().then(db => new Promise((resolve, reject) => {
    const tx = db.transaction("cashu", mode), req = f(tx.objectStore("cashu"))
    tx.oncomplete = () => { db.close(); resolve(req.result) }
    tx.onerror = tx.onabort = () => { db.close(); reject(tx.error ?? new Error("The wallet couldn't be saved in this browser.")) }
  }))
  return {
    /** The state JSON, or null when there is none. */
    async load() {
      const rec = await run("readonly", s => s.get("state"))
      if (!rec) return null
      return new TextDecoder().decode(await subtle.decrypt({ name: "AES-GCM", iv: rec.iv }, rec.key, rec.data))
    },
    async save(json) {
      const old = await run("readonly", s => s.get("state"))
      const key = old?.key ?? await subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"])
      const iv = crypto.getRandomValues(new Uint8Array(12))
      const data = await subtle.encrypt({ name: "AES-GCM", iv }, key, new TextEncoder().encode(json))
      await run("readwrite", s => s.put({ key, iv, data }, "state"))
    },
  }
}
