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
import { cashuAvailable, cashuEngine } from "./cashu/engine.js"

const HEX64 = /^[0-9a-f]{64}$/
const SCHEME = "nostr+walletconnect:"
/** The iPhone's NWC timeout (NWCService.call). */
export const WALLET_TIMEOUT_MS = 15_000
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

/** No answer in time. For a payment that is not a failure: the wallet may still pay it. */
export class WalletTimeout extends Error {}

/**
 * One NIP-47 request -> its `result`. Opens the link's relay, subscribes for the wallet's answer, sends the request
 * and closes. Only a kind 23195 from the wallet's key that tags this request counts, and the relay checks its
 * signature (nostr-tools Relay verifyEvent).
 */
export async function walletRequest(conn, method, params = {}, { timeoutMs = WALLET_TIMEOUT_MS, connect = url => Relay.connect(url) } = {}) {
  const sk = hexToBytes(conn.secret)
  const request = finalizeEvent({
    kind: 23194, created_at: Math.floor(Date.now() / 1000), tags: [["p", conn.walletPubkey]],
    content: encrypt(sk, conn.walletPubkey, JSON.stringify({ method, params })),
  }, sk)
  let relay
  try { relay = await connect(conn.relay) } catch { throw new Error("Couldn't reach your wallet's relay.") }
  try {
    return await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new WalletTimeout(method === "pay_invoice"
        ? "Your wallet didn't answer in time. The payment may still go through: check your wallet before you zap again."
        : "Your wallet didn't answer in time.")), timeoutMs)
      const done = f => v => { clearTimeout(timer); f(v) }
      relay.subscribe([{ kinds: [23195], authors: [conn.walletPubkey], "#e": [request.id] }], {
        onevent(ev) {
          if (ev.pubkey !== conn.walletPubkey || !ev.tags.some(t => t[0] === "e" && t[1] === request.id)) return
          let answer
          try { answer = JSON.parse(decrypt(sk, conn.walletPubkey, ev.content)) } catch {
            return done(reject)(new Error("Your wallet sent back something this app can't read."))
          }
          if (answer?.error) done(reject)(new WalletError(answer.error.code ?? "OTHER", answer.error.message))
          else done(resolve)(answer?.result ?? {})
        },
        oneose() { relay.publish(request).catch(() => done(reject)(new Error("Your wallet's relay didn't take the request."))) },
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

// After a payment the balance and History are stale. Every pay_invoice that went through, or got no answer in time,
// tells the wallet screens to read them again. A timeout tells them twice, the second time a little later, as the
// iPhone does (WalletLightningTab+LNURL: fetchBalance + loadHistory after ~5 s): "check History before sending
// again" only works if History shows the payment once it has happened.
export const PAID_RECHECK_MS = 5_000
const paidListeners = new Set()
/** Call `f` after each payment settles or times out. -> unsubscribe */
export function onPaid(f) { paidListeners.add(f); return () => paidListeners.delete(f) }
function paid() { for (const f of [...paidListeners]) try { f() } catch {} }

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

/** Pay a bolt11 invoice (NIP-47 pay_invoice) -> the preimage, or "" when the wallet didn't send one. Nothing is asked
 *  of the wallet when sendCapRefusal refuses the invoice. */
export async function payInvoice(conn, invoice, { recheckMs = PAID_RECHECK_MS, ...opts } = {}) {
  const refusal = sendCapRefusal(invoice)
  if (refusal) throw new Error(refusal)
  let preimage
  try {
    ({ preimage } = await walletRequest(conn, "pay_invoice", { invoice }, opts))
  } catch (e) {
    if (e instanceof WalletTimeout) { paid(); setTimeout(paid, recheckMs).unref?.() }
    throw e
  }
  paid()
  return typeof preimage === "string" ? preimage : ""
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

// The signed-in account's wallet, for every zap button: { status: "loading" | "none" | "ready", conn?, defaultSats,
// cashu, payer }. `status` and `conn` are the NWC link; `cashu` is whether this browser holds the account's built-in
// wallet (net/cashu, W3), and `payer` which of the two pays zaps ("nwc" | "cashu" | null, W1: the iPhone's
// WalletRules.payer): the only wallet there is, or with both the account's "Pays from" choice, NWC until one is made.
let current = { status: "loading", defaultSats: DEFAULT_ZAP_SATS, cashu: false, payer: null }
let store = null
let cashuPresent = false
const listeners = new Set()
export const walletState = () => current
export function onWallet(f) { listeners.add(f); return () => listeners.delete(f) }
function set(next) {
  const nwc = next.status === "ready"
  current = { ...next, cashu: cashuPresent, payer: payerOf({ nwc, cashu: cashuPresent, stored: storedPayer(loadedFor) }) }
  for (const f of listeners) f(current)
}

/** Whether there is a wallet a zap can pay from (either one). */
export const canPay = w => !!payerNow(w)
/** `w.payer`, or for a state made before W1 (tests, a caller's own copy), the NWC link when it is ready. */
export const payerNow = w => w?.payer !== undefined ? w.payer : w?.status === "ready" ? "nwc" : null

/** Which wallet pays (WalletRules.payer): a stored built-in choice always (fails closed, like the iPhone's ZapPayer,
 * even before the wallet is found or while another tab owns it), else null with none, the only one, NWC by default. */
export function payerOf({ nwc, cashu, stored }) {
  if (stored === "cashu") return "cashu"
  if (!nwc && !cashu) return null
  if (nwc !== cashu) return nwc ? "nwc" : "cashu"
  return stored === "cashu" ? "cashu" : "nwc"
}

// "Pays from", per account, in this browser (cleared with the account's other keys: haven/vault.js accountKeys).
const PAYER_KEY = "nv-pay-zaps-with"
const payerKey = pubkey => `${PAYER_KEY}:${pubkey}`
export function storedPayer(pubkey, storage = globalThis.localStorage) {
  if (!pubkey) return null
  try { const v = storage?.getItem?.(payerKey(pubkey)); return v === "nwc" || v === "cashu" ? v : null } catch { return null }
}
/** Pick the wallet that pays (the Zaps card's "Pays from" with both, or the wallet just added). */
export function choosePayer(which, pubkey = loadedFor, storage = globalThis.localStorage) {
  if (!pubkey || (which !== "nwc" && which !== "cashu")) return
  try { storage?.setItem?.(payerKey(pubkey), which) } catch {}
  set(current)
}
/** The built-in wallet is (or isn't) in this browser for `pubkey`; `added` when the user just made it: it pays. */
export function setCashuPresent(pubkey, present, { added = false } = {}) {
  if (pubkey !== loadedFor) return
  if (added) try { globalThis.localStorage?.setItem?.(payerKey(pubkey), "cashu") } catch {}
  cashuPresent = !!present
  set(current)
}

/** Read the account's saved wallet once per account; every zap button and the Wallet screen call it. */
let loadedFor = null
export function ensureWallet(pubkey) {
  if (!pubkey || loadedFor === pubkey) return
  loadedFor = pubkey
  cashuPresent = false
  set({ status: "loading", defaultSats: DEFAULT_ZAP_SATS })
  loadWallet(pubkey).catch(() => set({ status: "none", defaultSats: DEFAULT_ZAP_SATS }))
  findCashu(pubkey)
}

/** Whether this browser holds `pubkey`'s built-in wallet (W1): asked once haven.wasm is up (box mode and guest pages
 *  never load it, and there it stays false). A wallet without its key is an unfinished set-up, not a wallet. */
export async function findCashu(pubkey, { g = globalThis, waitMs = 60_000, every = 500, open = cashuEngine } = {}) {
  for (let t = 0; !cashuAvailable(g); t += every) {
    if (t >= waitMs || loadedFor !== pubkey) return false
    await new Promise(r => setTimeout(r, every))
  }
  try {
    const key = await (await open(pubkey, { g })).call("wallet_pubkey")
    setCashuPresent(pubkey, !!key?.has_key)
    return !!key?.has_key
  } catch { return false }
}

/** Read the account's saved wallet. A record that no longer opens reads as no wallet. */
export async function loadWallet(pubkey, s = idbStore(pubkey)) {
  store = s
  const rec = await s.get().catch(() => null)
  // No record yet: a new user, 21. A record without an amount (or a junk one): kept on the old 1 sat.
  const defaultSats = rec ? zapDefault(rec.defaultSats, OLD_DEFAULT_ZAP_SATS) : DEFAULT_ZAP_SATS
  let conn = null
  if (rec?.sealed) try { conn = parseWalletUri(await openUri(rec.sealed)) } catch {}
  set(conn ? { status: "ready", conn, defaultSats } : { status: "none", defaultSats })
}

/** Check the link, seal it and keep it. Throws (without the link in the message) when it doesn't parse. */
export async function connectWallet(uri) {
  const conn = parseWalletUri(uri)
  const rec = (await store.get().catch(() => null)) ?? {}
  // The amount shown is written with the first link, so it reads back the same (a record without one reads as 1).
  await store.put({ defaultSats: current.defaultSats, ...rec, sealed: await sealUri(uri.trim()) })
  // The wallet added last pays (WalletState.walletAdded).
  if (loadedFor) try { globalThis.localStorage?.setItem?.(payerKey(loadedFor), "nwc") } catch {}
  set({ ...current, status: "ready", conn })
}

/** Forget the link. The default amount stays, as on the iPhone. */
export async function disconnectWallet() {
  const rec = (await store.get().catch(() => null)) ?? {}
  await store.put({ defaultSats: rec.defaultSats ?? current.defaultSats })
  set({ status: "none", defaultSats: current.defaultSats })
}

/** The amount a tap on a zap button sends, in whole sats (1 to 10,000,000, the iPhone's limits). */
export async function setDefaultZap(sats) {
  const n = Math.floor(Number(sats))
  if (!(n >= 1 && n <= 10_000_000)) throw new Error("A zap is 1 to 10,000,000 sats.")
  const rec = (await store.get().catch(() => null)) ?? {}
  await store.put({ ...rec, defaultSats: n })
  set({ ...current, defaultSats: n })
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
