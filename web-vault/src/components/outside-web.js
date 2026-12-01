// The profile page's own gate on who it draws (Logen 2026-11-27, RESEARCH/NV_WEB_PROFILE_OUTSIDE_WEB_AUDIT.md 1-3, 6):
// a profile shows its owner in full, and anyone else it brings in (a reposted or quoted note's author, "reply to
// @name", a bio's nostr:npub) only when they are inside your web (useWebTrust). Someone outside is a short line with
// nothing fetched for them: no name, no picture, no note text. The value is `outside(pubkey) -> boolean`; with no
// provider (the feeds, threads, the Vault) nothing changes.
import { createContext } from "preact"
import { useContext } from "preact/hooks"

export const OutsideWeb = createContext(null)

/** `outside(pubkey)` from the nearest profile page, or null when the view isn't gated this way. The node tests call
 *  NoteCard, NoteBody and QuotedNote as plain functions, with no render around them and so no context: that is null too. */
export const useOutside = () => { try { return useContext(OutsideWeb) } catch { return null } }

/** The profile's gate: outside unless useWebTrust's `inside` lets them in. `owner`: always shown. */
export const profileOutside = (inside, owner) => pk => !!pk && !inside(pk, [owner])

/** The words on a card whose author is outside your web, so the page says something was there. */
export const OUTSIDE_TEXT = {
  repost: "Reposted a note by someone outside your web",
  quote: "Quote from someone outside your web",
  reply: "someone outside your web",
}

/**
 * What a profile of someone else draws under its header (audit item 7, Logen 2026-11-28): their notes when they are
 * inside your web; a "outside your web" banner with Show anyway when they are not, until it is tapped; and while the
 * web is still loading (fail closed) a short "Checking" line rather than notes that might then go.
 * -> "tabs" | "banner" | "checking" | "none" (blocked: the blocked banner speaks instead).
 */
export const profileVeil = ({ blocked = false, inside = false, ready = true, shown = false } = {}) =>
  blocked ? "none" : inside || shown ? "tabs" : ready ? "banner" : "checking"

/** What a tap on a profile's Followers count says (Logen 2026-12-01, the same words on Apple and Android). */
export const FOLLOWERS_NOTE = "Only people in your web of trust are counted, so bots and spam are left out."

/**
 * A profile's Followers count as "N in your web · M total" (Logen 2026-12-01): `inWeb` is the in-web count
 * (net/followers.js fetchFollowersInWeb), "+" after it while that is `partial` (the web still loading, or relays still
 * counting); `total` is every follower a relay counts (fetchFollowers), never shown below the in-web count, and left
 * out when no relay counted it. `fmt` writes a number. -> { inWeb: "494+" | "—", total: "1.5k" | "" }
 */
export function followersLabel({ inWeb = null, total = null, partial = false, fmt = String } = {}) {
  const n = Number.isInteger(inWeb) ? inWeb : null
  const m = Number.isInteger(total) ? Math.max(total, n ?? 0) : null
  return { inWeb: n == null ? "—" : fmt(n) + (partial ? "+" : ""), total: m == null ? "" : fmt(m) }
}
