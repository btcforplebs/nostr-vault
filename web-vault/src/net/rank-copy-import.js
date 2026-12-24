// Adding your ranking by hand: the checks on a file the user picked (a desktop Vault's `wot_rank_<account>.json`)
// before this browser keeps it (net/rank-copy-store.js keepRankCopy). On nostrvault.app no route brings the ranking to
// the page: the browser has no mesh, and the engine never hands it out over the web. A box gives its own page its own
// ranking (box/box-rank.js), and a file is the fallback there. Plan: NV_WEB_RANK_DELIVERY_PLAN_2026_12_23.
//
// The file has no proof of which Vault made it, so a false one can only be caught by what the page knows itself:
//  1. its size, before it is read;
//  2. the engine's own checks (trust-rank-copy.js parse): your account, the version, every row;
//  3. its date: not ahead of now;
//  4. ring 1 is who you follow, and ring 2 is people your follows follow, by the lists kept here. Whoever they name
//     without a follow behind them is left out. That cut, not a refusal, is what keeps strangers out of these rings: an
//     honest file differs a lot (new follows, changed lists, lists the relays didn't have), so one is refused only when
//     almost nothing matches.
// Rings 3 to 5 can't be checked here. Then the cut a phone's copy has (haven-go trustrank.Handoff): a Mac's own file holds everyone, and
// Messages must not let in more people here than on a phone.
//
// Pure: checkRankText(text, known) -> { data } (what to keep) or { error } (why not, in plain words).
import { parse } from "./trust-rank-copy.js"

/** The biggest file read: the engine's most rows for a device (500,000, about 38 MB) with room for the globe. */
export const MAX_FILE_BYTES = 40 * 1024 * 1024
/** trustrank.HandoffFloor: past ring 1, people who show under it stay out. */
export const HANDOFF_FLOOR = 45
/** How far ahead of this device's clock a ranking may be dated, in seconds. */
export const MAX_AHEAD_S = 5 * 60
/** The least of a ring that must match, and never nobody. For ring 2 it shrinks with the square of the share of your
 *  follows' lists that is here: the longest lists hold most of the ring, and they are as likely to be the missing ones
 *  (files from the real engine, half the lists here: as little as 8% of ring 2 matched). */
const MIN_MATCH = 0.05

export const RANK_ERRORS = {
  tooBig: "That file is too big to be a ranking.",
  unreadable: "That file couldn't be read. Try choosing it again.",
  notRanking: "That isn't a ranking file.",
  account: "That ranking is for another account.",
  version: "That ranking was made by a version of Nostr Vault this page can't read.",
  damaged: "That ranking is damaged, so it wasn't added.",
  future: "That ranking is dated in the future. Check this device's date and time, then try again.",
  loading: "Your follow list hasn't loaded yet, so the file can't be checked. Try again in a moment.",
  noFollows: "You don't follow anyone yet, so there's nothing to check the ranking against.",
  follows: "That ranking doesn't match who you follow, so it wasn't added. It may be old, or not from your Vault.",
  noLists: "None of your follows' lists are here yet, so the ranking can't be checked. Choose Rebuild your web, then try again.",
  circle: "That ranking doesn't match who your follows follow, so it wasn't added. It may be old, or not from your Vault.",
}
const refuse = why => ({ error: RANK_ERRORS[why], why })
const enough = (matched, of) => matched >= Math.max(1, of * MIN_MATCH)

/** `account`: hex. `follows`: who you follow. `lists`: Map(follow -> their kind 3 or FollowList), as wot.js followLists
 *  hands out. `now`: unix seconds. */
export function checkRankText(text, { account, follows = [], loaded = true, lists = new Map(), now = Math.floor(Date.now() / 1000) }) {
  const me = String(account ?? "").toLowerCase()
  let raw
  try { raw = JSON.parse(text) } catch { return refuse("notRanking") }
  if (!raw || typeof raw !== "object" || typeof raw.account !== "string" || !Array.isArray(raw.people)) return refuse("notRanking")
  if (raw.account !== me) return refuse("account")
  if (raw.version !== 2) return refuse("version")
  const copy = parse(raw, me)
  if (!copy) return refuse("damaged")
  if (copy.builtAt > now + MAX_AHEAD_S) return refuse("future")

  if (!loaded) return refuse("loading")
  const mine = new Set(follows.filter(pk => pk !== me))
  if (!mine.size) return refuse("noFollows")
  // Against the smaller side, so following or unfollowing many people since the ranking was made is no reason to refuse.
  const rows = raw.people, globe = raw.globe ?? []
  const ones = new Set(rows.filter(r => r[2] === 1).map(r => r[0]))
  const shared = [...ones].filter(pk => mine.has(pk)).length
  if (!enough(shared, Math.min(ones.size, mine.size))) return refuse("follows")

  const held = [...mine].filter(pk => lists.has(pk))
  const share = held.length / mine.size
  const near = new Set(mine)
  for (const pk of held) { const l = lists.get(pk); for (const p of l.ps ?? l.tags.map(t => t[1])) near.add(p) }
  const twos = new Set([...rows, ...globe].filter(r => r[2] === 2).map(r => r[0]))
  const known = [...twos].filter(pk => near.has(pk)).length
  const far = copy.haze.size > 0 || [...rows, ...globe].some(r => r[2] > 2)
  // Far rings hang off ring 2, so a file with some and no ring 2 isn't the engine's.
  if (far || twos.size) {
    if (!held.length) return refuse("noLists")
    if (!enough(known, twos.size * share ** 2)) return refuse("circle")
  }

  const inPlace = ([pk, , hop]) => (hop === 1 ? mine.has(pk) : hop === 2 ? near.has(pk) : true)
  return { data: {
    account: me, builtAt: copy.builtAt, version: 2, maxHop: copy.maxHop, viewBar: copy.viewBar,
    floor: Math.max(copy.floor, HANDOFF_FLOOR),
    people: rows.filter(r => inPlace(r) && (r[2] === 1 || r[1] >= HANDOFF_FLOOR)),
    globe: globe.filter(inPlace),
    ...(copy.haze.size ? { haze: raw.haze } : {}),
  } }
}

/** A picked File, checked. `known` is checkRankText's, or a function that gets it once the file itself is read. */
export async function checkRankFile(file, known) {
  if (!(file?.size <= MAX_FILE_BYTES)) return refuse("tooBig")
  let text
  try { text = await file.text() } catch { return refuse("unreadable") }
  return checkRankText(text, typeof known === "function" ? await known() : known)
}
