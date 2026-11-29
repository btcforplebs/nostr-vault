// The native app a visitor can install instead of using the web app, picked from the browser's user agent:
// iPhone and iPad get the App Store, with the TestFlight beta as a small link under it; Android gets Zapstore, with
// a small "Download APK" link under it that fetches the newest Android APK straight from GitHub (latestApk below).
// navigator.maxTouchPoints tells an iPad (its Safari says "Macintosh") from a Mac. Anything else (a computer, the
// site's phone frame on one) gets no button: it gets one quiet line naming every app instead (APP_LINKS).
export const APP_STORE = "https://apps.apple.com/us/app/nostr-vault/id6759681282"
export const TESTFLIGHT = "https://testflight.apple.com/join/kN3zE1H1"
export const ZAPSTORE = "https://zapstore.dev/apps/com.nostrvault.app"
export const RELEASES = "https://github.com/btcforplebs/nostr-vault/releases"

const APPLE_LINE = "Free on the App Store."
const BETA = { label: "Try the beta on TestFlight", url: TESTFLIGHT }
// The link's href is the releases page, so it still goes somewhere useful without JS or when GitHub's API says no;
// a tap asks the API for the newest Android release instead (findLatestApk).
const APK = { label: "Download APK", url: RELEASES }

// Why not /releases/latest/download/<name>: the Linux release is flagged Latest too (v3.3.1-linux was, beside
// v3.3.1-b131), and Android asset names carry the build (NostrVault-b131-v3.3.1.apk), so no fixed URL exists.
// An Android release is tagged vX.Y.Z-bN; the Linux one (vX.Y.Z-linux, -linux-beta.N, bare vX.Y.Z) ships Alpine
// .apk packages (nostr-vault-3.3.1_p7533-r0.x86_64.apk), so both the tag and the file name must match exactly.
// The 64-bit APK is the one to offer; the -32bit one is for old phones and stays on the release page.
export const RELEASES_API = "https://api.github.com/repos/btcforplebs/nostr-vault/releases?per_page=100"
const ANDROID_TAG = /^v\d+\.\d+\.\d+-b(\d+)$/
const ANDROID_APK = /^NostrVault-b\d+-v\d+\.\d+\.\d+\.apk$/

/** The newest published Android release's 64-bit APK URL from GitHub's releases list, by build number; null if none. */
export function latestApk(releases) {
  let best = null
  for (const r of Array.isArray(releases) ? releases : []) {
    const m = !r?.draft && !r?.prerelease && ANDROID_TAG.exec(r?.tag_name ?? "")
    const asset = m && (r.assets ?? []).find(a => ANDROID_APK.test(a?.name ?? ""))
    if (asset?.browser_download_url && (!best || +m[1] > best.build)) best = { build: +m[1], url: asset.browser_download_url }
  }
  return best?.url ?? null
}

/** Asks GitHub for the newest Android APK; null when the API fails (offline, rate limit) or has none. */
export async function findLatestApk(fetchFn = globalThis.fetch) {
  try {
    const res = await fetchFn(RELEASES_API, { headers: { Accept: "application/vnd.github+json" } })
    return res.ok ? latestApk(await res.json()) : null
  } catch { return null }
}

/** The Download APK tap: go straight to the newest APK, or to the releases page when the lookup fails. */
export async function openLatestApk(e, go = url => globalThis.location.assign(url), find = findLatestApk) {
  e?.preventDefault?.()
  go((await find()) ?? RELEASES)
}

/** { label, url, line, beta? } for this device's download, or null when it has none (a computer). */
export function appDownload(ua = globalThis.navigator?.userAgent ?? "", touch = globalThis.navigator?.maxTouchPoints ?? 0) {
  if (/iPhone|iPod/.test(ua)) return { label: "Get the app for iPhone", url: APP_STORE, line: APPLE_LINE, beta: BETA }
  if (/iPad/.test(ua) || (/Macintosh/.test(ua) && touch > 1)) return { label: "Get the app for iPad", url: APP_STORE, line: APPLE_LINE, beta: BETA }
  if (/Android/.test(ua)) return { label: "Get the app for Android", url: ZAPSTORE, line: "Free on Zapstore, the app store for Nostr.", apk: APK }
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
