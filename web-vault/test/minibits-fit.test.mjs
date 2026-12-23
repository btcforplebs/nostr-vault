// Minibits fit fixes for the web (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md §3-§5, Logen e1101edd): longer waits for
// a wallet woken by a push, a pay_invoice that never went out is a failure and not "may still pay", the zap request
// sent with the payment, the receipt watch that ends "may still pay", the one-tap paste and the Spendable copy.
// Throwaway keys, a fake relay, a fake zap service and a fake wallet: nothing is paid and nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip04 from "nostr-tools/nip04"
import { bytesToHex } from "nostr-tools/utils"
import {
  walletRequest, payInvoice, getBalance, WalletError, WalletTimeout, isMinibits, walletName, onPaid, rereadWallet,
  WALLET_TIMEOUT_MS, WALLET_PAY_TIMEOUT_MS, WALLET_TEST_TIMEOUT_MS,
} from "../src/net/wallet.js"
import { zap } from "../src/net/zaps.js"
import {
  receiptMatches, receiptFilter, waitForReceipt, pendingKey, isZapPending, beginPending, endPending, RECEIPT_WINDOW_MS, RECEIPT_POLL_MS,
} from "../src/net/zap-receipt-watch.js"
import { readTimeoutText } from "../src/screens/wallet-read-text.js"

