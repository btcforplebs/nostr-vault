// A request to a server that may never answer: given up on after a while, so what waits behind it can go on.

/** `run(signal)`, stopped after `ms` (an error saying `why`) or when `signal` aborts (its AbortError, as before). */
export async function withLimit(ms, run, { signal, why = "No answer in time" } = {}) {
  const c = new AbortController()
  let late = false, timer
  const stop = () => c.abort()
  if (signal?.aborted) stop()
  signal?.addEventListener("abort", stop, { once: true })
  const gaveUp = new Promise((_, no) => { timer = setTimeout(() => { late = true; no(new Error(why)); stop() }, ms) })
  const work = Promise.resolve().then(() => run(c.signal))
  work.catch(() => {}) // stopped for being late: its own error is nobody's
  try { return await Promise.race([work, gaveUp]) } catch (e) { throw late ? new Error(why) : e }
  finally { clearTimeout(timer); signal?.removeEventListener("abort", stop) }
}
