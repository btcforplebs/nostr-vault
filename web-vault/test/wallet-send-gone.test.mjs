// Send on the Wallet page when the wallet is disconnected or switched right after Pay: nothing goes out until the wallet
// has been asked, and once it has, nothing says it was stopped. Real wallet and Send code, a pretend wallet and address
// service (support/wallet.mjs). No money moves.
import { otherWalletUri, outcome, paid, paidBy, walletPubkey, walletUri } from "./support/wallet.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { h } from "preact"
import { Relay } from "nostr-tools/relay"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { setActionContext } from "../src/net/actions.js"
import { WalletChanged, WalletTimeout, connectWallet, disconnectWallet, ensureWallet, loadWallet, mayBePaid, payInvoice, setDefaultZap, walletState } from "../src/net/wallet.js"
import { payLnurl, resolvePayTarget } from "../src/net/wallet-send.js"
import { paidState, payInvoiceOnce } from "../src/net/message-paid.js"
const { WalletSend } = await import("../src/screens/WalletSend.jsx")
const { useWallet } = await import("../src/components/ZapButton.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk)
const none = { query: async () => [], event: async () => ({ ok: true, message: "" }) }
setActionContext({ session: { pubkey: me, method: "nip07" }, signer: { method: "nip07", signEvent: async t => finalizeEvent(t, sk) },
  vault: { outbox: none, feed: none }, account: { follows: [], relays: { read: [], write: [] } } })
ensureWallet(me); await settle(1)
let record = null
await loadWallet(me, { get: async () => record, put: async v => { record = v } })
globalThis.confirm = () => true
beforeEach(async () => { paid.length = 0; paidBy.length = 0; outcome.clear(); await connectWallet(walletUri) })

const once = f => { let p; return () => p ??= f() }
const until = async (what, why) => { for (let i = 0; i < 200; i++) { if (what()) return; await settle(1) } assert.fail(why) }
const changes = { disconnected: () => disconnectWallet(), switched: () => connectWallet(otherWalletUri), "linked again": () => disconnectWallet().then(() => connectWallet(walletUri)) }
/** payInvoice with something happening once its relay is connected, before the request goes out. */
const atConnect = then => (conn, inv, o) => payInvoice(conn, inv, { ...o, connect: async url => { const r = await Relay.connect(url); await then(); return r } })
const atInvoice = then => async (href, o) => { const r = await fetch(href, o); if (String(href).includes("/cb/")) await then(); return r }
const service = () => resolvePayTarget({ kind: "address", address: "ann@zaps.example" })
const invoice = async sats => (await (await fetch(`https://zaps.example/cb/ann?amount=${sats * 1000}`)).json()).pr
const failed = p => p.then(() => null, e => e)

test("an address: a wallet that goes away before it was asked pays nothing", async () => {
  const at = { "while the invoice is fetched": f => ({ fetchImpl: atInvoice(f) }), "while its relay connects": f => ({ pay: atConnect(f) }) }
  for (const [when, deps] of Object.entries(at)) for (const [how, change] of Object.entries(changes)) {
    await connectWallet(walletUri)
    const e = await failed(payLnurl(walletState().conn, await service(), { sats: 5 }, deps(once(change))))
    assert.deepEqual(paid, [], `${how} ${when}`)
    assert.ok(e instanceof WalletChanged); assert.match(e.message, /nothing was sent/); assert.equal(mayBePaid(e), false)
  }
})

test("a pasted invoice: the same, and it can be paid again afterwards", async () => {
  for (const [how, change] of Object.entries(changes)) {
    await connectWallet(walletUri); paid.length = 0
    const inv = await invoice(7)
    const e = await failed(payInvoiceOnce(walletState().conn, inv, { pay: atConnect(once(change)) }))
    assert.deepEqual(paid, [], how); assert.ok(e instanceof WalletChanged)
    assert.equal(paidState(inv), "", "not kept as maybe paid")
    await connectWallet(walletUri)
    await payInvoiceOnce(walletState().conn, inv)
    assert.deepEqual(paid, [["ann", 7]])
  }
})

test("once the wallet was asked, a disconnect never reads as stopped: it's paid, or may still be", async () => {
  outcome.set("ann", "slow")
  let p = failed(payLnurl(walletState().conn, await service(), { sats: 5 }))
  await until(() => paid.length === 1, "not asked")
  await disconnectWallet()
  assert.equal(await p, null, "it was paid")
  outcome.set("ann", "silent"); await connectWallet(walletUri)
  p = failed(payLnurl(walletState().conn, await service(), { sats: 5 }, { pay: (c, inv, o) => payInvoice(c, inv, { ...o, timeoutMs: 200, recheckMs: 1 }) }))
  await until(() => paid.length === 2, "not asked")
  await disconnectWallet()
  const e = await p
  assert.ok(e instanceof WalletTimeout); assert.match(e.message, /may still go through/)
})

test("a new default zap amount while it's sending stops nothing", async () => {
  await payLnurl(walletState().conn, await service(), { sats: 5 }, { fetchImpl: atInvoice(once(() => setDefaultZap(50))) })
  assert.deepEqual(paid, [["ann", 5]])
})

test("the card: switched right after Pay it says nothing was sent and keeps the address; the next Pay uses the new wallet", async () => {
  const real = globalThis.fetch
  let go
  const c = await draw(() => h(WalletSend, { wallet: useWallet() }), {})
  const button = re => c.root.all(n => n.localName === "button" && re.test(n.textContent))[0]
  const box = c.first("textarea")
  await c.type(box, "ann@zaps.example")
  await until(() => c.first("input"), "the address wasn't found")
  await c.type(c.first("input"), "5")
  try {
    globalThis.fetch = async (href, o) => { if (String(href).includes("/cb/")) await new Promise(r => { go = r }); return real(href, o) }
    await c.fire(button(/^Send 5 sats$/), "click"); await c.fire(button(/^Pay$/), "click")
    await until(() => go, "no invoice was asked for")
    await connectWallet(otherWalletUri)
    go()
    await until(() => !button(/Sending/), "still sending")
  } finally { globalThis.fetch = real }
  assert.deepEqual(paid, [])
  assert.match(c.text(), /Your wallet was disconnected or switched, so nothing was sent\./)
  await c.fire(button(/^Send 5 sats$/), "click"); await c.fire(button(/^Pay$/), "click")
  await until(() => /Sent 5 sats to ann@zaps\.example/.test(c.text()), "not sent")
  assert.deepEqual(paid, [["ann", 5]]); assert.notEqual(paidBy[0], walletPubkey)
  c.unmount()
})
