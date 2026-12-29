// Messages that arrive while Messages is listening (dms.js watchMessages) open by themselves, in the order they came:
// - a key or an extension: a few at a time, with a pause between for the page to draw and take taps;
// - a bunker: one at a time, the next once it answered. Anyone can send a wrap, and each is two requests on the user's
//   other device, so after 40 straight it slows to 6 a minute, newest first, and keeps on. While slowed, those still to
//   come are counted by "Open more", which opens them at once.
// A broken wrap, which anyone can send too, looks like a signer that says no. So after two refusals in a row, or a request
// the bunker's relay turned down, the signer is asked to open a line of ours. If it does, those wraps are asked about once
// more, as it may have been a moment's trouble: the ones refused again are broken, and the rest go on. If not, or when it
// doesn't answer, it is asked nothing more until it opens something again (Open more, Try again, a later load).
import * as nip44 from "nostr-tools/nip44"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"

/** A bunker opens this many at once, and earns this many more each minute. */
export const LIVE_BUNKER = { straight: 40, perMinute: 6 }
/** Refused this many times in a row, with nothing opened between: is it the signer, or the wraps? */
export const REFUSED_IN_A_ROW = 2
/** No answer sooner than this is a relay turning one request down, or gone; a silent signer takes its whole minute. */
export const QUICK_MS = 5000
const pause = () => new Promise(r => setTimeout(r, 0))
const wait = (f, ms) => { const t = setTimeout(f, ms); t?.unref?.(); return () => clearTimeout(t) }

/** Does the signer open what it surely can: a word sealed here, to this account, by a throwaway key? */
async function stillOpens({ crypto, me }) {
  const sk = generateSecretKey(), word = "still there?"
  return crypto.decrypt(getPublicKey(sk), nip44.encrypt(word, nip44.getConversationKey(sk, me))).then(text => text === word, () => false)
}

/**
 * One for the page, as several screens listen at once. From dms.js: `take` opens messages, `opened` and `waiting` are
 * its lists, `refusals` and `silences` its counts per message, `show({ why, n })` tells the screens (`why`: "" when nothing
 * is wrong any more, "refused" (`n`: how many), "silent" or "account"; left out, what they say stays).
 */
export function liveOpener({ batch, take, opened, waiting, refusals, silences, show }) {
  const queue = new Map() // id -> event, in the order they came
  let how = null, round = 0, busy = null, stopped = false, slow = false, row = [], owed = false
  let left = LIVE_BUNKER.straight, at = null, cancel = null

  const hold = evs => { let n = 0; for (const ev of evs) if (!opened.has(ev.id) && !waiting.has(ev.id)) { waiting.set(ev.id, ev); n++ } return n }
  const prune = () => { for (const id of queue.keys()) if (opened.has(id)) queue.delete(id) }
  const tell = () => { owed = false; const n = [...waiting.keys()].filter(id => refusals.has(id) || silences.has(id)).length; show({ why: n ? "refused" : "", n }) }
  /** Broken: never asked again on its own, and nothing to tell anyone about. Try again asks once more. */
  const settle = evs => { for (const ev of evs) { opened.add(ev.id); waiting.delete(ev.id); refusals.delete(ev.id) } }

  /** What a try says about the signer itself; "" when it may only be the messages. */
  const gone = (r, began) => (r.wrongAccount ? "account" : r.unreachable && Date.now() - began >= QUICK_MS ? "silent" : "")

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
      const began = Date.now()
      const r = await take(evs, crypto, me, { bunker, quiet: true }) // it clears `row` when the signer opened something
      if (round !== mine) return
      const no = evs.filter(ev => refusals.has(ev.id))
      // A key held here never says no: what it can't open is a broken wrap.
      if (method === "local") settle(no)
      else if (no.length) { owed = true; if (r.asked === r.refused) row.push(...no) }
      let why = gone(r, began)
      if (!why && (r.unreachable || row.length >= REFUSED_IN_A_ROW)) {
        const works = await stillOpens(how)
        if (round !== mine) return
        if (!works) why = r.unreachable ? "silent" : "refused"
        else {
          const asked = row, from = Date.now(), twice = () => asked.filter(ev => refusals.get(ev.id) > 1)
          if (asked.length) why = gone(await take(asked, crypto, me, { bunker, quiet: true }), from)
          if (round !== mine) return
          if (why) { row = asked; for (const ev of twice()) opened.delete(ev.id) } // `take` settles at two
          else { settle(twice()); row = []; owed = true }
        }
      }
      if (why) {
        stopped = true
        // It was the signer, so nothing is held against the messages it was asked about: they go first once it is back.
        const again = [...new Set([...row, ...evs])].filter(ev => !opened.has(ev.id)), rest = [...queue.values()]
        queue.clear()
        for (const ev of [...again, ...rest]) { queue.set(ev.id, ev); refusals.delete(ev.id); silences.delete(ev.id) }
        hold(queue.values()); owed = false
        show({ why, n: again.length })
      }
      // One refusal says nothing yet while more are coming.
      else if (owed && (row.length !== 1 || !queue.size)) tell()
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
    stopped: () => stopped,
    /** The signer opened something: it may be asked again. */
    answered() { stopped = false; row = [] },
    go,
    reset() { round++; queue.clear(); cancel?.(); how = busy = cancel = at = null; stopped = slow = owed = false; row = []; left = LIVE_BUNKER.straight },
  }
}
