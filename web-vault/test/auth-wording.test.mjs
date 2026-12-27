// A relay's own word before "auth-required:" (relay.nostr.net): understood on the account's own relays, no sign-in anywhere new.
import "./support/no-network.mjs"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { asksSignIn, plainReason } from "../src/net/auth-wording.js"
import { authedSubscribe } from "../src/net/dm-read-auth.js"
import { publishSignedIn, resetRelayAuth, sawEvent, setRelayAuth } from "../src/net/relay-auth.js"
import { isAuthRequired } from "../src/net/group-ref.js"
import { readersOf } from "../src/net/relay-page.js"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
after(() => pool.destroy())
const ODD = "ERROR: auth-required: sign in to read"

test("the wording", () => {
  for (const why of [ODD, "auth-required: x", "error: auth-required", "[ERROR] auth-required: x"]) assert.ok(asksSignIn(why), why)
  for (const why of ["", null, "blocked: auth-required: no", "error: could not connect", "restricted: members", "my auth-required: x"]) assert.ok(!asksSignIn(why), why)
  assert.equal(plainReason("ERROR: could not connect"), "ERROR: could not connect")
  assert.ok(isAuthRequired(ODD)); assert.equal(readersOf(ODD), "members")
})

const sk = generateSecretKey(), me = getPublicKey(sk)
const signer = { signEvent: async t => finalizeEvent(t, sk) }
const own = url => sawEvent(finalizeEvent({ kind: 10050, created_at: 5, tags: [["relay", url]], content: "" }, sk))
test("messages are read again after the sign-in on an own relay, and no other is signed in to", async () => {
  resetRelayAuth(); setRelayAuth({ session: { pubkey: me, method: "nip07" }, signer }); own("wss://mine.example")
  const auths = []
  const relays = new Map(["wss://mine.example/", "wss://other.example/"].map(url => {
    let inn = false
    return [url, { url, challenge: "c", connectionPromise: Promise.resolve(), async auth(sign) { await sign(); auths.push(url); inn = true },
      subscribe(_, o) { queueMicrotask(() => (inn ? o.oneose() : o.onclose(ODD))); return { close() {} } } }]
  }))
  const ends = await new Promise(done => authedSubscribe({ relays, ensureRelay: async url => relays.get(url), close() {} }, [...relays.keys()], { kinds: [1059] }, { sign: async (_, t) => finalizeEvent(t, sk), who: me, oneose: () => done("eose") }))
  assert.equal(ends, "eose"); assert.deepEqual(auths, ["wss://mine.example/"])
})

test("a refused message: the plain wording on an own relay, the relay's own words elsewhere", async () => {
  resetRelayAuth(); setRelayAuth({ session: { pubkey: me, method: "nip07" }, signer }); own("wss://mine.example")
  const send = async () => { throw new Error(ODD) }
  await assert.rejects(publishSignedIn({ url: "wss://mine.example" }, { kind: 1059 }, send), /^Error: auth-required: sign/)
  await assert.rejects(publishSignedIn({ url: "wss://other.example" }, { kind: 1059 }, send), /^Error: ERROR: auth-required/)
  resetRelayAuth()
})
