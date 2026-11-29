// The native app a visitor can install instead of using the web app, picked from the browser's user agent:
// iPhone and iPad get the App Store, with the TestFlight beta as a small link under it; Android gets Zapstore.
// navigator.maxTouchPoints tells an iPad (its Safari says "Macintosh") from a Mac. Anything else (a computer, the
// site's phone frame on one) gets no button: it gets one quiet line naming every app instead (APP_LINKS).
export const APP_STORE = "https://apps.apple.com/us/app/nostr-vault/id6759681282"
export const TESTFLIGHT = "https://testflight.apple.com/join/kN3zE1H1"
export const ZAPSTORE = "https://zapstore.dev/apps/com.nostrvault.app"
export const RELEASES = "https://github.com/btcforplebs/nostr-vault/releases"

const APPLE_LINE = "Free on the App Store."
const BETA = { label: "Try the beta on TestFlight", url: TESTFLIGHT }

/** { label, url, line, beta? } for this device's download, or null when it has none (a computer). */
export function appDownload(ua = globalThis.navigator?.userAgent ?? "", touch = globalThis.navigator?.maxTouchPoints ?? 0) {
  if (/iPhone|iPod/.test(ua)) return { label: "Get the app for iPhone", url: APP_STORE, line: APPLE_LINE, beta: BETA }
  if (/iPad/.test(ua) || (/Macintosh/.test(ua) && touch > 1)) return { label: "Get the app for iPad", url: APP_STORE, line: APPLE_LINE, beta: BETA }
  if (/Android/.test(ua)) return { label: "Get the app for Android", url: ZAPSTORE, line: "Free on Zapstore, the app store for Nostr." }
  return null
}

/** The computer's quiet line, "Also an app: Mac · iPhone & iPad · Android · Linux · TestFlight beta", in that order. */
export const APP_LINKS = [
  { label: "Mac", url: APP_STORE },
  { label: "iPhone & iPad", url: APP_STORE },
  { label: "Android", url: ZAPSTORE },
  { label: "Linux", url: RELEASES },
  { label: "TestFlight beta", url: TESTFLIGHT },
]