registerHooks({ load(url, context, next) {
  if (!url.endsWith(".jsx")) return next(url, context)
  const { code } = transformSync(fileURLToPath(url), readFileSync(fileURLToPath(url), "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
  return { format: "module", source: code, shortCircuit: true }
} })
const { currentToasts, hideToast } = await import("../src/components/Toast.jsx")
const { zapWithFeedback, zapFeedback, missedText, ZapHeld } = await import("../src/components/ZapButton.jsx")
const { pastedLink, checkingText } = await import("../src/screens/WalletConnect.jsx")

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const walletSk = generateSecretKey(), appSk = generateSecretKey()
const walletPk = getPublicKey(walletSk), secret = bytesToHex(appSk)
const conn = { walletPubkey: walletPk, relay: "wss://relay.wallet.example", secret }
const minibits = { ...conn, relay: "wss://relay.minibits.cash" }
const clear = () => { for (const t of currentToasts()) hideToast(t.key) }

// A relay that sends EOSE (or not) and records what was published; the wallet behind it never answers.
function silentRelay({ eose = true } = {}) {
  const seen = { published: [], closed: false }
  const relay = {
    subscribe(filters, sub) { if (eose) queueMicrotask(() => sub.oneose?.()); return { close() {} } },
    async publish(ev) { seen.published.push(ev); return "" },
    close() { seen.closed = true },
  }
  return { seen, connect: async () => relay }
}

test("waits: 35 s for reads, 90 s for pay_invoice, 45 s for the link test", () => {
  assert.equal(WALLET_TIMEOUT_MS, 35_000)
  assert.equal(WALLET_PAY_TIMEOUT_MS, 90_000)
  assert.equal(WALLET_TEST_TIMEOUT_MS, 45_000)
  assert.match(src("net/wallet.js"), /timeoutMs = method === "pay_invoice" \? WALLET_PAY_TIMEOUT_MS : WALLET_TIMEOUT_MS/)
})

test("a Minibits link is known by its relay, and the copy names it", () => {
  assert.equal(isMinibits(minibits), true)
  assert.equal(isMinibits(conn), false)
  assert.equal(isMinibits({ relay: "not a url" }), false)
  assert.equal(walletName(minibits), "Minibits")
  assert.equal(walletName(conn), "Your wallet")
})

test("a pay_invoice that never went out is a failure, not may-still-pay; one that went out and got no answer may still pay", async () => {
  const quiet = silentRelay({ eose: false })
  await assert.rejects(payInvoice(conn, "lnbc210n1fake", { connect: quiet.connect, timeoutMs: 30 }),
    e => !(e instanceof WalletTimeout) && e.message === "Your wallet's relay didn't answer, so nothing was paid.")
  assert.equal(quiet.seen.published.length, 0)
  const out = silentRelay()
  await assert.rejects(payInvoice(conn, "lnbc210n1fake", { connect: out.connect, timeoutMs: 30, recheckMs: 1 }), e => e instanceof WalletTimeout)
  assert.equal(out.seen.published.length, 1)
  await assert.rejects(getBalance(conn, { connect: silentRelay({ eose: false }).connect, timeoutMs: 30 }), e => !(e instanceof WalletTimeout))
})

test("a zap's pay_invoice carries its zap request as metadata.nostr, byte for byte; a plain payment carries none", async () => {
  const bodies = []
  const relay = {
    subscribe(f, sub) { queueMicrotask(() => sub.oneose()); relay.sub = sub; return { close() {} } },
    async publish(ev) {
      const body = JSON.parse(nip04.decrypt(walletSk, ev.pubkey, ev.content)); bodies.push(body)
      queueMicrotask(() => relay.sub.onevent(finalizeEvent({ kind: 23195, created_at: Math.floor(Date.now() / 1000), tags: [["p", ev.pubkey], ["e", ev.id]],
        content: nip04.encrypt(walletSk, ev.pubkey, JSON.stringify({ result: { preimage: "not-provided" } })) }, walletSk)))
      return ""
    },
    close() {},
  }
  const json = '{"kind":9734,"id":"x"}'
  await payInvoice(minibits, "lnbc210n1fake", { connect: async () => relay, zapRequest: json })
  await payInvoice(minibits, "lnbc210n1fake", { connect: async () => relay })
  assert.deepEqual(bodies[0], { method: "pay_invoice", params: { invoice: "lnbc210n1fake", metadata: { nostr: json } } })
  assert.deepEqual(bodies[1], { method: "pay_invoice", params: { invoice: "lnbc210n1fake" } })
})

// zap(): the same JSON string goes to the zap service and to the wallet, and a timeout carries what the watch needs.
const me = generateSecretKey(), bob = generateSecretKey(), service = generateSecretKey()
const ctx = { session: { pubkey: getPublicKey(me) }, signer: { signEvent: async t => finalizeEvent(t, me) },
  account: { relays: { read: ["wss://relay.example.com"], write: [] } }, vault: { feed: { query: async () => [] } } }
const zapService = () => {
  const asked = []
  return { asked, fetchImpl: async u => {
    asked.push(u)
    const url = new URL(u)
    const json = url.pathname.startsWith("/.well-known/")
      ? { tag: "payRequest", callback: "https://zaps.example/cb", minSendable: 1000, maxSendable: 1e9, metadata: "[]", allowsNostr: true, nostrPubkey: getPublicKey(service) }
      : { pr: `lnbc${Number(url.searchParams.get("amount")) / 100}n1qqqqfake` }
    return { ok: true, url: u, json: async () => json }
  } }
}
const wallet = { status: "ready", conn: minibits, defaultSats: 21 }
const lnOf = async () => ({ lud16: "bob@zaps.example" })

test("zap() sends the wallet the exact zap request the zap service hashed", async () => {
  const s = zapService(), n = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "hi" }, bob)
  let opts
  await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl: s.fetchImpl, wallet, lnOf, pay: async (c, pr, o) => { opts = o; return "ab".repeat(32) } })
  assert.equal(opts.zapRequest, new URL(s.asked[1]).searchParams.get("nostr"))
})

test("zap() that times out carries the receipt watch's inputs, and marks the note zapped only once it is found", async () => {
  const s = zapService(), n = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "late" }, bob)
  const err = await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl: s.fetchImpl, wallet, lnOf, pay: async () => { throw new WalletTimeout("late") } })
    .catch(e => e)
  assert.ok(err instanceof WalletTimeout)
  const z = err.zap
  assert.equal(z.request.kind, 9734)
  assert.equal(z.invoice, "lnbc210n1qqqqfake")
  assert.equal(z.recipient, n.pubkey)
  assert.equal(z.noteId, n.id)
  assert.equal(z.publisher, getPublicKey(service))
  assert.equal(z.minibits, true)
  assert.ok(z.relays.includes("wss://relay.example.com"))
  // So does an error that doesn't rule the payment out. The wallet answered, so it is never said not to have got the zap.
  const unclear = await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl: s.fetchImpl, wallet, lnOf, pay: async () => { throw new WalletError("OTHER", "hm") } }).catch(e => e)
  assert.equal(unclear.zap.request.kind, 9734); assert.equal(typeof unclear.zap.found, "function")
  assert.equal(zapFeedback("missed", "Bob", 21, unclear.zap).message, "No receipt for this zap · 21 sats")
  // A plain failure, or a clear refusal, carries nothing to watch.
  const refused = await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl: s.fetchImpl, wallet, lnOf, pay: async () => { throw new WalletError("PAYMENT_FAILED", "no") } }).catch(e => e)
  assert.equal(refused.zap, undefined)
  const plain = await zap(ctx, { recipient: n.pubkey, note: n, sats: 21 }, { fetchImpl: s.fetchImpl, wallet, lnOf, pay: async () => { throw new Error("no") } }).catch(e => e)
  assert.equal(plain.zap, undefined)
})

