// The welcome screen's Get the app (components/get-app.js): a phone visitor gets the native app for their device,
// iPhone and iPad the App Store with a small TestFlight beta link under it, Android Zapstore; a computer gets no button
// but one quiet line naming every app: Mac · iPhone & iPad · Android · Linux · TestFlight beta.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { APP_LINKS, APP_STORE, RELEASES, RELEASES_API, TESTFLIGHT, ZAPSTORE, appDownload, findLatestApk, latestApk, openLatestApk } from "../src/components/get-app.js"

const UA = {
  iphone: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1",
  ipadOld: "Mozilla/5.0 (iPad; CPU OS 16_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.0 Mobile/15E148 Safari/604.1",
  mac: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
  android: "Mozilla/5.0 (Linux; Android 15; moto g) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36",
  windows: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
}
const src = readFileSync(new URL("../src/screens/WelcomeScreen.jsx", import.meta.url), "utf8")

test("the links are the real ones: App Store id6759681282, the kN3zE1H1 beta, Zapstore, GitHub releases", () => {
  assert.equal(APP_STORE, "https://apps.apple.com/us/app/nostr-vault/id6759681282")
  assert.equal(TESTFLIGHT, "https://testflight.apple.com/join/kN3zE1H1")
  assert.equal(ZAPSTORE, "https://zapstore.dev/apps/com.nostrvault.app")
  assert.equal(RELEASES, "https://github.com/btcforplebs/nostr-vault/releases")
})

test("an iPhone gets the App Store, with the TestFlight beta as a small link under it", () => {
  const a = appDownload(UA.iphone, 5)
  assert.equal(a.url, APP_STORE)
  assert.equal(a.label, "Get the app for iPhone")
  assert.match(a.line, /App Store/)
  assert.deepEqual(a.beta, { label: "Try the beta on TestFlight", url: TESTFLIGHT })
})

test("an iPad gets the App Store and the beta, including iPadOS Safari that says Macintosh", () => {
  for (const a of [appDownload(UA.ipadOld, 5), appDownload(UA.mac, 5)]) {
    assert.equal(a.label, "Get the app for iPad")
    assert.equal(a.url, APP_STORE)
    assert.equal(a.beta.url, TESTFLIGHT)
  }
})

test("an Android phone gets Zapstore, unchanged, with no beta link", () => {
  const a = appDownload(UA.android, 5)
  assert.equal(a.url, ZAPSTORE)
  assert.equal(a.label, "Get the app for Android")
  assert.equal(a.line, "Free on Zapstore, the app store for Nostr.")
  assert.equal(a.beta, undefined)
})

test("a computer gets no button: a Mac (no touch) and Windows", () => {
  assert.equal(appDownload(UA.mac, 0), null)
  assert.equal(appDownload(UA.windows, 0), null)
})

test("the computer's line names every app in order, Linux on GitHub releases", () => {
  assert.equal(APP_LINKS.map(l => l.label).join(" · "), "Mac · iPhone & iPad · Android · Linux · TestFlight beta")
  const url = Object.fromEntries(APP_LINKS.map(l => [l.label, l.url]))
  assert.equal(url.Mac, APP_STORE)
  assert.equal(url["iPhone & iPad"], APP_STORE)
  assert.equal(url.Android, ZAPSTORE)
  assert.equal(url.Linux, RELEASES)
  assert.equal(url["TestFlight beta"], TESTFLIGHT)
})

test("the welcome screen shows the button above the ways in, as a link that opens the download, with the beta under it", () => {
  assert.match(src, /const app = appDownload\(\)/)
  const actions = src.indexOf('class="welcome-actions"')
  const get = src.indexOf('class="welcome-door welcome-get" href={app.url}')
  const beta = src.indexOf('class="welcome-app-beta" href={app.beta.url}')
  const create = src.indexOf(">{CREATE_ACCOUNT}<")
  assert.ok(actions > 0 && get > actions && get < create, "above the two doors")
  assert.ok(beta > get && beta < create, "the beta link sits under the button")
})

