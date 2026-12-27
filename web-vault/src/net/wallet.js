// The user's Lightning wallet over Nostr Wallet Connect (NIP-47), as the iPhone app connects it (WalletSettingsView,
// NWCService): paste a nostr+walletconnect link; requests are kind 23194 events signed with the link's secret and
// NIP-04 encrypted to the wallet, answered by a kind 23195 that tags the request.
//
// The link's secret spends the wallet's money. It is never logged, never put in a URL, and never shown again once
// saved. It is kept in this browser under AES-GCM with a non-extractable WebCrypto key, both in the IndexedDB
// "haven:<pubkey>:wallet", which sign-out deletes with the account's other stores (vault.js storeNames). That only
// keeps the link out of plain sight in the stored value: Chrome writes the key's raw bytes into the same record, so a
// copied browser profile decrypts it, and so can script running on this page.
import { Relay } from "nostr-tools/relay"
import { finalizeEvent, getPublicKey } from "nostr-tools/pure"
import { encrypt, decrypt } from "nostr-tools/nip04"
import { hexToBytes } from "nostr-tools/utils"
import { invoiceAmountless, invoiceMsat } from "./bolt11.js"
import { paymentHashOf } from "./wallet-zaps.js"

const HEX64 = /^[0-9a-f]{64}$/
const SCHEME = "nostr+walletconnect:"
/** How long a read (balance, history, an invoice) waits for the wallet. Minibits sleeps when it is closed and a push
 *  wakes it for at most 30 s (RESEARCH/NV_MINIBITS_NWC_FIT_2026_12_11.md M2), so 15 s gave up on wallets about to
 *  answer. */
export const WALLET_TIMEOUT_MS = 35_000
/** How long pay_invoice waits for the wallet: the iPhone's ZapWait.reply (paid zaps took up to 96 s on 2026-11-19). */
export const WALLET_PAY_TIMEOUT_MS = 90_000
/** How long the test before a link is kept waits: long enough for Minibits to wake from a push (fit doc M1). */
export const WALLET_TEST_TIMEOUT_MS = 45_000

/** Minibits answers only on its own relay: a link that names it is a Minibits link, and the copy can say so. */
export const MINIBITS_RELAY_HOST = "relay.minibits.cash"
export function isMinibits(conn) {
  if (conn?.app === "minibits") return true
  try { return new URL(conn?.relay).hostname === MINIBITS_RELAY_HOST } catch { return false }
}
/** Which wallet app a link is from, so the copy can name it (Zeus fit doc §3 Detection): "zeus", "minibits" or
 *  "other". A Zeus link can't be told from the link (any relay), so it is the paste button used, saved with the link
 *  (`conn.app`); a Minibits link is still known by its relay, so links saved before the tag keep their wording. */
export const WALLET_APPS = ["zeus", "minibits", "other"]
export const walletApp = conn => conn?.app === "zeus" ? "zeus" : isMinibits(conn) ? "minibits" : "other"
/** The wallet app's name ("Zeus", "Minibits"), or null for any other wallet. */
export const appName = conn => ({ zeus: "Zeus", minibits: "Minibits" })[walletApp(conn)] ?? null
/** The app's name, else "Your wallet" (the start of a sentence). */
export const walletName = conn => appName(conn) ?? "Your wallet"
/** A new user's default zap: 21 sats on every platform (plan W-W1, §4 Q5). */
export const DEFAULT_ZAP_SATS = 21
/** The default before that (the iPhone's 1,000 msat). Anyone who already has a wallet record and never set an amount
 *  keeps it, so a tap doesn't silently start sending 21 times as much. */
export const OLD_DEFAULT_ZAP_SATS = 1

const loopback = host => host === "localhost" || host === "[::1]" || /^127\./.test(host)

/**
 * A nostr+walletconnect link -> { walletPubkey, relay, secret }. Throws a message that never repeats the link,
 * so nothing that shows the error shows the secret.
 */
