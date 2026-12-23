// Signing the active account in another way really switches it, and never to another account's key (web bug hunt
// 2026-12-22, #35). The real Accounts screen with a pretend extension; throwaway keys, no relay reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { loadAccounts, loadSession, saveSession } from "../src/session.js"
const { AccountsScreen } = await import("../src/screens/AccountsScreen.jsx")
const { signerFor } = await import("../src/signer/index.js")

const mine = getPublicKey(generateSecretKey()), other = getPublicKey(generateSecretKey())
const wait = async what => { for (let i = 0; i < 50 && !what(); i++) await settle(1); assert.ok(what()) }

/** Accounts, signed in read-only as `mine`, after "Sign in with extension"; `keys`: what the extension answers in turn. */
async function signInAgain(keys, { meanwhile = () => {} } = {}) {
  localStorage.clear()
  const session = { method: "readonly", pubkey: mine }
  saveSession(session)
  let reloads = 0, stopped = 0
  globalThis.location = { hash: "#/accounts", hostname: "nostrvault.app", pathname: "/", replace: () => { reloads++ } }
  let n = 0
  globalThis.nostr = { getPublicKey: async () => { meanwhile(); return keys[Math.min(n++, keys.length - 1)] }, signEvent: async () => { throw new Error("not asked here") } }
  const route = { query: async () => [], event: async () => ({ ok: true, message: "" }) }
  const c = await draw(AccountsScreen, { ctx: { session, signer: signerFor(session), vault: { outbox: route, feed: route, haven: { stop: async () => { stopped++ } } }, account: { follows: [], relays: { read: [], write: [] } } } })
  await c.press("+ Add Account")
  await wait(() => c.button("Sign in with extension"))
  await c.press("Sign in with extension"); await settle()
  return { c, reloads: () => reloads, stopped: () => stopped }
}

test("read-only, then the same account with an extension: it is the active sign-in, and the page reloads into it", async () => {
  const { c, reloads, stopped } = await signInAgain([mine])
  assert.deepEqual(loadSession(), { method: "nip07", pubkey: mine }, "what the next load signs with")
  assert.equal(signerFor(loadSession()).readOnly, undefined)
  assert.deepEqual(loadAccounts(), [{ method: "nip07", pubkey: mine }])
  assert.equal(reloads(), 1); assert.equal(stopped(), 1)
  c.unmount()
})

test("the extension moved to another account meanwhile: nothing is saved or reloaded, and it says why", async () => {
  const { c, reloads } = await signInAgain([mine, other])
  assert.deepEqual(loadSession(), { method: "readonly", pubkey: mine })
  assert.deepEqual(loadAccounts(), [{ method: "readonly", pubkey: mine }])
  assert.equal(reloads(), 0)
  assert.match(c.text(), /signed in as a different account/)
  c.unmount()
})

test("another tab switched accounts meanwhile: that stays", async () => {
  const { c, reloads } = await signInAgain([mine], { meanwhile: () => saveSession({ method: "readonly", pubkey: other }) })
  assert.equal(loadSession().pubkey, other)
  assert.equal(reloads(), 0)
  assert.match(c.text(), /Another tab switched accounts/)
  c.unmount()
})

test("an extension on another account adds that account; the active one isn't touched", async () => {
  const { c, reloads } = await signInAgain([other])
  assert.deepEqual(loadSession(), { method: "readonly", pubkey: mine })
  assert.deepEqual(loadAccounts().map(a => a.pubkey).sort(), [mine, other].sort())
  assert.equal(reloads(), 0)
  assert.match(c.text(), /Account added/)
  c.unmount()
})
