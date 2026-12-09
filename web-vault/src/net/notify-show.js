// Showing a notification and opening what it is about. Through the app's own service worker (public/sw.js) when it
// has one: registration.showNotification works in every browser that has it, and is the only way Chrome on Android
// shows one (`new Notification` throws there). The worker's notificationclick focuses an open app tab and tells it
// where to go, or opens one. No push: the page decides what to show, while it is open.
// Without a worker (it isn't registered yet, or this browser has none), `new Notification` and its onclick.
import { clean } from "./clean-mode.js"
import { nappletsOn } from "../napplet/flag.js"

export const OPEN_MESSAGE = "nv-open"

// Whether the worker serving this page opens a clicked notification (one from before this build doesn't). Asked once.
let workerClicks = null
/** Asks the active worker once; resolves true when it answers. `wait` ms at most. */
export function askWorker(sw = globalThis.navigator?.serviceWorker, wait = 3000) {
  if (workerClicks) return workerClicks
  if (!sw?.controller) return Promise.resolve(false)
  workerClicks = new Promise(resolve => {
    const done = ok => { sw.removeEventListener("message", on); clearTimeout(t); if (!ok) workerClicks = null; resolve(ok) }
    const on = e => { if (e.data?.type === "nv-notify-ready") done(true) }
    const t = setTimeout(() => done(false), wait)
    sw.addEventListener("message", on)
    sw.controller.postMessage("nv-notify-ping")
  })
  return workerClicks
}

// A Vault line's notification (notify-watch.js lineNotice) is tagged "nv:<line id>": a reply's, mention's or quote's own
// event id, a zap's with words, or the folded "like:" / "repost:" / "zap:" line of the note it is about. A click lands
// on that line in Vault › Vault, as the phones do (Apple #3215, Android #3332): the note is one more tap away. DMs,
// groups, follows ("follow-<day>") and the summaries keep their own routes.
const LINE_ID = /^(?:(?:like|repost|zap):)?[0-9a-f]{64}$/
const LINE_HASH = /^#\/?vault\/activity\?(.+)$/
const isRoute = h => typeof h === "string" && h.startsWith("#/")
/** How long the Vault list looks for the line before the click goes where it went before (the phones' ~4 s). */
export const LINE_WAIT_MS = 4000

/** Where a click on `n` lands: "#/vault/activity?line=<id>&then=<n.href>" for a Vault line's notice, else `n.href`. */
export function lineLanding(n) {
  const id = typeof n?.tag === "string" && n.tag.startsWith("nv:") ? n.tag.slice(3) : ""
  if (!LINE_ID.test(id)) return n?.href
  const q = new URLSearchParams({ line: id })
  if (isRoute(n.href) && !LINE_HASH.test(n.href)) q.set("then", n.href)
  return `#/vault/activity?${q}`
}

/** The line a landing address asks for: { line, then } (`then`: the route when the list has no such line, or ""),
 *  else null. */
export function lineFocus(hash = "") {
  const q = LINE_HASH.exec(hash)?.[1]
  if (!q) return null
  const p = new URLSearchParams(q), line = p.get("line") ?? "", then = p.get("then") ?? ""
  if (!LINE_ID.test(line)) return null
  return { line, then: isRoute(then) && !LINE_HASH.test(then) ? then : "" }
}

// The desktop layout draws the Vault list in the Reader napplet, which doesn't land on a line: a click there goes
// where it did before.
const landing = n => (nappletsOn() ? n.href : lineLanding(n))
const routeNow = href => (nappletsOn() && lineFocus(href)?.then) || href

/**
 * Shows `n` ({ title, body, tag, href }). `sw` (navigator.serviceWorker) and `N` (Notification) are for tests.
 * -> "worker" | "page" | "none"
 */
export async function showNotice(n, { sw = globalThis.navigator?.serviceWorker, N = globalThis.Notification, icon = "./icon-192.png" } = {}) {
  n = { ...n, title: clean(n.title), body: clean(n.body) } // clean mode: what the notification shows, nothing else
  const href = landing(n)
  const opts = { body: n.body, tag: n.tag, icon, data: { href } }
  // The worker when it opens clicks, or when the page can't show one itself (Chrome on Android).
  const viaWorker = sw?.controller && (typeof N !== "function" || await askWorker(sw))
  const reg = viaWorker ? await sw.getRegistration?.().catch(() => null) : null
  if (reg?.showNotification) {
    try { await reg.showNotification(n.title, opts); return "worker" } catch {}
  }
  if (typeof N !== "function") return "none"
  try {
    const note = new N(n.title, opts)
    if (!note) return "none"
    note.onclick = () => { try { globalThis.focus?.() } catch {} openHref(routeNow(href)); note.close?.() }
    return "page"
  } catch {
    // Chrome on Android: only a worker can show one. An older worker can't open the click, but it can show it.
    const r = sw?.controller && !reg ? await sw.getRegistration?.().catch(() => null) : null
    if (r?.showNotification) { try { await r.showNotification(n.title, opts); return "worker" } catch {} }
    return "none"
  }
}

/** Goes to `href` (a "#/…" route) in this page. */
export const openHref = href => { if (typeof href === "string" && href.startsWith("#/")) globalThis.location.hash = href }

/** Listens for the worker's "open this" after a notification click. -> stop */
export function listenNoticeClicks(sw = globalThis.navigator?.serviceWorker) {
  if (!sw?.addEventListener) return () => {}
  const on = e => { if (e.data?.type === OPEN_MESSAGE) openHref(routeNow(e.data.href)) }
  sw.addEventListener("message", on)
  return () => sw.removeEventListener("message", on)
}

/** Sign-out closes the notifications this page has showing (the iPhone clears its delivered ones), so a signed-out
 *  account's names and messages don't stay in the system tray. */
export async function closeShownNotices(sw = globalThis.navigator?.serviceWorker) {
  try {
    const reg = await sw?.getRegistration?.()
    for (const n of (await reg?.getNotifications?.()) ?? []) n.close()
  } catch {}
}