test("a computer sees the quiet line only when there is no button, above Create an account", () => {
  const also = src.indexOf('class="welcome-also"')
  assert.ok(also > src.indexOf('class="welcome-actions"') && also < src.indexOf(">{CREATE_ACCOUNT}<"), "above Create an account")
  assert.match(src, /\{!app && \(\s*<p class="welcome-also">Also an app:/)
  assert.match(src, /APP_LINKS\.map\(\(l, i\) => <span key=\{l\.label\} class="welcome-also-item">/)
})

// Download APK (Android): GitHub's real releases list as of 2026-11-29, newest 12, where the Linux release is also
// flagged Latest and ships Alpine .apk packages (nostr-vault-3.3.1_p7533-r0.x86_64.apk) that must never be picked.
const LIVE = JSON.parse(readFileSync(new URL("./fixtures/GITHUB_RELEASES_2026_11_29.json", import.meta.url), "utf8"))
const B131 = "https://github.com/btcforplebs/nostr-vault/releases/download/v3.3.1-b131/NostrVault-b131-v3.3.1.apk"

test("Android gets a Download APK link under Zapstore; iPhone and computers don't", () => {
  assert.deepEqual(appDownload(UA.android, 5).apk, { label: "Download APK", url: RELEASES })
  assert.equal(appDownload(UA.iphone, 5).apk, undefined)
  assert.equal(appDownload(UA.mac, 0), null)
  const get = src.indexOf('class="welcome-door welcome-get" href={app.url}')
  const apk = src.indexOf('href={app.apk.url} rel="noopener" onClick={openLatestApk}')
  assert.ok(apk > get && apk < src.indexOf(">{CREATE_ACCOUNT}<"), "the APK link sits under the Zapstore button")
})

test("the live releases list gives b131's 64-bit APK, not the Linux release or its Alpine .apk or the 32-bit one", () => {
  assert.ok(LIVE.some(r => r.tag_name === "v3.3.1-linux" && r.assets.some(a => /\.apk$/.test(a.name))), "fixture has the trap")
  assert.equal(latestApk(LIVE), B131)
})

test("the newest Android build wins whatever order GitHub lists them in, and Linux on top changes nothing", () => {
  const rel = (tag, ...names) => ({ tag_name: tag, assets: names.map(name => ({ name, browser_download_url: `u/${tag}/${name}` })) })
  const a = rel("v3.3.2-b140", "NostrVault-b140-v3.3.2-32bit.apk", "NostrVault-b140-v3.3.2.apk", "NostrVault-b140-v3.3.2.apk.sha256")
  const b = rel("v3.3.1-b131", "NostrVault-b131-v3.3.1.apk")
  const linux = rel("v3.4.0-linux", "nostr-vault-3.4.0_p8000-r0.x86_64.apk")
  const bare = rel("v3.4.0", "nostr-vault_3.4.0_amd64.deb")
  for (const list of [[linux, bare, a, b], [b, a, linux], [linux, b, a]]) assert.equal(latestApk(list), "u/v3.3.2-b140/NostrVault-b140-v3.3.2.apk")
  assert.equal(latestApk([{ ...a, draft: true }, b]), "u/v3.3.1-b131/NostrVault-b131-v3.3.1.apk", "a draft is skipped")
  assert.equal(latestApk([{ ...a, prerelease: true }, b]), "u/v3.3.1-b131/NostrVault-b131-v3.3.1.apk", "a pre-release is skipped")
  assert.equal(latestApk([rel("v3.3.2-b141", "NostrVault-b141-v3.3.2.apk.sha256"), b]), "u/v3.3.1-b131/NostrVault-b131-v3.3.1.apk", "no APK yet: older one")
  assert.equal(latestApk([linux, bare]), null)
  assert.equal(latestApk({ message: "API rate limit exceeded" }), null)
})

test("a tap goes to the APK, or to the releases page when GitHub's API fails", async () => {
  let prevented = false, went = []
  const e = { preventDefault: () => { prevented = true } }
  await openLatestApk(e, u => went.push(u), async () => B131)
  await openLatestApk(e, u => went.push(u), async () => null)
  assert.ok(prevented)
  assert.deepEqual(went, [B131, RELEASES])
  const ok = async () => ({ ok: true, json: async () => LIVE })
  assert.equal(await findLatestApk(ok), B131)
  assert.equal(await findLatestApk(async () => ({ ok: false, json: async () => ({}) })), null)
  assert.equal(await findLatestApk(async () => { throw new TypeError("offline") }), null)
  let asked
  await findLatestApk(async url => { asked = url; return { ok: false } })
  assert.equal(asked, RELEASES_API)
})
