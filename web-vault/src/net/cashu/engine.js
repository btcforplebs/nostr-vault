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

export const OTHER_TAB = "Your built-in wallet is open in another tab of this browser. Use it there, or close that tab and reload this one."

/**
 * One tab owns an account's engine (Tron M2 on #3550): the engine reads its state once and saves it whole, so a second
 * tab's engine would write its older state over the first one's spends. The owner holds a Web Lock for as long as the
 * page lives; any other tab is refused. A browser without Web Locks can't promise that, so it is refused too.
 * -> resolves once held; throws CashuError "other_tab" when another tab has it.
 */
export function holdCashuLock(pubkey, { locks = globalThis.navigator?.locks } = {}) {
  if (!locks?.request) return Promise.reject(new CashuError("This browser can't keep the built-in wallet safe in more than one tab, so it isn't offered here.", "no_locks"))
  return new Promise((resolve, reject) => {
    locks.request(`haven-cashu:${pubkey}`, { ifAvailable: true }, lock => {
      if (!lock) { reject(new CashuError(OTHER_TAB, "other_tab")); return }
      resolve()
      return new Promise(() => {}) // held until the page goes
    }).catch(reject)
  })
}

/** The account's engine: { call(method, args) -> result }. Throws CashuError (with the engine's code) on a refusal. */
export function cashuEngine(pubkey, { g = globalThis, store = cashuStore(pubkey), lock = holdCashuLock } = {}) {
  if (!open.has(pubkey)) {
    const p = (async () => {
      if (!cashuAvailable(g)) throw new CashuError("This page has no built-in wallet.", "unavailable")
      await lock(pubkey)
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
