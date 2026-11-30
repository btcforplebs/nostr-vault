// What the Relays page says about each relay (RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3, W-O10): a row's dot and
// line, its sign-in badge, the "N of M relays online" row at the top, and the relay page's log lines. Pure: it reads
// a probe result (relay-probe.js) and the relay's live status (relay-status.js), and decides the words.
import { SLOW_MS } from "./relay-probe.js"

/** The plan's words (§3), the same on every platform. */
export const STATUS_WORDS = {
  online: "Online",
  slow: "Slow",
  down: "Not answering",
  connecting: "Connecting",
  off: "Off",
  signedIn: "Signed in",
  asks: "Asks to sign in",
  refused: "Sign-in refused",
  notAsked: "Not asked",
  count: (n, m) => `${n} of ${m} relays online`,
  status: "Status",
  signIn: "Sign-in",
  jobs: "Jobs",
  log: "Log",
  copy: "Copy log",
  copied: "Copied",
  check: "Check now",
  speed: "Speed from this device",
  since: t => `Connected since ${t}`,
  lastError: "Last error",
  signInFooter: "Some relays, often paid ones, ask you to prove who you are before they let you read or post.",
  logFooter: "Kept on this device for this visit only. Never sent anywhere.",
  noLog: "Nothing yet.",
  settings: "Relay settings",
  remove: "Remove relay",
}

/** "14:02" in the device's time. */
export const clock = (ms, locale) => new Date(ms).toLocaleTimeString(locale, { hour: "2-digit", minute: "2-digit", hour12: false })

/**
 * One relay's row. `on`: it has a job here (its switch is on); `probe`: relay-probe.js's { ms } | { why } | { why,
 * skipped } or undefined while probing; `live`: relay-status.js's entry. A live connection says more than a probe made
 * when the page opened, so an open socket counts as online whatever the probe said.
 * -> { tone: "ok" | "slow" | "down" | "probing" | "off" | "skipped", text, online: true | false | null (not known),
 *      badge: "Signed in" | null }
 */
export function rowStatus({ on = true, probe, live } = {}) {
  const signIn = live?.signIn ?? "none"
  const badge = signIn === "signed-in" ? STATUS_WORDS.signedIn : null
  if (!on) return { tone: "off", text: STATUS_WORDS.off, online: null, badge }
  if (probe?.skipped) return { tone: "skipped", text: probe.why, online: null, badge: null }
  const liveOnline = live?.state === "online"
  if (liveOnline || probe?.ms != null) {
    const ms = probe?.ms ?? live?.speedMs ?? null
    if (signIn === "refused") return { tone: "down", text: STATUS_WORDS.refused, online: true, badge }
    if (signIn === "asked" || signIn === "declined") return { tone: "slow", text: STATUS_WORDS.asks, online: true, badge }
    if (ms != null && ms > SLOW_MS) return { tone: "slow", text: `${STATUS_WORDS.slow} · ${ms} ms`, online: true, badge }
    return { tone: "ok", text: ms != null ? `${STATUS_WORDS.online} · ${ms} ms` : STATUS_WORDS.online, online: true, badge }
  }
  if (probe?.why) {
    return { tone: "down", text: probe.why === "not answering" ? STATUS_WORDS.down : `${STATUS_WORDS.down} · ${probe.why}`, online: false, badge }
  }
  if (live?.state === "connecting") return { tone: "probing", text: STATUS_WORDS.connecting, online: null, badge }
  return { tone: "probing", text: "…", online: null, badge }
}

/**
 * The top row: how many of the switched-on relays are online. Relays the app never dials (Never Connect, gone) and
 * switched-off ones don't count. The dot stays grey while any relay is still being checked.
 * -> { n, m, text, tone: "ok" | "slow" | "down" | "probing" } or null when no relay counts.
 */
export function onlineSummary(statuses) {
  const counted = statuses.filter(s => s.tone !== "off" && s.tone !== "skipped")
  if (!counted.length) return null
  const n = counted.filter(s => s.online === true).length, m = counted.length
  const pending = counted.some(s => s.online === null)
  const tone = pending ? "probing" : n === m ? "ok" : n > 0 ? "slow" : "down"
  return { n, m, text: STATUS_WORDS.count(n, m), tone }
}

/** The relay page's Sign-in line for a relay-status.js signIn: the feed and post sockets' sign-ins (relay-auth.js, W-O9)
 *  and the DM inbox's (dm-read-auth.js). "asked" and "declined" read as Asks to sign in; the page adds its
 *  Sign in now button when canSignInNow(url) says so. */
export function signInLine(live) {
  const s = live?.signIn ?? "none"
  if (s === "signed-in") return { tone: "ok", text: STATUS_WORDS.signedIn }
  if (s === "refused") return { tone: "down", text: live?.lastError ? `${STATUS_WORDS.refused}: ${live.lastError}` : STATUS_WORDS.refused }
  if (s === "asked" || s === "declined") return { tone: "slow", text: STATUS_WORDS.asks }
  return { tone: "probing", text: STATUS_WORDS.notAsked }
}

/** The relay page's log, newest first: "14:02 Connected", a repeated line counted ("(×3)"). */
export const logLines = (log = [], fmt = clock) =>
  [...log].reverse().map(l => `${fmt(l.at)} ${l.text}${l.n > 1 ? ` (×${l.n})` : ""}`)

/** What Copy log puts on the clipboard: the relay, then its log, newest first. */
export const logText = (url, log, fmt = clock) => [url, ...logLines(log, fmt)].join("\n")

/** The relay page's address: "#/settings/relays/<url>". */
export const relayPageHash = url => `#/settings/relays/${encodeURIComponent(url)}`
/** The relay a "#/settings/relays/<url>" address opens, or "". */
export function relayFromHash(hash) {
  const m = /^#\/settings\/relays\/([^?]+)/.exec(hash ?? "")
  if (!m) return ""
  try { return decodeURIComponent(m[1]) } catch { return "" }
}
