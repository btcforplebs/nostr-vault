// The screens for a key the Linux app keeps, drawn with the stand-in app: signing in, Accounts, and the old locked key's
// move. With no app there, every one of them is as it was. Throwaway keys; no relay is reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { encrypt as lock } from "nostr-tools/nip49"
import { standInApp } from "./support/app-signer.mjs"
import { setAppChannel } from "../src/signer/app-channel.js"
import { loadAccounts, loadSession, rememberAccount, saveSession } from "../src/session.js"
const { SignInScreen } = await import("../src/screens/SignInScreen.jsx")
const { AccountsScreen } = await import("../src/screens/AccountsScreen.jsx")
const { LocalKeyExit, EXIT_TITLE, MOVE_TITLE } = await import("../src/screens/LocalKeyExit.jsx")
const { signerFor } = await import("../src/signer/index.js")

const a = generateSecretKey(), b = generateSecretKey(), A = getPublicKey(a), B = getPublicKey(b)
const KEEP = "Keep a key on this computer", MOVE = "Move it into the app"
const wait = async what => { for (let i = 0; i < 50 && !what(); i++) await settle(1); assert.ok(what()) }
globalThis.indexedDB ??= { databases: async () => [], deleteDatabase() { const req = {}; setTimeout(() => req.onsuccess?.()); return req } }
afterEach(() => { setAppChannel(null); localStorage.clear() })

test("outside the app nothing new shows on sign-in, Accounts or the locked key's screen", async () => {
  const session = { method: "local", pubkey: A, ncryptsec: lock(a, "throwaway", 4) }
  const screens = [await draw(SignInScreen, { onSignedIn: () => {} }), await draw(LocalKeyExit, { session, onSignOut: () => {} })]
  saveSession({ method: "readonly", pubkey: A })
  screens.push(await draw(AccountsScreen, { ctx: { session: loadSession(), signer: signerFor(loadSession()) } }))
  await screens[2].press("+ Add Account"); await settle(8)
  for (const c of screens) { assert.doesNotMatch(c.text(), /key on this computer|into the app|Continue as/i); assert.ok(!c.button("Back up your key")); c.unmount() }
  assert.ok(screens[1])
})

test("sign in: the app's keys are offered, and Keep a key on this computer opens its window; closing it says nothing", async () => {
  const app = standInApp({ keys: [a] }), got = []
  const c = await draw(SignInScreen, { onSignedIn: r => got.push(r.session) })
  await wait(() => c.button(KEEP))
  await c.press(KEEP); await settle()
  assert.deepEqual(got, []); assert.ok(!c.root.all(x => x.attributes?.class === "error" || x.className === "error").length)
  app.says.add = () => ({ pubkey: app.put(b) })
  await c.press(KEEP); await settle()
  await c.press(/^Continue as/); await settle()
  assert.deepEqual(got, [{ method: "app", pubkey: B }, { method: "app", pubkey: A }])
  assert.equal(c.root.all(x => x.localName === "input" && x.type === "password").length, 0)
  c.unmount()
})

const accounts = async ({ keys = [a, b], says } = {}) => {
  const app = standInApp({ keys, says })
  saveSession({ method: "app", pubkey: A }); rememberAccount({ method: "app", pubkey: B })
  let out = 0
  const c = await draw(AccountsScreen, { ctx: { session: loadSession(), signer: signerFor(loadSession()), signOut: () => { out++ } } })
  const rows = c.root.all(x => x.localName === "button" && x.attributes["aria-expanded"] !== undefined)
  return { app, c, open: i => c.fire(rows[i], "click"), out: () => out }
}

test("Accounts: Back up your key opens the app's window", async () => {
  const { app, c, open } = await accounts()
  assert.match(c.text(), /Key on this computer/)
  await open(0)
  await c.press("Back up your key"); await settle()
  assert.deepEqual(app.asked.filter(q => q.op === "backup").map(q => q.pubkey), [A])
  assert.ok(c.button("Back up your key"), "ready again once it's closed")
  c.unmount()
})

test("Accounts: Remove Account, then a no in the app: still there, with no error; a yes removes it and its key", async () => {
  const { app, c, open } = await accounts({ says: { signout: (_, x) => { throw x.no("cancelled") } } })
  await open(1)
  await c.press("Remove Account"); assert.match(c.text(), /its key on this computer/)
  await c.press("Remove Account"); await settle()
  assert.deepEqual(loadAccounts().map(x => x.pubkey), [A, B]); assert.ok(app.files.has(B))
  assert.ok(c.button("Switch to This Account"), "back to where it was")
  delete app.says.signout
  await c.press("Remove Account"); await c.press("Remove Account")
  await wait(() => !app.files.has(B) && loadAccounts().length === 1)
  c.unmount()
})

test("the old locked key: Move it into the app, then the page reloads into the app's sign-in", async () => {
  const session = { method: "local", pubkey: A, ncryptsec: lock(a, "throwaway", 4), skSealed: "sealed" }
  saveSession(session)
  const app = standInApp({ says: { move: (_, x) => { throw x.no("cancelled") } } }); app.password = "throwaway"
  let reloads = 0
  const c = await draw(LocalKeyExit, { session, onSignOut: () => {}, reload: () => reloads++ })
  await wait(() => c.button(MOVE))
  assert.match(c.text(), new RegExp(MOVE_TITLE)); assert.ok(!c.text().includes(EXIT_TITLE))
  await c.press(MOVE); await settle()
  assert.equal(reloads, 0); assert.deepEqual(loadSession(), session); assert.ok(c.button(MOVE), "cancelled: as it was")
  app.says.move = () => { throw app.no("internal") }
  await c.press(MOVE); await settle()
  assert.match(c.text(), /nothing changed/); assert.deepEqual(loadSession(), session)
  delete app.says.move
  await c.press(MOVE); await settle()
  assert.equal(reloads, 1); assert.deepEqual(loadSession(), { method: "app", pubkey: A })
  c.unmount()
})
