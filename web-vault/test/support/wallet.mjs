// A pretend wallet and zap service, for tests that press Zap: a WebSocket that never leaves this process answers NIP-47
// for the wallet and says "nothing here" for every other relay, and fetch answers LNURL. No money, throwaway keys.
// Import this before anything that opens relays (nostr-tools keeps the WebSocket it finds).
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { encrypt, decrypt } from "nostr-tools/nip04"
import { invoiceWithHash, sha256Hex } from "./paid-invoice.mjs"

const walletKey = generateSecretKey(), appKey = generateSecretKey()
const hex = bytes => Buffer.from(bytes).toString("hex")
const uriOf = key => `nostr+walletconnect://${getPublicKey(key)}?relay=wss://wallet.example&secret=${hex(appKey)}`
export const walletUri = uriOf(walletKey), walletPubkey = getPublicKey(walletKey)
/** A second wallet, linked while the first one pays. */
const otherKey = generateSecretKey()
export const otherWalletUri = uriOf(otherKey)

/** Who was asked to be paid, in order: [name, sats]. */
export const paid = []
/** The wallet asked each time, by its pubkey. */
export const paidBy = []
/** name -> "paid" (default), "fails" (the wallet says no), "odd" (an error that doesn't say whether it paid), "unclear" (it hasn't finished paying), "slow" (paid, after a moment) or "silent" (no answer yet). */
export const outcome = new Map()
const invoices = new Map() // bolt11 -> { name, sats, preimage }

globalThis.WebSocket = class FakeSocket {
  static OPEN = 1
  constructor(url) { this.url = url; this.readyState = 0; setTimeout(() => { this.readyState = 1; this.onopen?.({}) }) }
  close() { this.readyState = 3; setTimeout(() => this.onclose?.({})) }
  say(...msg) { setTimeout(() => this.onmessage?.({ data: JSON.stringify(msg) })) }
  send(raw) {
    const [type, a] = JSON.parse(raw)
    if (type === "REQ") { this.sub = a; return this.say("EOSE", a) }
    if (type !== "EVENT") return
    this.say("OK", a.id, true, "")
    if (a.kind !== 23194) return
    const key = a.tags.find(t => t[0] === "p")[1] === walletPubkey ? walletKey : otherKey
    const { params } = JSON.parse(decrypt(key, a.pubkey, a.content))
    const inv = invoices.get(params.invoice), how = outcome.get(inv.name) ?? "paid"
    paid.push([inv.name, inv.sats]); paidBy.push(getPublicKey(key))
    if (how === "silent") return
    const answer = how === "fails" || how === "odd" ? { error: { code: how === "odd" ? "OTHER" : "PAYMENT_FAILED", message: "no route" } } : { result: { preimage: how === "unclear" ? "" : inv.preimage } }
    const reply = finalizeEvent({ kind: 23195, created_at: Math.floor(Date.now() / 1000), tags: [["p", a.pubkey], ["e", a.id]], content: encrypt(key, a.pubkey, JSON.stringify(answer)) }, key)
    setTimeout(() => this.say("EVENT", this.sub, reply), how === "slow" ? 40 : 0)
  }
}

let nth = 0
globalThis.fetch = async href => {
  const u = new URL(href), name = u.pathname.split("/").at(-1)
  const json = body => ({ ok: true, status: 200, url: String(href), headers: { get: () => null }, json: async () => body, text: async () => JSON.stringify(body) })
  if (u.hostname !== "zaps.example") throw new Error(`a test asked for ${href}`)
  if (u.pathname.startsWith("/.well-known/lnurlp/")) return json({ tag: "payRequest", callback: `https://zaps.example/cb/${name}`, minSendable: 1000, maxSendable: 1e11, metadata: "[]", allowsNostr: true, nostrPubkey: getPublicKey(walletKey) })
  const sats = Number(u.searchParams.get("amount")) / 1000, preimage = (++nth).toString(16).padStart(64, "0")
  const pr = invoiceWithHash(sha256Hex(preimage), `lnbc${sats * 10}n`)
  invoices.set(pr, { name, sats, preimage })
  return json({ pr, routes: [] })
}

// The look for a late payment's receipt goes on for ten minutes, and an open relay is pinged: neither holds the test open.
for (const name of ["setTimeout", "setInterval"]) {
  const real = globalThis[name]
  globalThis[name] = (f, ms, ...a) => { const t = real(f, ms, ...a); if (ms >= 3000) t.unref?.(); return t }
}
