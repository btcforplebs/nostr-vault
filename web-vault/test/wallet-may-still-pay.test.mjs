// Once a pay_invoice is out, only a definite "no" is a failure: a publish that timed out or lost its socket, or a reply
// from the wallet this app can't read, may still have paid, so it counts as WalletTimeout and the zap pill says "may
// still pay" rather than inviting a second zap. A preimage that doesn't hash to the invoice's payment hash is not
// proof of payment either (WalletPending). Other requests keep their plain errors.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip04 from "nostr-tools/nip04"
import { bytesToHex } from "nostr-tools/utils"
import { payInvoice, getBalance, mayBePaid, onPaid, WalletError, WalletTimeout, WalletPending, publishRefused, preimageMatches } from "../src/net/wallet.js"
import { paidInvoice, invoiceWithHash } from "./support/paid-invoice.mjs"

const walletSk = generateSecretKey(), appSk = generateSecretKey()
const conn = { walletPubkey: getPublicKey(walletSk), relay: "wss://relay.wallet.example", secret: bytesToHex(appSk) }
const P = paidInvoice()
// ZapButton.jsx zapMayStillPay is this same function (action-toasts.test.mjs checks it).
const zapMayStillPay = mayBePaid

// A relay whose publish fails with `publishError`, or whose wallet answers `content` (raw) / `result`.
function relayWith({ publishError, content, result, error } = {}) {
  let sub
  const relay = {
    subscribe(_f, s) { sub = s; queueMicrotask(() => s.oneose()); return { close() {} } },
    async publish(ev) {
      if (publishError) throw publishError
      queueMicrotask(() => sub.onevent(finalizeEvent({
        kind: 23195, created_at: Math.floor(Date.now() / 1000), tags: [["p", ev.pubkey], ["e", ev.id]],
        content: content ?? nip04.encrypt(walletSk, ev.pubkey, JSON.stringify(error ? { error } : { result })),
      }, walletSk)))
      return ""
    },
    close() {},
  }
  return async () => relay
}
const closedSocket = () => Object.assign(new Error("Tried to send message ... on a closed connection"), { name: "SendingOnClosedConnection" })

test("a pay_invoice publish that timed out or lost its socket after sending may still pay", async () => {
  for (const msg of ["publish timed out", "relay connection closed", "websocket closed"]) {
    const e = await payInvoice(conn, P.invoice, { connect: relayWith({ publishError: new Error(msg) }), recheckMs: 1 }).catch(e => e)
    assert.ok(e instanceof WalletTimeout, msg)
    assert.ok(zapMayStillPay(e), "the zap pill shows pending, not failed")
    assert.match(e.message, /may still go through/)
  }
})

test("a relay that said no, or a socket closed before the send, is a plain failure: nothing went out", async () => {
  for (const err of [new Error("blocked: not on the list"), new Error("rate-limited: slow down"), new Error("auth-required: who are you"), closedSocket()]) {
    const e = await payInvoice(conn, P.invoice, { connect: relayWith({ publishError: err }) }).catch(e => e)
    assert.ok(!(e instanceof WalletTimeout), err.message)
    assert.ok(!zapMayStillPay(e))
    assert.match(e.message, /nothing was paid/)
  }
  // "duplicate:" means the relay already has it: it went out.
  assert.equal(publishRefused(new Error("duplicate: already have this event")), false)
  const e = await payInvoice(conn, P.invoice, { connect: relayWith({ publishError: new Error("duplicate: have it") }), recheckMs: 1 }).catch(e => e)
  assert.ok(e instanceof WalletTimeout)
})

test("a reply from the wallet this app can't read may still pay a payment; other requests keep the plain error", async () => {
  const e = await payInvoice(conn, P.invoice, { connect: relayWith({ content: "not nip04" }), recheckMs: 1 }).catch(e => e)
  assert.ok(e instanceof WalletTimeout)
  assert.ok(zapMayStillPay(e))
  const b = await getBalance(conn, { connect: relayWith({ content: "not nip04" }) }).catch(e => e)
  assert.ok(!(b instanceof WalletTimeout))
  assert.equal(b.message, "Your wallet sent back something this app can't read.")
  const g = await getBalance(conn, { connect: relayWith({ publishError: new Error("publish timed out") }) }).catch(e => e)
  assert.ok(!(g instanceof WalletTimeout), "a balance read pays nothing")
})

test("payInvoice returns only a preimage whose sha256 is the invoice's payment hash", async () => {
  assert.equal(await payInvoice(conn, P.invoice, { connect: relayWith({ result: { preimage: P.preimage } }) }), P.preimage)
  assert.equal(await payInvoice(conn, P.invoice, { connect: relayWith({ result: { preimage: P.preimage.toUpperCase() } }) }), P.preimage.toUpperCase())
  for (const preimage of ["cd".repeat(32), "forged", "ab"]) {
    const e = await payInvoice(conn, P.invoice, { connect: relayWith({ result: { preimage } }), recheckMs: 1 }).catch(e => e)
    assert.ok(e instanceof WalletPending, preimage)
    assert.ok(zapMayStillPay(e), "neither paid nor failed")
    assert.match(e.message, /doesn't match this invoice/)
  }
  // "not-provided": paid from Minibits (it sends it only after a completed payment), pending from any other wallet.
  for (const mb of [{ ...conn, relay: "wss://relay.minibits.cash" }, { ...conn, app: "minibits" }]) {
    assert.equal(await payInvoice(mb, P.invoice, { connect: relayWith({ result: { preimage: "not-provided" } }) }), "not-provided", mb.relay)
  }
  for (const other of [conn, { ...conn, app: "zeus" }]) {
    const e = await payInvoice(other, P.invoice, { connect: relayWith({ result: { preimage: "not-provided" } }), recheckMs: 1 }).catch(e => e)
    assert.ok(e instanceof WalletPending, "another wallet's not-provided is no proof")
    assert.ok(zapMayStillPay(e))
  }
  assert.equal(await preimageMatches(P.preimage, invoiceWithHash("00".repeat(32))), false)
  assert.equal(await preimageMatches(P.preimage, "lnbc210n1fake"), false, "no readable hash: no proof")
})

test("an error from the wallet is a failure only when its code says nothing was paid; else History is read again", async () => {
  let reads = 0
  const off = onPaid(() => { reads++ }), pay = async error => { reads = 0; return payInvoice(conn, P.invoice, { connect: relayWith({ error }), recheckMs: 1 }).catch(e => e) }
  for (const code of ["OTHER", "INTERNAL", "SOMETHING_NEW", undefined]) {
    const e = await pay({ code, message: "said no" })
    assert.ok(e instanceof WalletError); assert.equal(zapMayStillPay(e), true, String(code)); assert.equal(reads, 1)
  }
  for (const code of ["PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED", "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION"]) {
    assert.equal(zapMayStillPay(await pay({ code, message: "said no" })), false, code); assert.equal(reads, 0)
  }
  off()
})
