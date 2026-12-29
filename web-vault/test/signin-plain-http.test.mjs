// Sign-in on a box opened at its home address (http://192.168…): no QR code and no bunker box, which can't work without
// the browser's encryption tools, and where to go instead. View-only and extensions stay. No relay is reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
globalThis.__NV_BOX__ = true // as vite.config.js builds a box's page; read once, when box/mode.js loads
const { SignInScreen } = await import("../src/screens/SignInScreen.jsx")

const real = globalThis.crypto
const plainHttp = () => Object.defineProperty(globalThis, "crypto", { configurable: true, value: { getRandomValues: a => real.getRandomValues(a) } })
afterEach(() => { Object.defineProperty(globalThis, "crypto", { configurable: true, value: real }); delete globalThis.nostr; localStorage.clear() })

const PHONE = "On a phone, use the Nostr Vault app. If you installed the Linux package on this box (not the Flatpak), connect the app by running sudo nostr-vault-setup --pair there. On the Flatpak, Umbrel, Start9 or Docker, sign in from a computer with a browser extension, or open this page at an https address."
const QR = "Sign in with Amber or a signer app"
const field = (c, start) => c.root.all(n => n.localName === "input" && String(n.placeholder ?? n.attributes.placeholder).startsWith(start))[0]

test("on plain http: the phone's way in, no QR code or bunker box, and view-only stays", async () => {
  plainHttp()
  const c = await draw(SignInScreen, { onSignedIn() {} })
  for (let i = 0; i < 100 && !c.button("Sign in with extension"); i++) await settle(1) // it looks for one first
  assert.ok(c.text().includes(PHONE), c.text())
  assert.equal(c.root.all(n => n.localName === "code")[0].textContent, "sudo nostr-vault-setup --pair")
  assert.ok(!c.button(QR)); assert.ok(!field(c, "bunker://"))
  assert.doesNotMatch(c.text(), /bunker/i)
  assert.ok(field(c, "Your name, npub1"))
  await c.press("Sign in with extension")
  assert.doesNotMatch(c.text(), /bunker/i, "nor in the help for getting an extension")
  c.unmount()
})

test("on plain http an extension still signs in", async () => {
  plainHttp()
  const pubkey = "a".repeat(64), got = []
  globalThis.nostr = { getPublicKey: async () => pubkey, signEvent: async e => e }
  const c = await draw(SignInScreen, { onSignedIn: r => got.push(r.session) })
  await settle(4)
  await c.press("Sign in with extension"); await settle()
  assert.deepEqual(got.map(s => [s.method, s.pubkey]), [["nip07", pubkey]])
  c.unmount()
})

test("the same box over https or on localhost offers everything, and says nothing about phones", async () => {
  const c = await draw(SignInScreen, { onSignedIn() {} })
  assert.ok(c.button(QR)); assert.ok(field(c, "bunker://"))
  assert.ok(!c.text().includes("On a phone"))
  c.unmount()
})
