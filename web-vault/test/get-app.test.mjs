// The welcome screen's Get the app (components/get-app.js): a phone visitor gets the native app for their device,
// iPhone and iPad the App Store with a small TestFlight beta link under it, Android Zapstore; a computer gets no button
// but one quiet line naming every app: Mac · iPhone & iPad · Android · Linux · TestFlight beta.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { APP_LINKS, APP_STORE, RELEASES, TESTFLIGHT, ZAPSTORE, appDownload } from "../src/components/get-app.js"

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
