// One split zap of a song, person by person (SongZapSplit.jsx; web bug hunt 2026-12-22, #8). Zapping again after some of
// it failed pays only the people still unpaid, the amounts first chosen. A payment whose result isn't known (the wallet
// gave no clear answer, net/wallet.js mayBePaid) is "unclear": it may have gone through, so that person is paid
// again only when the user says so, each time. Kept by account and song, here and in this browser (localStorage), so
// closing the sheet, Now Playing moving on or a reload doesn't forget who was paid. Each payment is written down before
// the wallet is asked: a page that closed meanwhile can't know how it ended, so it comes back as "unclear".
import { zapMayStillPay } from "../components/ZapButton.jsx"
import { WalletChanged } from "../net/wallet.js"

const rounds = new Map() // key -> { busy, kept: it is in localStorage, parts: [{ pubkey, sats, percent, state: "unpaid" | "paying" | "unclear" | "paid" }] }
const listeners = new Set()
export const onRounds = f => { listeners.add(f); return () => listeners.delete(f) }
const changed = () => { for (const f of listeners) f() }

export const roundKey = (me, address) => `${me}|${address}`

// One key per account, ending in its pubkey, so sign-out and Remove account delete it (haven/vault.js accountKeys).
const STORE = "nv-song-split-rounds"
const placeOf = key => { const at = key.indexOf("|"); return { name: `${STORE}:${key.slice(0, at)}`, address: key.slice(at + 1) } }
function songsIn(name) {
  const raw = globalThis.localStorage.getItem(name)
  try { const v = JSON.parse(raw ?? "{}"); return v && typeof v === "object" && !Array.isArray(v) ? v : {} } catch { return {} }
}
const goodPart = p => /^[0-9a-f]{64}$/i.test(p?.pubkey) && Number.isSafeInteger(p.sats) && p.sats > 0 && ["unpaid", "paying", "unclear", "paid"].includes(p.state)
/** The song's saved parts, null when there are none. Throws when this browser can't be read. */
function savedParts(key) {
  const { name, address } = placeOf(key), songs = songsIn(name), parts = Object.hasOwn(songs, address) ? songs[address] : null
  return Array.isArray(parts) && parts.length && parts.every(goodPart) ? parts : null
}
/** Writes the round down, or takes it out once everyone is paid. -> "kept", "failed" (this browser can't save it), or
 *  "gone": it was saved and isn't any more (signed out, or the account removed), and it isn't put back. */
function keep(key, round) {
  const { name, address } = placeOf(key), done = !leftIn(round).length
  try {
    const songs = songsIn(name)
    if (round.kept && !Object.hasOwn(songs, address)) return "gone"
    if (done) delete songs[address]
    else songs[address] = round.parts.map(({ pubkey, sats, state }) => ({ pubkey, sats, state }))
    if (Object.keys(songs).length) globalThis.localStorage.setItem(name, JSON.stringify(songs))
    else globalThis.localStorage.removeItem(name)
    round.kept = !done
    return "kept"
  } catch { return "failed" }
}

/** The song's round: this page's, else the one an earlier page saved. null when there is none. */
export function roundOf(key) {
  const here = rounds.get(key)
  if (here?.busy || (here && !here.kept)) return here
  let saved
  try { saved = savedParts(key) } catch { return here ?? null }
  if (!saved) { rounds.delete(key); return null }
  if (here) return here
  const round = { kept: true, parts: saved.map(p => ({ ...p, state: p.state === "paying" ? "unclear" : p.state })) }
  rounds.set(key, round)
  return round
}
export const leftIn = round => (round?.parts ?? []).filter(p => p.state !== "paid")
/** Forgets the song's zap, so the next one starts fresh; not while it is being paid. */
export function clearRound(key) {
  if (rounds.get(key)?.busy || !rounds.delete(key)) return
  const { name, address } = placeOf(key)
  try {
    const songs = songsIn(name)
    delete songs[address]
    if (Object.keys(songs).length) globalThis.localStorage.setItem(name, JSON.stringify(songs))
    else globalThis.localStorage.removeItem(name)
  } catch {}
  changed()
}

/**
 * Pays what's left of the song's zap, one person after another (the wallet pays one at a time). With nothing left over
 * from an earlier try, starts one from `shares` (zap-splits.js splitShares). `pay(part, { sure })` pays one person, and
 * throws as zapWithFeedback does (`e.settled`: whether a late payment's receipt turned up); `sure`: the user was just
 * asked about paying them again. `ask(part)` -> whether to pay someone who may have been paid already. `askUnsaved()` ->
 * whether to pay though this browser can't write down who was paid; asked once, before the wallet is. A WalletChanged
 * from `pay` ends the round: nobody after that is asked about or paid.
 */
export async function payRound(key, shares, { pay, ask, askUnsaved }) {
  if (rounds.get(key)?.busy) return
  if (!leftIn(roundOf(key)).length) rounds.set(key, { parts: shares.filter(s => s.sats > 0).map(s => ({ ...s, state: "unpaid" })) })
  const round = rounds.get(key)
  let unsavedIsFine = false, begun = false, over = false
  round.busy = true; changed()
  try {
    for (const part of leftIn(round)) {
      const sure = part.state === "unclear"
      if (sure && !ask(part)) continue
      if (part.state === "paid") continue // its receipt turned up meanwhile
      const before = part.state
      part.state = "paying"
      const saved = keep(key, round)
      if (saved === "gone" || (saved === "failed" && !unsavedIsFine && !(unsavedIsFine = askUnsaved()))) { part.state = before; break }
      begun = true; changed()
      try { await pay(part, { sure }); part.state = "paid" } catch (e) {
        over = e instanceof WalletChanged
        // One that was unclear stays unclear when paying it again fails: the first payment may still have gone through.
        part.state = part.found ? "paid" : sure || zapMayStillPay(e) ? "unclear" : "unpaid"
        e?.settled?.then(found => { if (!found) return; part.found = true; if (part.state !== "paying") part.state = "paid"; if (rounds.get(key) === round) keep(key, round); changed() })
      }
      keep(key, round); changed()
      if (over) break
    }
  } finally {
    round.busy = false
    if (!begun && round.parts.every(p => p.state === "unpaid")) rounds.delete(key) // not saved, and a no: nobody was paid
    changed()
  }
}