const req = finalizeEvent({ kind: 9734, created_at: 1_000, tags: [["p", getPublicKey(bob)]], content: "" }, me)
const receipt = (tags, sk = service) => finalizeEvent({ kind: 9735, created_at: 1_001, tags, content: "" }, sk)

test("a receipt is ours when the recipient's zap service quotes our invoice or our request", () => {
  const want = { requestId: req.id, invoice: "lnbc210n1abc", publisher: getPublicKey(service) }
  assert.ok(receiptMatches(receipt([["bolt11", "LNBC210N1ABC"]]), want))
  assert.ok(receiptMatches(receipt([["description", JSON.stringify(req)]]), want))
  assert.ok(!receiptMatches(receipt([["bolt11", "lnbc210n1abc"]], bob), want), "from someone else")
  assert.ok(!receiptMatches(receipt([["bolt11", "lnbc999n1zzz"]]), want), "another invoice")
  assert.ok(!receiptMatches(receipt([["description", "not json"]]), want))
  assert.ok(receiptMatches(receipt([["bolt11", "lnbc210n1abc"]], bob), { ...want, publisher: null }), "no publisher named: not checked")
  assert.deepEqual(receiptFilter({ request: req, recipient: "p1", noteId: "e1" }), { kinds: [9735], "#p": ["p1"], since: 990, limit: 50, "#e": ["e1"] })
  assert.equal("#e" in receiptFilter({ request: req, recipient: "p1" }), false)
})

test("the watch looks every 6 s for 10 minutes: found ends it early, none ends it false", async () => {
  assert.equal(RECEIPT_WINDOW_MS, 600_000)
  assert.equal(RECEIPT_POLL_MS, 6_000)
  const z = { request: req, invoice: "lnbc210n1abc", recipient: getPublicKey(bob), publisher: getPublicKey(service), relays: ["wss://r.example"] }
  let t = 0, looks = 0
  const clock = { now: () => t, sleep: async ms => { t += ms } }
  assert.equal(await waitForReceipt(z, { ...clock, query: async () => (++looks === 3 ? [receipt([["bolt11", "lnbc210n1abc"]])] : []) }), true)
  assert.equal(looks, 3)
  t = 0; looks = 0
  assert.equal(await waitForReceipt(z, { ...clock, query: async () => { looks++; throw new Error("relay down") } }), false)
  assert.equal(looks, 100)
})

test("may still pay ends: Zapped when the receipt turns up, Minibits never got this zap when it doesn't", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] })
  clear()
  const recipient = getPublicKey(bob)
  let found = false
  const late = () => { const e = new WalletTimeout("late"); e.zap = { minibits: true, found: () => { found = true } }; throw e }
  const a = await zapWithFeedback(ctx, { recipient, sats: 21, name: "Bob" }, late, { watch: async () => true }).catch(e => e)
  assert.deepEqual(currentToasts().map(x => x.message), ["Sent to Bob, may still pay · 21 sats"])
  assert.equal(await a.settled, true)
  assert.equal(found, true)
  assert.deepEqual(currentToasts().map(x => [x.message, x.tone]), [["Zapped Bob · 21 sats", "success"]])
  clear()
  const b = await zapWithFeedback(ctx, { recipient, sats: 21, name: "Bob" }, late, { watch: async () => false }).catch(e => e)
  assert.equal(await b.settled, false)
  assert.deepEqual(currentToasts().map(x => [x.message, x.tone]), [["Minibits never got this zap · 21 sats", "error"]])
  clear()
  assert.equal(zapFeedback("missed", "Bob", 21).message, "No receipt for this zap · 21 sats")
  assert.equal(missedText(true), "Minibits never got this zap. Open Minibits and zap again.")
})

