// When a remote signer doesn't answer something you did (a post, a like, a follow), it is asked again for a few minutes
// instead of failing at the first deadline: a phone signer that is asleep sees a request only once it wakes. The
// iPhone's rules and numbers (Models/SignerRetry.swift; Android SignerRetry.kt).
//
// One answer only: every try asks for the same event, and the first signed answer, from any try, is the one handed
// back. After that, after a no, or after Cancel, every other answer is dropped, so an event is never handed out twice.

export const PLAN = {
  windowMs: 300_000, // how long to keep trying, from the first request
  tryMs: 30_000, // what one try gets before the next is planned; its answer still counts after that
  holdMs: 90_000, // how long a try counts as in front of the signer (the apps' bridge gives up on one then)
  backoffMs: [5_000, 10_000, 20_000, 40_000, 60_000], // the wait before each new try; the last repeats
  maxWaiting: 2, // at most this many tries in front of the signer at once
}

/** Kinds you sign by doing something, as on the iPhone (NIP46Service+Bridge.swift userActionKinds; 13 seals a private
 *  message). The rest is signed on the app's own account or with its own short life (logins, uploads, lists): one try. */
const USER_KINDS = new Set([0, 1, 3, 5, 6, 7, 9, 13, 16, 20, 21, 22, 1111, 1311, 1984, 9734, 10015, 30023, 34236])
/** Whether a request may be repeated: something you did, dated already. A signer dates an undated one itself, so asked
 *  twice it would sign two different events. */
export const mayAskAgain = t => USER_KINDS.has(t?.kind) && Number.isInteger(t.created_at)

const running = new Set()
const listeners = new Set()
const tell = () => { for (const cb of listeners) cb() }
/** Told when `stillTrying()` may have changed. -> off() */
export const onSignerRetries = cb => { listeners.add(cb); return () => listeners.delete(cb) }
/** A request got no answer yet and is being asked again. */
export const stillTrying = () => [...running].some(r => r.retrying)
let cancels = 0
/** Cancel: stop asking. Whatever the signer answers from now on is dropped, and nothing is sent. What was waiting its
 *  turn, or still getting ready to ask, ends too (`cancelMark`): Cancel means nothing more goes out by itself. */
export const cancelSignerRetries = () => { cancels++; for (const r of [...running]) r.cancel() }
/** Taken when something starts; `cancelledSince(mark)` says whether Cancel was tapped after that. */
export const cancelMark = () => cancels
export const cancelledSince = mark => cancels !== mark
/** You came back to the page, or the network did: ask now instead of waiting. */
export const nudgeSignerRetries = () => { for (const r of [...running]) r.nudge() }

let watching = false
function watchReturn() {
  if (watching || typeof document === "undefined" || !document.addEventListener) return
  watching = true
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") nudgeSignerRetries() })
  globalThis.addEventListener?.("online", nudgeSignerRetries)
}

// Our own sentences, the iPhone's; `fixed`: safe to show as they are (dms.js sendFailure).
export const stopped = () => Object.assign(new Error("You stopped waiting for your signer, so nothing was sent."), { cancelled: true, fixed: true })
const noAnswerIn = ms => Object.assign(new Error(`Your signer didn't answer in ${Math.round(ms / 60_000)} minutes, so nothing was sent. Check that your signer is on and reachable, then try again.`), { unreachable: true })

/**
 * Asks with `attempt()` until one try is answered, the signer says no, the window ends or it is cancelled. An error
 * marked `unreachable` means no answer; any other, from any try, is the signer's no and ends it at once. `signals`:
 * AbortSignals that cancel it.
 */
export function askAgain(attempt, { plan = PLAN, signals = [] } = {}) {
  return new Promise((resolve, reject) => {
    const started = Date.now(), left = () => plan.windowMs - (Date.now() - started)
    const holds = new Set()
    let tries = 0, waiting = 0, done = false, timer, nudged = false
    let step = "asked" // "asked" | "pausing" (between tries) | "full" (maxWaiting tries in front of the signer)
    const run = { retrying: false, cancel: () => end(reject, stopped()), nudge: () => { nudged = true; if (step === "pausing") again() } }
    const later = (f, ms) => { clearTimeout(timer); timer = setTimeout(f, Math.max(0, ms)) }

    function end(settle, value) {
      if (done) return
      done = true
      clearTimeout(timer)
      for (const h of holds) clearTimeout(h)
      for (const s of signals) s.removeEventListener("abort", run.cancel)
      running.delete(run)
      tell()
      settle(value)
    }
    function ask() {
      const mine = ++tries
      step = "asked"; nudged = false; waiting++
      let held = true
      const free = () => { clearTimeout(hold); holds.delete(hold); if (held) { held = false; waiting--; if (step === "full") again() } }
      const hold = setTimeout(free, plan.holdMs)
      holds.add(hold)
      later(noAnswer, Math.min(plan.tryMs, left()))
      Promise.resolve().then(() => { if (!done) return attempt() }).then(
        signed => end(resolve, signed),
        e => {
          if (!e?.unreachable) return end(reject, e)
          if (!done) { if (mine === tries && step === "asked") noAnswer(); free() }
        })
    }
    function noAnswer() {
      if (done) return
      step = "pausing"
      if (!run.retrying) { run.retrying = true; tell() }
      later(again, nudged ? 0 : Math.min(plan.backoffMs[Math.min(tries, plan.backoffMs.length) - 1], left()))
    }
    function again() {
      if (done) return
      if (left() <= Math.min(1000, plan.windowMs / 10)) return end(reject, noAnswerIn(plan.windowMs))
      if (waiting < plan.maxWaiting) return ask()
      step = "full"
      later(again, left())
    }

    if (signals.some(s => s.aborted)) return reject(stopped())
    for (const s of signals) s.addEventListener("abort", run.cancel)
    running.add(run)
    watchReturn()
    ask()
  })
}

/**
 * `signer` for one thing you did, from its start: once Cancel is tapped (or `signal` aborts) it asks for nothing more
 * and hands nothing back, however far that thing had got. Taken before the first wait, not just before signing.
 */
export function untilCancelled(signer, { signal } = {}) {
  if (!signer?.signEvent) return signer
  const mark = cancelMark()
  const check = () => { if (signal?.aborted || cancelledSince(mark)) throw stopped() }
  const checked = ask => async (...args) => { check(); const got = await ask(...args); check(); return got }
  const c = signer.crypto, crypto = c && { ...c }
  for (const f of ["encrypt", "encrypt04"]) if (c?.[f]) crypto[f] = checked((peer, text) => c[f](peer, text))
  return { ...signer, ...(c ? { crypto } : {}), signEvent: checked((template, opts) => signer.signEvent(template, signal ? { ...opts, signal } : opts)) }
}
/** `ctx` with untilCancelled; everything else is read from `ctx` as it is at the time. */
export const untilCancelledCtx = ctx => Object.create(ctx, { signer: { value: untilCancelled(ctx.signer), enumerable: true } })
