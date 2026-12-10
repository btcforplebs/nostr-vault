// Wallet & Zaps › "Zap buttons on posts" (plan W-W1; it was Settings › Appearance › Post buttons): on until turned off,
// stored under the iPhone's key and value, turned on once by the first wallet, and one canZap answer for every bolt.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { AUTO_ON_KEY, autoOnZapButtons, canZap, onZapButton, showsZap, zapButtonOn, setZapButton } from "../src/net/post-buttons.js"

const store = () => { const m = new Map(); return { m, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) } }
const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")

test("on by default (never set); the switch writes the iPhone's ⚡️ under postButtons; a bare ⚡ counts", () => {
  const s = store()
  assert.equal(zapButtonOn(s), true)
  setZapButton(false, s)
  assert.equal(s.m.get("postButtons"), "")
  assert.equal(zapButtonOn(s), false)
  setZapButton(true, s)
  assert.equal(s.m.get("postButtons"), "⚡️")
  assert.equal(zapButtonOn(s), true)
  assert.equal(showsZap("⚡"), true)
  assert.equal(showsZap("🔥"), false)
  assert.equal(zapButtonOn(undefined), true)
})

test("every bolt hears the switch at once", () => {
  const s = store(), heard = []
  const off = onZapButton(on => heard.push(on))
  setZapButton(false, s); setZapButton(true, s)
  off(); setZapButton(false, s)
  assert.deepEqual(heard, [false, true])
})

test("the first wallet turns zap buttons on once; a later off stays off; an off saved before is kept", () => {
  const fresh = store()
  assert.equal(autoOnZapButtons(fresh), true)
  assert.equal(fresh.m.get("postButtons"), "⚡️")
  assert.equal(fresh.m.get(AUTO_ON_KEY), "1")
  setZapButton(false, fresh)
  assert.equal(autoOnZapButtons(fresh), false, "connecting again doesn't undo the user's off")
  assert.equal(zapButtonOn(fresh), false)
  const old = store()
  setZapButton(false, old)
  assert.equal(autoOnZapButtons(old), false)
  assert.equal(zapButtonOn(old), false)
  assert.match(AUTO_ON_KEY, /^nv\./, "Reset all settings takes the flag too (reset-all.js isAppKey)")
})

test("canZap: a wallet, the switch on and a sign-in that signs; anything less hides the bolt", () => {
  const ready = { status: "ready" }
  assert.equal(canZap({ wallet: ready, on: true }), true)
  assert.equal(canZap({ wallet: ready, on: false }), false)
  assert.equal(canZap({ wallet: ready, on: true, readOnly: true }), false)
  for (const status of ["none", "loading"]) assert.equal(canZap({ wallet: { status }, on: true }), false, status)
  assert.equal(canZap({ wallet: undefined, on: true }), false)
})

test("notes, articles, audio, the Reader sheet and profiles all ask canZap; the switch left Appearance", () => {
  assert.match(src("components/ZapButton.jsx"), /if \(!canZap\(\{ wallet, readOnly: ctx\.signer\?\.readOnly, on \}\)\) \{/)
  assert.match(src("components/NoteCard.jsx"), /\n\s*<ZapButton note=\{note\} \/>/)
  assert.doesNotMatch(src("components/NoteCard.jsx"), /zapButtonOn/)
  assert.match(src("screens/PersonScreen.jsx"), /canZap\(\{ wallet, readOnly: ctx\.signer\?\.readOnly, on: zapOn \}\) && !!\(p\?\.lud16 \|\| p\?\.lud06\) && <ZapButton/)
  assert.match(src("napplet/NoteSheets.jsx"), /const ready = canZap\(\{ wallet, readOnly: ctx\.signer\?\.readOnly, on \}\)/)
  assert.match(src("napplet/NoteSheets.jsx"), /Zap buttons are off\. Turn them on in Wallet & Zaps\./)
  // Articles, audio and the artist pill draw ZapButton itself, so the gate above covers them.
  for (const f of ["readers/ArticleActions.jsx", "readers/AudioZap.jsx", "readers/ArtistZap.jsx"]) assert.match(src(f), /<ZapButton /, f)
  assert.doesNotMatch(src("screens/settings/AppearancePage.jsx"), /PostButtonsSwitch|label="Post buttons"/)
  assert.match(src("screens/WalletScreen.jsx"), /<PostButtonsSwitch disabled=\{none\} \/>/)
})