export function parseWalletUri(input) {
  const s = (input ?? "").trim()
  if (!s.toLowerCase().startsWith(SCHEME)) throw new Error("That isn't a wallet connection. It should start with nostr+walletconnect://")
  let url
  try { url = new URL("nwc://" + s.slice(SCHEME.length).replace(/^\/\//, "")) } catch { url = null }
  const walletPubkey = (url?.hostname || url?.pathname.replace(/^\/+/, "") || "").toLowerCase()
  if (!HEX64.test(walletPubkey)) throw new Error("The wallet connection is missing the wallet's key. Copy it from your wallet again.")
  const relay = (url.searchParams.get("relay") ?? "").trim().replace(/\/+$/, "")
  let relayUrl = null
  try { relayUrl = new URL(relay) } catch {}
  if (!relayUrl || !(relayUrl.protocol === "wss:" || (relayUrl.protocol === "ws:" && loopback(relayUrl.hostname))))
    throw new Error("The wallet connection is missing a secure (wss://) relay. Copy it from your wallet again.")
  const secret = (url.searchParams.get("secret") ?? "").trim().toLowerCase()
  if (!HEX64.test(secret)) throw new Error("The wallet connection is missing its secret. Copy it from your wallet again.")
  return { walletPubkey, relay, secret }
}

/** A NIP-47 error the wallet answered with: `code` tells "this wallet doesn't do that" from a failure. */
export class WalletError extends Error {
  constructor(code, message) { super(message || code); this.code = code }
}

/** No answer in time once the request was out. For a payment that is not a failure: the wallet may still pay it. A
 *  request that never got out (the relay never got far enough to take it) is a plain Error: nothing was asked. */
export class WalletTimeout extends Error {}

/** The wallet answered a payment with an empty preimage: it took the invoice but hasn't finished paying (Zeus sends
 *  `preimage: ""` while a pay is in flight, Zeus fit doc Z2). Like a timeout, the payment may still go through or
 *  fail, so it is never "paid": a zap waits for its receipt (net/zap-receipt-watch.js), as after a timeout. */
export class WalletPending extends WalletTimeout {}

/** The wallet a payment started with was disconnected or switched before the request went out: nothing was sent. */
export class WalletChanged extends Error {
  constructor() { super("Your wallet was disconnected or switched, so nothing was sent.") }
}

// The wallet's answers that prove nothing was paid (iPhone and Mac: NWCReply.refusedCodes).
const REFUSED = new Set(["PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED", "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION"])
/** Whether a payment that ended in `e` may have gone through: no answer in time, or an answer that doesn't rule it out.
 *  Any other error is from before the request went out. */
export const mayBePaid = e => e instanceof WalletTimeout || (e instanceof WalletError && !REFUSED.has(String(e.code).toUpperCase()))

/** A publish the relay refused outright, so nothing went on to the wallet: an OK false with a NIP-01 reason prefix
 *  ("blocked:", "rate-limited:", ...; "duplicate:" means it already has it, so not a refusal), or a send on a socket
 *  already closed. A timeout or a socket closing after the send is not one: the request may have gone through. */
export function publishRefused(e) {
  if (e?.name === "SendingOnClosedConnection") return true
  const reason = typeof e?.message === "string" ? e.message : ""
  return /^[a-z][a-z-]*:/.test(reason) && !reason.startsWith("duplicate:")
}

/**
 * One NIP-47 request -> its `result`. Opens the link's relay, subscribes for the wallet's answer, sends the request
 * and closes. Only a kind 23195 from the wallet's key that tags this request counts, and the relay checks its
 * signature (nostr-tools Relay verifyEvent). `check` is called right before the request goes out; what it throws stops it.
 */
export async function walletRequest(conn, method, params = {}, { timeoutMs = method === "pay_invoice" ? WALLET_PAY_TIMEOUT_MS : WALLET_TIMEOUT_MS, connect = url => Relay.connect(url), check } = {}) {
  const sk = hexToBytes(conn.secret)
  const request = finalizeEvent({
    kind: 23194, created_at: Math.floor(Date.now() / 1000), tags: [["p", conn.walletPubkey]],
    content: encrypt(sk, conn.walletPubkey, JSON.stringify({ method, params })),
  }, sk)
  const pay = method === "pay_invoice"
  let relay
  try { relay = await connect(conn.relay) } catch { throw new Error("Couldn't reach your wallet's relay.") }
  try {
    let sent = false
    return await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(!sent
        // The request never went out (Android M8's twin): nothing to wait for, and nothing can still be paid.
        ? new Error(method === "pay_invoice" ? "Your wallet's relay didn't answer, so nothing was paid." : "Your wallet's relay didn't answer.")
        : new WalletTimeout(method === "pay_invoice"
          ? "Your wallet didn't answer in time. The payment may still go through: check your wallet before you zap again."
          : "Your wallet didn't answer in time.")), timeoutMs)
      const done = f => v => { clearTimeout(timer); f(v) }
      relay.subscribe([{ kinds: [23195], authors: [conn.walletPubkey], "#e": [request.id] }], {
        onevent(ev) {
          if (ev.pubkey !== conn.walletPubkey || !ev.tags.some(t => t[0] === "e" && t[1] === request.id)) return
          let answer
          try { answer = JSON.parse(decrypt(sk, conn.walletPubkey, ev.content)) } catch {
            // The wallet got the request (it answered it): a payment may have gone out whatever the reply says.
            return done(reject)(pay ? new WalletTimeout("Your wallet sent back something this app can't read. The payment may still go through: check your wallet before you zap again.")
              : new Error("Your wallet sent back something this app can't read."))
          }
          if (answer?.error) done(reject)(new WalletError(answer.error.code ?? "OTHER", answer.error.message))
          else done(resolve)(answer?.result ?? {})
        },
        oneose() {
          try { check?.() } catch (e) { return done(reject)(e) }
          sent = true
          relay.publish(request).catch(e => done(reject)(pay && !publishRefused(e)
            // A publish that timed out or lost its socket may still have reached the wallet: never "failed", which
            // invites a second payment. Only a relay that said no (or a socket closed before sending) sent nothing.
            ? new WalletTimeout("Your wallet's relay didn't confirm the request. The payment may still go through: check your wallet before you zap again.")
            : new Error(pay ? "Your wallet's relay didn't take the request, so nothing was paid." : "Your wallet's relay didn't take the request.")))
        },
      })
    })
  } finally {
    relay.close()
  }
}

