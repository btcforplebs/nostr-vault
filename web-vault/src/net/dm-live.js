// Messages that arrive while Messages is listening (dms.js watchMessages) open by themselves, in the order they came:
// - a key or an extension: a few at a time, with a pause between for the page to draw and take taps;
// - a bunker: one at a time, the next once it answered. Anyone can send a wrap, and each is two requests on the user's
//   other device, so after 40 straight it slows to 6 a minute, newest first, and keeps on. While slowed, those still to
//   come are counted by "Open more", which opens them at once.
// A signer that doesn't answer, or refuses two in a row, is asked nothing more until it opens something again (Open more,
// Try again, a later load). One refusal alone doesn't stop it: a broken wrap, which anyone can send, looks the same.

/** A bunker opens this many at once, and earns this many more each minute. */
export const LIVE_BUNKER = { straight: 40, perMinute: 6 }
/** Refused this many times in a row, with nothing opened between: the signer is saying no. */
export const REFUSED_IN_A_ROW = 2
const pause = () => new Promise(r => setTimeout(r, 0))
const wait = (f, ms) => { const t = setTimeout(f, ms); t?.unref?.(); return () => clearTimeout(t) }

/**
 * One for the page, as several screens listen at once. From dms.js: `take` opens messages, `opened` and `waiting` are
 * its lists, `refusals` its count of refused ones, `show({ refused })` tells the screens (`refused`: how many to name).
 */
export function liveOpener({ batch, take, opened, waiting, refusals, show }) {
  const queue = new Map() // id -> event, in the order they came
  let how = null, round = 0, busy = null, stopped = false, slow = false, row = 0
  let left = LIVE_BUNKER.straight, at = null, cancel = null

  const hold = evs => { let n = 0; for (const ev of evs) if (!opened.has(ev.id) && !waiting.has(ev.id)) { waiting.set(ev.id, ev); n++ } return n }
  const prune = () => { for (const id of queue.keys()) if (opened.has(id)) queue.delete(id) }

  /** How long until the bunker may be asked again: 0 is now, and counts as asked. */
  const turn = () => {
    const t = how.clock(), each = 60_000 / LIVE_BUNKER.perMinute
    left = Math.min(LIVE_BUNKER.straight, left + Math.max(0, t - (at ?? t)) / each)
    at = t
    if (left < 1) return Math.ceil((1 - left) * each)
    left--
    return 0
  }

  async function run() {
    const mine = round
    for (prune(); queue.size && !stopped; prune()) {
      const { crypto, me, method } = how, bunker = method === "nip46"
      const ms = bunker ? turn() : 0
      if (ms) {
        slow = true
        if (hold(queue.values())) show()
        cancel = how.later(() => { cancel = null; go() }, ms)
        return
      }
      const evs = bunker ? [slow ? [...queue.values()].at(-1) : queue.values().next().value] : [...queue.values()].slice(0, batch)
      for (const ev of evs) queue.delete(ev.id)
      const r = await take(evs, crypto, me)
      if (round !== mine) return
      row = r.asked > r.refused ? 0 : row + r.refused
      // A key held here never says no: what it can't open is a broken wrap.
      if (r.unreachable || (row >= REFUSED_IN_A_ROW && method !== "local")) stopped = true
      const held = stopped ? hold(queue.values()) : 0
      if (held || r.refused) show({ refused: r.refused && !r.unreachable ? refusals.size : 0 })
      if (!bunker && queue.size) await pause()
      if (round !== mine) return
    }
    if (!queue.size) slow = false
  }
  function go() {
    if (busy) return busy
    prune()
    if (stopped || cancel || !queue.size) return Promise.resolve()
    const mine = busy = run().finally(() => { if (busy === mine) { busy = null; if (!cancel && queue.size && !stopped) go() } })
    return mine
  }

  return {
    /** A message came. `now`: { me, method, crypto, clock, later }. Resolves once it is open, or waits. */
    add(ev, now) {
      if (opened.has(ev.id) || queue.has(ev.id) || waiting.has(ev.id)) return Promise.resolve()
      how = { later: wait, ...now }
      // Refused before: asked again only from the buttons.
      if (refusals.has(ev.id)) { hold([ev]); show(); return Promise.resolve() }
      queue.set(ev.id, ev)
      if (stopped || cancel) { hold([ev]); show(); return Promise.resolve() }
      return go()
    },
    /** The signer opened something: it may be asked again. */
    stopped: () => stopped,
    answered() { stopped = false; row = 0 },
    go,
    reset() { round++; queue.clear(); cancel?.(); how = busy = cancel = at = null; stopped = slow = false; row = 0; left = LIVE_BUNKER.straight },
  }
}
