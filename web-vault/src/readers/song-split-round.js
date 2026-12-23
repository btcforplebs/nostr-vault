// One split zap of a song, person by person (SongZapSplit.jsx; web bug hunt 2026-12-22, #8). Zapping again after some of
// it failed pays only the people still unpaid, the amounts first chosen. A payment whose result isn't known (the wallet
// didn't answer in time, net/wallet.js WalletTimeout) is "unclear": it may have gone through, so that person is paid
// again only when the user says so, each time. Kept by account and song while the page is open, so closing the sheet, or
// Now Playing moving on, doesn't forget who was paid.
import { zapMayStillPay } from "../components/ZapButton.jsx"

const rounds = new Map() // key -> { busy, parts: [{ pubkey, sats, percent, state: "unpaid" | "paying" | "unclear" | "paid" }] }
const listeners = new Set()
export const onRounds = f => { listeners.add(f); return () => listeners.delete(f) }
const changed = () => { for (const f of listeners) f() }

export const roundKey = (me, address) => `${me}|${address}`
export const roundOf = key => rounds.get(key) ?? null
export const leftIn = round => (round?.parts ?? []).filter(p => p.state !== "paid")
/** Forgets the song's zap, so the next one starts fresh; not while it is being paid. */
export function clearRound(key) { if (rounds.get(key)?.busy || !rounds.delete(key)) return; changed() }

/**
 * Pays what's left of the song's zap, one person after another (the wallet pays one at a time). With nothing left over
 * from an earlier try, starts one from `shares` (zap-splits.js splitShares). `pay(part, { sure })` pays one person, and
 * throws as zapWithFeedback does (`e.settled`: whether a late payment's receipt turned up); `sure`: the user was just
 * asked about paying them again. `ask(part)` -> whether to pay someone who may have been paid already.
 */
export async function payRound(key, shares, { pay, ask }) {
  if (rounds.get(key)?.busy) return
  if (!leftIn(rounds.get(key)).length) rounds.set(key, { parts: shares.filter(s => s.sats > 0).map(s => ({ ...s, state: "unpaid" })) })
  const round = rounds.get(key)
  round.busy = true; changed()
  try {
    for (const part of leftIn(round)) {
      const sure = part.state === "unclear"
      if (sure && !ask(part)) continue
      if (part.state === "paid") continue // its receipt turned up meanwhile
      part.state = "paying"; changed()
      try { await pay(part, { sure }); part.state = "paid" } catch (e) {
        // One that was unclear stays unclear when paying it again fails: the first payment may still have gone through.
        part.state = part.found ? "paid" : sure || zapMayStillPay(e) ? "unclear" : "unpaid"
        e?.settled?.then(found => { if (!found) return; part.found = true; if (part.state !== "paying") part.state = "paid"; changed() })
      }
      changed()
    }
  } finally { round.busy = false; changed() }
}