/** The wallet's balance in millisats (NIP-47 get_balance). */
export async function getBalance(conn, opts) {
  const { balance } = await walletRequest(conn, "get_balance", {}, opts)
  if (!Number.isFinite(balance)) throw new Error("Your wallet didn't say its balance.")
  return balance
}

// After a payment the balance and History are stale. Every pay_invoice that went through, or may have (mayBePaid),
// tells the wallet screens to read them again. A timeout tells them twice, the second time a little later, as the
// iPhone does (WalletLightningTab+LNURL: fetchBalance + loadHistory after ~5 s): "check History before sending
// again" only works if History shows the payment once it has happened.
export const PAID_RECHECK_MS = 5_000
const paidListeners = new Set()
/** Call `f` after each payment settles or times out. -> unsubscribe */
export function onPaid(f) { paidListeners.add(f); return () => paidListeners.delete(f) }
function paid() { for (const f of [...paidListeners]) try { f() } catch {} }
/** Read the balance and History again now (a pull down on the Wallet screen): the same listeners as after a payment. */
export const rereadWallet = () => paid()

/** The most one payment from this app may send, in sats: the iPhone's zap limit (ZapService.zapNote), held for every
 *  payment, zaps and Send alike. payInvoice is where it is enforced, since every payment goes through it. */
export const MAX_SEND_SATS = 10_000_000

/**
 * Why `invoice` may not be paid, or "" when it may: it asks for more than MAX_SEND_SATS, or names an amount this app
 * can't read (so the cap can't be checked: fails closed). An amountless invoice passes: it carries no amount, and
 * nothing here sends one, so the wallet has none to pay.
 */
export function sendCapRefusal(invoice) {
  const msat = invoiceMsat(invoice)
  if (msat != null) return msat > MAX_SEND_SATS * 1000 ? `That's more than ${MAX_SEND_SATS.toLocaleString("en-US")} sats, the most Nostr Vault sends in one payment.` : ""
  return invoiceAmountless(invoice) ? "" : "Nostr Vault can't read this invoice's amount, so it won't pay it."
}

