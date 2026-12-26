// One change to a list at a time. A follow, block, mute or bookmark reads the newest copy of its list, edits it, and
// signs the whole list again, so two at once both start from the same copy and the later one drops the earlier's change
// (web bug hunt 2026-12-22, #2). A change made while another is going out waits for it, then reads the list with that
// change in it. One that fails lets the next start all the same.
import { cancelMark, cancelledSince, stopped, untilCancelled } from "../signer/signer-retry.js"

const last = new Map() // list -> the change asked for last, never rejecting

/** Runs `change` once every earlier change to `list` (e.g. "3:<pubkey>") has ended. -> what `change` gives or throws.
 *  Cancel on the signer's pill ends the ones still waiting too: they never start (Tron, PR 4200). */
export function inTurn(list, change) {
  const mark = cancelMark()
  const mine = (last.get(list) ?? Promise.resolve()).then(() => { if (cancelledSince(mark)) throw stopped(); return change() })
  const ended = mine.then(() => {}, () => {}).then(() => { if (last.get(list) === ended) last.delete(list) })
  last.set(list, ended)
  return mine
}

/** How long a signer gets to answer inside a change, as a bunker does (signer/nip46.js). */
export const ANSWER_MS = 60_000

/**
 * `signer` for a change in the queue: an extension's prompt nobody answers would hold every later change to that list
 * until a reload (Tron, PR 4131), so each request to it gets `ANSWER_MS`. After that the change fails, and an answer
 * that still comes is dropped, never published. A bunker has its own limit, with its own words, and the Linux app's question in its
 * window ends by itself; only Cancel is added.
 */
export function timedSigner(signer) {
  if (!signer) return signer
  if (signer.method === "nip46" || signer.method === "app") return untilCancelled(signer)
  const inTime = (ask, late) => (...args) => {
    let timer
    const limit = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error(late)), ANSWER_MS) })
    return Promise.race([Promise.resolve().then(() => ask(...args)), limit]).finally(() => clearTimeout(timer))
  }
  const unchanged = "Your signer didn't answer within a minute, so nothing was changed. Check your signer, then try again."
  const c = signer.crypto, crypto = c && { ...c }
  for (const f of ["encrypt", "encrypt04"]) if (c?.[f]) crypto[f] = inTime((peer, text) => c[f](peer, text), unchanged)
  for (const f of ["decrypt", "decrypt04"]) if (c?.[f]) crypto[f] = inTime((peer, text) => c[f](peer, text), "your signer didn't answer within a minute")
  return { ...signer, crypto, signEvent: inTime((template, opts) => signer.signEvent(template, opts), unchanged) }
}
/** `ctx` with timedSigner; everything else is read from `ctx` as it is at the time. */
export const timedCtx = ctx => Object.create(ctx, { signer: { value: timedSigner(ctx.signer), enumerable: true } })
