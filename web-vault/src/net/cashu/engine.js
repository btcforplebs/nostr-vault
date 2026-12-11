// The built-in Cashu wallet's engine in this browser: haven-go's wallet, the same one the apps run, inside haven.wasm
// (haven-go/cashu_wallet_wasm.go: havenCashuOpen / havenCashuCall). Only where the page runs its own Haven: box mode
// and guest pages load no haven.wasm, and there the built-in wallet isn't offered.
import { cashuStore } from "./store.js"

export class CashuError extends Error {
  constructor(message, code) { super(message); this.code = code }
}

/** Whether this page has the engine. */
export const cashuAvailable = (g = globalThis) => typeof g.havenCashuOpen === "function" && typeof g.havenCashuCall === "function"

function reply(text) {
  let r
  try { r = JSON.parse(text) } catch { throw new CashuError("The wallet sent back something it shouldn't.", "error") }
  if (!r.ok) throw new CashuError(r.error || "The wallet call failed.", r.code || "error")
  return r.result
}

const open = new Map() // pubkey -> Promise<engine>

/** The account's engine: { call(method, args) -> result }. Throws CashuError (with the engine's code) on a refusal. */
export function cashuEngine(pubkey, { g = globalThis, store = cashuStore(pubkey) } = {}) {
  if (!open.has(pubkey)) {
    const p = (async () => {
      if (!cashuAvailable(g)) throw new CashuError("This page has no built-in wallet.", "unavailable")
      const { handle } = reply(await g.havenCashuOpen(pubkey, store))
      return { call: async (method, args) => reply(await g.havenCashuCall(handle, method, args ? JSON.stringify(args) : "")) }
    })()
    open.set(pubkey, p)
    p.catch(() => open.delete(pubkey))
  }
  return open.get(pubkey)
}

/** For tests: forget the opened engines. */
export const forgetCashuEngines = () => open.clear()