/** Whether sha256(`preimage`) is `invoice`'s payment hash. An invoice whose hash can't be read can't be checked: false. */
export async function preimageMatches(preimage, invoice, subtle = globalThis.crypto.subtle) {
  const hash = paymentHashOf(invoice)
  if (!hash || !/^[0-9a-f]{64}$/i.test(preimage)) return false
  const digest = new Uint8Array(await subtle.digest("SHA-256", hexToBytes(preimage.toLowerCase())))
  return [...digest].map(b => b.toString(16).padStart(2, "0")).join("") === hash.toLowerCase()
}

/** Pay a bolt11 invoice (NIP-47 pay_invoice) -> the preimage. An answer with an empty or missing preimage throws
 *  WalletPending: the wallet hasn't paid yet (Zeus fit doc Z2), so it may still pay or fail. So does a preimage whose
 *  sha256 isn't the invoice's payment hash: that is no proof it paid this invoice. Nothing is asked
 *  of the wallet when sendCapRefusal refuses the invoice. `zapRequest`: a zap's signed 9734, the exact JSON string
 *  sent to the LNURL callback, sent along as `metadata.nostr` so the wallet's history shows the zap's note (fit doc
 *  M5: Minibits keeps it only when its hash matches the invoice's description_hash, so it must be byte-identical). */
export async function payInvoice(conn, invoice, { recheckMs = PAID_RECHECK_MS, zapRequest, ...opts } = {}) {
  const refusal = sendCapRefusal(invoice)
  if (refusal) throw new Error(refusal)
  let preimage
  try {
    ({ preimage } = await walletRequest(conn, "pay_invoice", { invoice, ...(zapRequest ? { metadata: { nostr: zapRequest } } : {}) }, opts))
  } catch (e) {
    if (mayBePaid(e)) { paid(); setTimeout(paid, recheckMs).unref?.() }
    throw e
  }
  paid()
  if (typeof preimage === "string" && preimage) {
    // Minibits answers the literal "not-provided" only once a payment has completed (Minibits fit doc §3): kept as paid,
    // from a Minibits link only. From any other wallet it proves nothing, so it waits, as on Apple and Android.
    if ((preimage === "not-provided" && isMinibits(conn)) || await preimageMatches(preimage, invoice)) return preimage
    // The wallet says paid, but its proof isn't this invoice's: neither "paid" nor "failed" (a second zap may pay twice).
    setTimeout(paid, recheckMs).unref?.()
    throw new WalletPending("Your wallet's proof of payment doesn't match this invoice. Check your wallet before you zap again.")
  }
  setTimeout(paid, recheckMs).unref?.()
  throw new WalletPending("Your wallet hasn't finished paying yet. The payment may still go through: check your wallet before you zap again.")
}

/**
 * Ask the wallet for an invoice to receive `sats` (NIP-47 make_invoice) -> the bolt11. Receiving spends nothing. The
 * invoice must be one this app can read and ask for exactly `sats`, or it isn't shown: a payer would send what it says.
 * `amountOf`: zaps.js invoiceMsat, passed in because zaps.js imports this file.
 */
export async function makeInvoice(conn, { sats, description = "" }, { amountOf, ...opts } = {}) {
  if (!(Number.isInteger(sats) && sats >= 1 && sats <= 10_000_000)) throw new Error("Enter an amount from 1 to 10,000,000 sats.")
  const params = { amount: sats * 1000, ...(description.trim() ? { description: description.trim() } : {}) }
  const { invoice } = await walletRequest(conn, "make_invoice", params, opts)
  if (typeof invoice !== "string" || !/^ln/i.test(invoice.trim())) throw new Error("Your wallet didn't send back an invoice.")
  if (amountOf && amountOf(invoice) !== sats * 1000) throw new Error("Your wallet sent back an invoice for a different amount, so it isn't shown.")
  return invoice.trim()
}

