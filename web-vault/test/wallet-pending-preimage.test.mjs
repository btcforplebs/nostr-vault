// Zeus fit Z2 (RESEARCH/NV_ZEUS_NWC_FIT_2026_12_13.md §3): a wallet that answers pay_invoice with an empty preimage
// hasn't paid yet (Zeus does this while a pay is in flight). That is "may still pay", never "paid": the note is not
// marked zapped, and the zap waits for its receipt as after a timeout. Throwaway keys, a fake relay, a fake zap
// service: nothing is paid and nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { paidInvoice } from "./support/paid-invoice.mjs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip04 from "nostr-tools/nip04"
import { bytesToHex } from "nostr-tools/utils"
import { payInvoice, onPaid, WalletPending, WalletTimeout } from "../src/net/wallet.js"
import { zap, zapTotal } from "../src/net/zaps.js"

const walletSk = generateSecretKey(), clientSk = generateSecretKey()
const conn = { walletPubkey: getPublicKey(walletSk), relay: "wss://relay.example.org", secret: bytesToHex(clientSk) }

/** A relay whose wallet answers every pay_invoice with `result`. */
const answering = result => {
  const relay = {
    subscribe(f, sub) { queueMicrotask(() => sub.oneose()); relay.sub = sub; return { close() {} } },
    async publish(ev) {
      queueMicrotask(() => relay.sub.onevent(finalizeEvent({ kind: 23195, created_at: Math.floor(Date.now() / 1000), tags: [["p", ev.pubkey], ["e", ev.id]],
        content: nip04.encrypt(walletSk, ev.pubkey, JSON.stringify({ result_type: "pay_invoice", result })) }, walletSk)))
      return ""
    },
    close() {},
  }
  return async () => relay
}

test("an empty or missing preimage is WalletPending, a kind of WalletTimeout; a real one is returned", async () => {
  for (const result of [{ preimage: "" }, { preimage: "", fees_paid: 0 }, {}, { preimage: null }]) {
    const e = await payInvoice(conn, "lnbc210n1fake", { connect: answering(result), recheckMs: 1 }).catch(e => e)
    assert.ok(e instanceof WalletPending, JSON.stringify(result))
    assert.ok(e instanceof WalletTimeout, "handled everywhere a timeout is: may still pay")
    assert.match(e.message, /may still go through/)
  }
  const P = paidInvoice("ab".repeat(32))
  assert.equal(await payInvoice(conn, P.invoice, { connect: answering({ preimage: P.preimage }) }), P.preimage)
})

test("a pending answer tells the wallet screens to read again now and a little later, as a timeout does", async () => {
  await new Promise(r => setTimeout(r, 20)) // the last test's rechecks
  let reads = 0
  const off = onPaid(() => reads++)
  await payInvoice(conn, "lnbc210n1fake", { connect: answering({ preimage: "" }), recheckMs: 5 }).catch(() => {})
  assert.equal(reads, 1)
  await new Promise(r => setTimeout(r, 20))
  assert.equal(reads, 2)
  off()
})

const me = generateSecretKey(), bob = generateSecretKey(), service = generateSecretKey()
const ctx = { session: { pubkey: getPublicKey(me) }, signer: { signEvent: async t => finalizeEvent(t, me) },
  account: { relays: { read: ["wss://relay.example.com"], write: [] } }, vault: { feed: { query: async () => [] } } }
const fetchImpl = async u => {
  const url = new URL(u)
  const json = url.pathname.startsWith("/.well-known/")
    ? { tag: "payRequest", callback: "https://zaps.example/cb", minSendable: 1000, maxSendable: 1e9, metadata: "[]", allowsNostr: true, nostrPubkey: getPublicKey(service) }
    : { pr: `lnbc${Number(url.searchParams.get("amount")) / 100}n1qqqqfake` }
  return { ok: true, url: u, json: async () => json }
}
const wallet = { status: "ready", conn, defaultSats: 21 }
const lnOf = async () => ({ lud16: "bob@zaps.example" })

test("zap(): an empty preimage doesn't mark the note zapped; it carries the receipt watch's inputs", async () => {
  const n = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "in flight" }, bob)
  const pay = (c, pr, o) => payInvoice(c, pr, { ...o, connect: answering({ preimage: "", fees_paid: 0 }), recheckMs: 1 })
  const err = await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl, wallet, lnOf, pay }).catch(e => e)
  assert.ok(err instanceof WalletPending)
  assert.deepEqual(zapTotal(n.id), { sats: 0, mine: false }, "not zapped on an empty preimage")
  assert.equal(err.zap.invoice, "lnbc210n1qqqqfake")
  assert.equal(err.zap.noteId, n.id)
  assert.equal(err.zap.publisher, getPublicKey(service))
  err.zap.found()
  assert.deepEqual(zapTotal(n.id), { sats: 21, mine: true }, "zapped once the receipt turns up")
  // A real preimage marks it at once, as before.
  const m = finalizeEvent({ kind: 1, created_at: 2, tags: [], content: "paid" }, bob)
  const P = paidInvoice("cd".repeat(32))
  const paidFetch = async u => new URL(u).pathname.startsWith("/.well-known/") ? fetchImpl(u) : { ok: true, url: u, json: async () => ({ pr: P.invoice }) }
  const paid = (c, pr, o) => payInvoice(c, pr, { ...o, connect: answering({ preimage: P.preimage }) })
  assert.deepEqual(await zap(ctx, { recipient: m.pubkey, note: m, sats: 21 }, { fetchImpl: paidFetch, wallet, lnOf, pay: paid }), { preimage: P.preimage })
  assert.deepEqual(zapTotal(m.id), { sats: 21, mine: true })
})
