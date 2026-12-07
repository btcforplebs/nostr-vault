// One read for the public post page that doesn't wait on the slowest relay. pool.querySync waited for every relay's
// EOSE or the full timeout, and a relay that never answers (damus refuses this server's address) held each of the
// page's two rounds of reads for the whole 3.5 s: a cold link took 7.2 s before a byte was sent.
// Here each relay is asked on its own, and the read ends at the first of:
// - `first(event)` is true for an event (the post itself: one copy is enough);
// - every relay has sent its EOSE;
// - more than half have, plus `graceMs` for the rest to catch up;
// - `maxWait`.
// A relay that has sent the filter's `limit` (at most MAX_PER_RELAY) has answered: anything more from it is dropped.
// `subscribe(url, filter, { onevent, oneose, onclose })` -> { close() } is the pool's, injectable for tests.

export const GRACE_MS = 250
/** The most events one relay may hand a read when the filter sets no limit (or a bigger one). */
export const MAX_PER_RELAY = 500

export function relayRead(subscribe, relays, filter, { maxWait = 3500, first = null, graceMs = GRACE_MS } = {}) {
  const urls = [...new Set(relays)]
  const cap = Math.min(Number.isInteger(filter?.limit) && filter.limit > 0 ? filter.limit : MAX_PER_RELAY, MAX_PER_RELAY)
  return new Promise(resolve => {
    const events = [], subs = []
    let done = false, answered = 0, grace = null
    const finish = () => {
      if (done) return
      done = true
      clearTimeout(timer); clearTimeout(grace)
      for (const s of subs) { try { s.close() } catch {} }
      resolve(events)
    }
    const timer = setTimeout(finish, maxWait)
    const answer = () => {
      if (done) return
      answered++
      if (answered >= urls.length) return finish()
      if (answered * 2 > urls.length && !grace) grace = setTimeout(finish, graceMs)
    }
    if (!urls.length) return finish()
    for (const url of urls) {
      let ended = false, got = 0
      const end = () => { if (!ended) { ended = true; answer() } }
      try {
        subs.push(subscribe(url, filter, {
          onevent: ev => {
            if (done || got >= cap) return
            got++
            events.push(ev)
            if (first?.(ev)) return finish()
            if (got >= cap) end()
          },
          oneose: end,
          onclose: end, // a relay that refuses or drops counts as answered with nothing
        }))
      } catch { end() }
    }
  })
}