test("while a zap may still pay, a second zap to the same thing asks first, and sends nothing on no", async () => {
  clear()
  const recipient = getPublicKey(bob), n = finalizeEvent({ kind: 1, created_at: 2, tags: [], content: "x" }, bob)
  let release
  const late = () => { const e = new WalletTimeout("late"); e.zap = { minibits: true }; throw e }
  const first = await zapWithFeedback(ctx, { recipient, note: n, sats: 21 }, late, { watch: () => new Promise(r => { release = r }) }).catch(e => e)
  assert.equal(isZapPending(pendingKey({ noteId: n.id })), true)
  let paid = 0, asked = ""
  await assert.rejects(zapWithFeedback(ctx, { recipient, note: n, sats: 21 }, async () => { paid++ }, { ask: q => { asked = q; return false } }), e => e instanceof ZapHeld)
  assert.equal(paid, 0)
  assert.match(asked, /may still pay/)
  await zapWithFeedback(ctx, { recipient, note: n, sats: 21 }, async () => { paid++ }, { ask: () => true })
  assert.equal(paid, 1)
  release(false)
  await first.settled
  assert.equal(isZapPending(pendingKey({ noteId: n.id })), false)
  // The window: a pending zap stops counting after 10 minutes.
  beginPending("p:x", 0)
  assert.equal(isZapPending("p:x", RECEIPT_WINDOW_MS - 1), true)
  assert.equal(isZapPending("p:x", RECEIPT_WINDOW_MS), false)
  endPending("p:x")
  clear()
})

test("a read with no answer says to open the wallet, then pull to refresh (touch) or try again", () => {
  assert.equal(readTimeoutText(minibits, new WalletTimeout("x"), true), "Minibits didn't answer. Open Minibits, then pull to refresh.")
  assert.equal(readTimeoutText(minibits, new WalletTimeout("x"), false), "Minibits didn't answer. Open Minibits, then try again.")
  assert.equal(readTimeoutText(conn, new WalletTimeout("x"), true), "Your wallet didn't answer. Open your wallet, then pull to refresh.")
  assert.equal(readTimeoutText(conn, new Error("Your wallet's relay didn't answer.")), "Your wallet's relay didn't answer.")
  let n = 0
  const off = onPaid(() => n++)
  rereadWallet()
  off()
  assert.equal(n, 1)
})

test("the balance keeps its last number when a read fails, with its age; pull to refresh on the Wallet screen", () => {
  const s = src("screens/WalletScreen.jsx")
  assert.match(s, /balance !== null \? <p class=\{`wallet-balance\$\{err \? " stale" : ""\}`\}>/)
  assert.match(s, /Last read \{Date\.now\(\) \/ 1000 - readAt < 60 \? "just now" : whenText\(readAt\)\}/)
  assert.match(s, /usePullToRefresh\(rereadWallet/)
  assert.match(src("screens/WalletHistory.jsx"), /e instanceof WalletTimeout \? readTimeoutText\(wallet\.conn, e\)/)
})

test("one tap pastes the link Minibits copied; anything else is said, and the link test says Waking up Minibits", async () => {
  const link = `nostr+walletconnect://${walletPk}?relay=wss://relay.minibits.cash&secret=${secret}`
  assert.equal(await pastedLink(async () => `  ${link}\n`), link)
  assert.equal(await pastedLink(async () => "hello"), "")
  await assert.rejects(pastedLink(async () => { throw new Error("denied") }))
  assert.equal(checkingText(link), "Waking up Minibits…")
  assert.equal(checkingText(link.replace("relay.minibits.cash", "relay.example")), "Checking the wallet…")
  assert.equal(checkingText("junk"), "Checking the wallet…")
  // Zeus is recommended now (Zeus fit doc); a Minibits link pasted under Other wallets keeps the Minibits words.
  assert.equal(checkingText(link, "other"), "Waking up Minibits…")
})
