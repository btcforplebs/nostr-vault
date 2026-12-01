// Calls: the NIP-AC signaling events (nostr-protocol/nips#2301), as the iPhone and Android build them too.
// Each signal (offer, answer, ICE candidate, hangup, reject, renegotiate) is a normal event signed by the user's
// account, then wrapped whole in an ephemeral kind 21059 (NIP-44 to the recipient, from a throwaway key; no seal
// layer, as the NIP says). Relays see only that a wrap went to someone. The signer signs the inner event and
// decrypts incoming wraps; the user's key never leaves it.
import { finalizeEvent, generateSecretKey, verifyEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"

export const KIND = { offer: 25050, answer: 25051, ice: 25052, hangup: 25053, reject: 25054, renegotiate: 25055 }
export const WRAP_KIND = 21059
const NAME = Object.fromEntries(Object.entries(KIND).map(([k, v]) => [v, k]))
export const kindName = kind => NAME[kind] ?? null

const ALT = {
  offer: "WebRTC call offer", answer: "WebRTC call answer", ice: "WebRTC ICE candidate",
  hangup: "WebRTC call hangup", reject: "WebRTC call rejection", renegotiate: "WebRTC call renegotiation",
}
const HEX64 = /^[0-9a-f]{64}$/
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const now = () => Math.floor(Date.now() / 1000)

export const newCallId = () => globalThis.crypto.randomUUID()

/**
 * The unsigned signal. `type` is a KIND key; `to` the recipient (a list for a group, but NV calls are one to one);
 * `content` the SDP, the candidate JSON or the reason. -> template
 */
export function signalTemplate(type, { to, callId, content = "", callType, created_at = now(), extraTags = [] }) {
  if (!KIND[type]) throw new Error(`not a call signal: ${type}`)
  if (!UUID.test(callId ?? "")) throw new Error("call-id must be a UUID")
  const tos = Array.isArray(to) ? to : [to]
  if (!tos.length || !tos.every(p => HEX64.test(p ?? ""))) throw new Error("p must be a hex pubkey")
  const tags = [...tos.map(p => ["p", p]), ["call-id", callId]]
  if (type === "offer") {
    if (callType !== "voice" && callType !== "video") throw new Error("call-type must be voice or video")
    tags.push(["call-type", callType])
  }
  tags.push(["alt", ALT[type]], ...extraTags)
  return { kind: KIND[type], created_at, tags, content: String(content) }
}

/** The signed signal, checked: signed by `me`, unchanged by the signer, a good signature. */
export async function signSignal(signer, me, template) {
  const ev = await signer.signEvent(template)
  if (ev?.pubkey !== me) throw Object.assign(new Error("Your signer signed with a different account."), { fixed: true, wrongAccount: true })
  if (ev.kind !== template.kind || ev.content !== template.content || ev.created_at !== template.created_at || JSON.stringify(ev.tags) !== JSON.stringify(template.tags))
    throw Object.assign(new Error("Your signer changed the call signal before signing it."), { fixed: true })
  const { id, pubkey, created_at, kind, tags, content, sig } = ev
  const copy = { id, pubkey, created_at, kind, tags, content, sig }
  if (!verifyEvent(copy)) throw Object.assign(new Error("Your signer sent back a bad signature."), { fixed: true })
  return copy
}

/** Wrap a signed signal for `recipient` in a kind 21059 from a fresh throwaway key. Its created_at is now: a call
 *  wrap is ephemeral and the staleness check reads the inner event, so there is nothing to hide by backdating. */
export function wrapSignal(signed, recipient, { sk = generateSecretKey(), created_at = now() } = {}) {
  const key = nip44.getConversationKey(sk, recipient)
  return finalizeEvent({ kind: WRAP_KIND, created_at, tags: [["p", recipient]], content: nip44.encrypt(JSON.stringify(signed), key) }, sk)
}

/**
 * Open a kind 21059 with the user's signer (`crypto.decrypt(wrapPubkey, ciphertext)`). -> the parsed signal
 * { id, from, type, kind, callId, callType, to: [hex], content, created_at, tags, event } or null when it isn't a good
 * call signal: not a 21059, not JSON, a bad inner signature, no p / call-id, an offer without a call-type. A signer
 * that can't decrypt it is treated the same (the wrap may simply not be ours); nothing from it is shown.
 */
export async function unwrapSignal(wrap, crypto) {
  try {
    if (wrap?.kind !== WRAP_KIND || !HEX64.test(wrap.pubkey ?? "")) return null
    const inner = JSON.parse(await crypto.decrypt(wrap.pubkey, wrap.content))
    return parseSignal(inner)
  } catch { return null }
}

/** A signed inner event as a signal, or null (see unwrapSignal). */
export function parseSignal(inner) {
  if (!inner || typeof inner !== "object") return null
  const type = kindName(inner.kind)
  if (!type || typeof inner.content !== "string" || !Array.isArray(inner.tags)) return null
  const { id, pubkey, created_at, kind, tags, content, sig } = inner
  if (!verifyEvent({ id, pubkey, created_at, kind, tags, content, sig })) return null
  const callId = tags.find(t => t[0] === "call-id")?.[1]
  const to = tags.filter(t => t[0] === "p" && HEX64.test(t[1] ?? "")).map(t => t[1])
  if (!UUID.test(callId ?? "") || !to.length) return null
  const callType = tags.find(t => t[0] === "call-type")?.[1] ?? null
  if (type === "offer" && callType !== "voice" && callType !== "video") return null
  return { id, from: pubkey, type, kind, callId, callType, to, content, created_at, tags, event: { id, pubkey, created_at, kind, tags, content, sig } }
}

/** An RTCIceCandidate (or its init) as kind 25052 content: JSON with candidate, sdpMid, sdpMLineIndex. */
export function serializeCandidate(c) {
  return JSON.stringify({ candidate: String(c?.candidate ?? ""), sdpMid: c?.sdpMid ?? null, sdpMLineIndex: c?.sdpMLineIndex ?? null })
}
/** Kind 25052 content back to an RTCIceCandidateInit, or null when it isn't one. */
export function parseCandidate(content) {
  try {
    const o = JSON.parse(content)
    if (typeof o?.candidate !== "string") return null
    const idx = o.sdpMLineIndex
    return { candidate: o.candidate, sdpMid: o.sdpMid == null ? null : String(o.sdpMid), sdpMLineIndex: Number.isInteger(idx) ? idx : null }
  } catch { return null }
}
