// Made-up people for the live tests, with keys to sign as: a 30311 with a bad signature shows nobody.
import { schnorr } from "@noble/curves/secp256k1.js"
import { sha256 } from "@noble/hashes/sha2.js"
import { bytesToHex, hexToBytes, utf8ToBytes } from "@noble/hashes/utils.js"
import { finalizeEvent, getPublicKey } from "nostr-tools/pure"
import { LIVE_SERVICES } from "../src/readers/live-host.js"

const secrets = new Map() // pubkey -> secret key
/** The same person for the same hex digit, every run. */
export function person(digit) {
  const sk = hexToBytes(digit.repeat(64)), pk = getPublicKey(sk)
  secrets.set(pk, sk)
  return pk
}
export const signAs = (pk, { kind = 30311, at, tags, content = "" }) => {
  const { id, pubkey, created_at, sig } = finalizeEvent({ kind, created_at: at, content, tags }, secrets.get(pk))
  return { id, kind, pubkey, created_at, content, tags, sig }
}
/** A NIP-53 proof by `pk` for the stream `signer` publishes as `d`. */
export const proofBy = (pk, signer, d) => bytesToHex(schnorr.sign(sha256(utf8ToBytes(`30311:${signer}:${d}`)), secrets.get(pk)))
/** Made to count as a streaming service, for this test run. */
export const asService = pk => { LIVE_SERVICES.set(pk, "a test service"); return pk }
