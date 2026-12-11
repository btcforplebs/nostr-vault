// Which of the account's wallet events on the Vault this browser has already opened or sent (Tron must-fix on #3552):
// a restore that couldn't open every 7375 (a refused extension prompt) or a newer backup imported later leaves ids not
// in here, and those ask for another restore, as the iPhone reads again while CashuRestoreOutcome.readAgain. Event ids
// only, never content. Per account in localStorage ("…:<pubkey>", so sign-out's accountKeys wipe takes it).
const KEY = "nv-cashu-seen"
const key = pubkey => `${KEY}:${pubkey}`

export function loadSeen(pubkey, storage = globalThis.localStorage) {
  try { const v = JSON.parse(storage?.getItem?.(key(pubkey)) ?? "[]"); return new Set(Array.isArray(v) ? v : []) } catch { return new Set() }
}

/** Add `ids`; with `onVault` (every wallet id the Vault holds now), keep only those, so the list never outgrows it. */
export function markSeen(pubkey, ids = [], { onVault, storage = globalThis.localStorage } = {}) {
  if (!pubkey) return
  const seen = loadSeen(pubkey, storage)
  for (const id of ids) if (id) seen.add(id)
  const kept = onVault ? [...seen].filter(id => onVault.has(id)) : [...seen]
  try { storage?.setItem?.(key(pubkey), JSON.stringify(kept)) } catch {}
}
