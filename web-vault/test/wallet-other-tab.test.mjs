// A wallet unlinked, linked or changed in one tab is the same in every tab (parity review 2026-12-27, Web 2). Two
// copies of net/wallet.js stand for two tabs, on one saved record. Throwaway links, nothing is paid.
import test from "node:test"
import assert from "node:assert/strict"

const page = new EventTarget(), doc = new EventTarget()
doc.visibilityState = "visible"
globalThis.addEventListener = (...a) => page.addEventListener(...a)
globalThis.document = doc
const [A, B] = [await import("../src/net/wallet.js?tab=a"), await import("../src/net/wallet.js?tab=b")]

const link = n => `nostr+walletconnect://${"a".repeat(64)}?relay=wss://wallet.example&secret=${String(n).repeat(64)}`
const pause = (ms = 1) => new Promise(r => setTimeout(r, ms))
const until = async (what, why) => { for (let i = 0; i < 300; i++) { if (what()) return; await pause() } assert.fail(why) }
let nth = 0
/** Both tabs signed in as `me`, on one record that takes `box.wait` ms to read. */
async function tabs() {
  const me = (++nth).toString(16).padStart(64, "0"), box = { v: undefined, wait: 0, fails: false }
  const store = () => ({
    get: async () => { const v = box.v; if (box.fails) throw new Error("can't be read"); if (box.wait) await pause(box.wait); return v },
    put: async v => { box.v = v },
  })
  await A.loadWallet(me, store()); await B.loadWallet(me, store())
  return { me, box, store }
}
const both = async uri => { await A.connectWallet(uri); await until(() => B.walletState().status === "ready", "the other tab has no wallet") }

test("disconnected in one tab, gone in the other, both ways round", async () => {
  await tabs()
  await both(link(1))
  assert.equal(B.walletState().conn.secret, "1".repeat(64))
  await A.disconnectWallet()
  await until(() => B.walletState().status === "none", "the other tab kept the wallet")
  assert.equal(B.walletState().conn, undefined)
  await B.connectWallet(link(2))
  await until(() => A.walletState().conn?.secret === "2".repeat(64), "the first tab didn't get the new wallet")
})

test("another wallet and another default amount reach the other tab too", async () => {
  await tabs()
  await both(link(1))
  await A.connectWallet(link(3), { app: "zeus" })
  await until(() => B.walletState().conn.secret === "3".repeat(64), "still the old wallet")
  assert.equal(B.walletState().conn.app, "zeus")
  const tapped = B.walletState()
  await A.setDefaultZap(500)
  await until(() => B.walletState().defaultSats === 500, "still the old amount")
  assert.ok(B.stillLinked(tapped), "a new amount in another tab stops no zap under way")
  await A.disconnectWallet()
  await until(() => !B.stillLinked(tapped), "a disconnect in another tab does")
})

test("another account's tab isn't touched", async () => {
  const { box, store } = await tabs()
  await both(link(1))
  let read = 0
  await B.loadWallet("f".repeat(64), { ...store(), get: async () => { read++; return box.v } })
  await A.disconnectWallet()
  await pause(30)
  assert.equal(read, 1); assert.equal(B.walletState().status, "ready")
})

test("a tab that missed the word looks again when it's shown", async () => {
  const { box } = await tabs()
  await both(link(1))
  box.v = { defaultSats: 21 } // disconnected while this tab slept
  doc.dispatchEvent(new Event("visibilitychange"))
  await until(() => B.walletState().status === "none", "it kept the wallet")
})

test("looking again with nothing changed redraws nothing, and a record that can't be read unlinks nothing", async () => {
  const { box } = await tabs()
  await both(link(1))
  await pause(20)
  const held = B.walletState()
  let drawn = 0
  const off = B.onWallet(() => drawn++)
  page.dispatchEvent(new Event("pageshow"))
  await pause(20)
  box.fails = true
  page.dispatchEvent(new Event("pageshow"))
  await pause(20)
  assert.equal(drawn, 0); assert.equal(B.walletState(), held)
  off()
})

test("a slow look never brings back a wallet disconnected here meanwhile", async () => {
  const { box } = await tabs()
  await both(link(1))
  await pause(20)
  box.wait = 30
  page.dispatchEvent(new Event("pageshow")) // reads the linked record, slowly
  await pause(5)
  await B.disconnectWallet()
  await pause(120)
  assert.equal(B.walletState().status, "none")
})

test("disconnected in one tab while the other is still opening the wallet", async () => {
  const { me, box, store } = await tabs()
  await both(link(1))
  await pause(20)
  box.wait = 30
  const opening = B.loadWallet(me, store()) // a reload: it reads the linked record, slowly
  await pause(5)
  box.v = { defaultSats: 21 }
  const word = new BroadcastChannel("nv-wallet")
  word.postMessage(me); await pause(5); word.close()
  await opening
  await until(() => B.walletState().status === "none", "it kept the wallet")
})

test("nothing said between tabs holds the link", async () => {
  await tabs()
  const heard = [], ear = new BroadcastChannel("nv-wallet")
  ear.onmessage = e => heard.push(JSON.stringify(e.data))
  ear.unref()
  await both(link(7))
  await until(() => heard.length, "nothing was said")
  ear.close()
  assert.ok(!heard.join().includes("7777")); assert.ok(!heard.join().includes("walletconnect"))
})