// Sealing: the link is encrypted under a non-extractable AES-GCM key, kept with it. This keeps the link out of plain
// sight in the stored value; it is not protection: a copied profile or script on this page can still read it.
export async function sealUri(uri, subtle = crypto.subtle) {
  const key = await subtle.generateKey({ name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"])
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const data = await subtle.encrypt({ name: "AES-GCM", iv }, key, new TextEncoder().encode(uri))
  return { key, iv, data }
}
export async function openUri(sealed, subtle = crypto.subtle) {
  return new TextDecoder().decode(await subtle.decrypt({ name: "AES-GCM", iv: sealed.iv }, sealed.key, sealed.data))
}

/** A saved default as a tap may send it: whole sats, never under 1 (an old or hand-edited record of 0, a fraction or
 *  junk would send a 0-sat zap the wallet refuses) and never over the 10,000,000 cap. */
export function zapDefault(v, fallback = DEFAULT_ZAP_SATS) {
  const n = Math.floor(Number(v))
  return Number.isFinite(n) && n >= 1 ? Math.min(n, 10_000_000) : fallback
}

/** The account's wallet store: one record, { sealed?, defaultSats? }. Named so sign-out's store wipe takes it. */
export const walletDbName = pubkey => `haven:${pubkey}:wallet`
export function idbStore(pubkey, idb = globalThis.indexedDB) {
  const open = () => new Promise((resolve, reject) => {
    const req = idb.open(walletDbName(pubkey), 1)
    req.onupgradeneeded = () => req.result.createObjectStore("wallet")
    // Sign-out deletes this database: an open connection lets go rather than block it.
    req.onsuccess = () => { req.result.onversionchange = () => req.result.close(); resolve(req.result) }
    req.onerror = () => reject(req.error)
  })
  const run = (mode, f) => open().then(db => new Promise((resolve, reject) => {
    const tx = db.transaction("wallet", mode), req = f(tx.objectStore("wallet"))
    tx.oncomplete = () => { db.close(); resolve(req.result) }
    tx.onerror = () => { db.close(); reject(tx.error) }
  }))
  return {
    get: () => run("readonly", s => s.get("record")),
    put: v => run("readwrite", s => s.put(v, "record")),
  }
}

// The signed-in account's wallet, for every zap button: { status: "loading" | "none" | "ready", conn?, defaultSats }.
let current = { status: "loading", defaultSats: DEFAULT_ZAP_SATS }
let store = null, storeOf = null // the record in use, and the account it is
const listeners = new Set()
export const walletState = () => current
/** Whether `state` (a walletState() from earlier) is still the linked wallet. A wallet linked again is a new `conn`, the
 *  same link too; a new default amount keeps it. */
export const stillLinked = state => current.status === "ready" && current.conn === state.conn
export function onWallet(f) { listeners.add(f); return () => listeners.delete(f) }
let changes = 0
function set(next) { changes++; current = next; for (const f of listeners) f(current) }

// Every tab has the same wallet: one that links, unlinks or changes it names the account to the others (never the link),
// and they read the saved record again. A tab that slept through that looks when it is shown again.
const channel = globalThis.BroadcastChannel ? new BroadcastChannel("nv-wallet") : null
if (channel) channel.onmessage = e => { if (storeOf && e.data === storeOf) readAgain() }
channel?.unref?.() // Node only
const tellOtherTabs = () => { try { channel?.postMessage(storeOf) } catch {} }
globalThis.addEventListener?.("pageshow", () => readAgain())
globalThis.document?.addEventListener?.("visibilitychange", () => { if (document.visibilityState === "visible") readAgain() })

/** Read the account's saved wallet once per account; every zap button and the Wallet screen call it. */
let loadedFor = null
export function ensureWallet(pubkey) {
  if (!pubkey || loadedFor === pubkey) return
  loadedFor = pubkey
  set({ status: "loading", defaultSats: DEFAULT_ZAP_SATS })
  loadWallet(pubkey).catch(() => set({ status: "none", defaultSats: DEFAULT_ZAP_SATS }))
}

/** Read the account's saved wallet. A record that no longer opens reads as no wallet. */
let loading = Promise.resolve()
export function loadWallet(pubkey, s = idbStore(pubkey)) {
  store = s
  storeOf = pubkey
  const read = (async () => set(await stateOf(await s.get().catch(() => null))))()
  loading = read.catch(() => {})
  return read
}

/** What a saved record says: { status, conn?, defaultSats }. */
async function stateOf(rec) {
  // No record yet: a new user, 21. A record without an amount (or a junk one): kept on the old 1 sat.
  const defaultSats = rec ? zapDefault(rec.defaultSats, OLD_DEFAULT_ZAP_SATS) : DEFAULT_ZAP_SATS
  let conn = null
  if (rec?.sealed) try { conn = withApp(parseWalletUri(await openUri(rec.sealed)), rec.app) } catch {}
  return conn ? { status: "ready", conn, defaultSats } : { status: "none", defaultSats }
}

const sameConn = (a, b) => ["walletPubkey", "relay", "secret", "app"].every(k => a.conn?.[k] === b.conn?.[k])
const sameState = (a, b) => a.status === b.status && a.defaultSats === b.defaultSats && sameConn(a, b)

/** The saved record again, one look at a time. A change here while it was read is newer than what was read, so it looks
 *  once more. The same wallet redraws nothing; a record that can't be read leaves the wallet as it is. */
let looking = Promise.resolve()
function readAgain() {
  looking = Promise.all([looking, loading]).then(async () => {
    while (store) {
      const s = store, before = changes
      const next = await stateOf(await s.get())
      if (before !== changes) continue
      if (sameState(next, current)) return
      set(sameConn(next, current) ? { ...next, conn: current.conn } : next) // stillLinked goes by the conn
      return
    }
  }).catch(() => {})
}

/** A parsed link with its wallet app tag, when the tag is one of WALLET_APPS. */
const withApp = (conn, app) => WALLET_APPS.includes(app) ? { ...conn, app } : conn

/** Check the link, seal it and keep it, with `app`: which paste button it came from (WALLET_APPS; none for a link
 *  restored from a backup, read by its relay as before). Throws (without the link in the message) when it doesn't
 *  parse. */
export async function connectWallet(uri, { app } = {}) {
  const conn = withApp(parseWalletUri(uri), app)
  const { app: _old, ...rec } = (await store.get().catch(() => null)) ?? {}
  // The amount shown is written with the first link, so it reads back the same (a record without one reads as 1).
  await store.put({ defaultSats: current.defaultSats, ...rec, sealed: await sealUri(uri.trim()), ...(conn.app ? { app: conn.app } : {}) })
  set({ ...current, status: "ready", conn })
  tellOtherTabs()
}

/** Forget the link. The default amount stays, as on the iPhone. */
export async function disconnectWallet() {
  const rec = (await store.get().catch(() => null)) ?? {}
  await store.put({ defaultSats: rec.defaultSats ?? current.defaultSats })
  set({ status: "none", defaultSats: current.defaultSats })
  tellOtherTabs()
}

/** The amount a tap on a zap button sends, in whole sats (1 to 10,000,000, the iPhone's limits). */
export async function setDefaultZap(sats) {
  const n = Math.floor(Number(sats))
  if (!(n >= 1 && n <= 10_000_000)) throw new Error("A zap is 1 to 10,000,000 sats.")
  const rec = (await store.get().catch(() => null)) ?? {}
  await store.put({ ...rec, defaultSats: n })
  set({ ...current, defaultSats: n })
  tellOtherTabs()
}

/** The secret's public key: the identity the wallet knows this app by. Shown so the user can match it in the wallet. */
export const appKeyOf = conn => getPublicKey(hexToBytes(conn.secret))

/** The link in use, opened from its sealed record, only to save it to the account (nwc-backup.js) when the user asks.
 *  Never logged; null when no wallet is linked or the record no longer opens. */
export async function currentWalletUri() {
  if (current.status !== "ready" || !store) return null
  const rec = await store.get().catch(() => null)
  if (!rec?.sealed) return null
  try { return (await openUri(rec.sealed)).trim() } catch { return null }
}

/** Whether `uri` is the wallet in use: the same wallet key, relay and secret (a link's other parameters don't change
 *  which wallet it spends from). */
export function isCurrentWallet(uri) {
  if (current.status !== "ready") return false
  let c
  try { c = parseWalletUri(uri) } catch { return false }
  return c.walletPubkey === current.conn.walletPubkey && c.relay === current.conn.relay && c.secret === current.conn.secret
}
