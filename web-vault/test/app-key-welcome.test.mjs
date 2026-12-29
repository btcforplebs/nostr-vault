// The Linux app has a key this page doesn't use yet, as after "Make my key" in its setup: not signed in, the page opens
// on sign-in, which offers that key, and not on Welcome. Everyone else gets Welcome. No relay is reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { standInApp } from "./support/app-signer.mjs"
import { setAppChannel } from "../src/signer/app-channel.js"
import { saveSession } from "../src/session.js"
const { GuestApp } = await import("../src/guest/GuestApp.jsx")

afterEach(() => { setAppChannel(null); localStorage.clear(); location.hash = "" })
const open = async () => { const c = await draw(GuestApp, { bootHash: "", onSignedIn() {} }); for (let i = 0; i < 5; i++) await settle(1); return c }

test("a key the page doesn't use yet: sign-in, with that key", async () => {
  standInApp({ keys: [generateSecretKey()] })
  const c = await open()
  assert.match(c.text(), /Who are you on Nostr\?/)
  assert.match(c.text(), /Continue as/)
})

test("Welcome with no app, with no key there, and for a key the page has its own sign-in for", async () => {
  assert.match((await open()).text(), /Bring an account/, "no app")
  standInApp()
  assert.match((await open()).text(), /Bring an account/, "no key")
  const sk = generateSecretKey()
  standInApp({ keys: [sk] })
  saveSession({ method: "app", pubkey: getPublicKey(sk) })
  assert.match((await open()).text(), /Bring an account/, "signed in here before")
})
