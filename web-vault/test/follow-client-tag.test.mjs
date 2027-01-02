// A follow list saved here carries Nostr Vault's client tag in place of the last app's (user report, 3.5.4 (185),
// 2027-01-02; Android ContactManager.withOwnClientTag, #4557). Every other tag stays as it was, in order.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { setFollow } from "../src/net/follows.js"
import { withOwnClientTag, CLIENT_NAME, LINUX_CLIENT_NAME } from "../src/net/client-tag.js"

const me = generateSecretKey(), mePk = getPublicKey(me)
const pk = () => getPublicKey(generateSecretKey())
const alice = pk(), bob = pk(), carol = pk()
const own = ["client", CLIENT_NAME]

test("withOwnClientTag: another app's client tag becomes ours in its place", () => {
  const tags = [["client", "Amethyst", "31990:x:y"], ["t", "nostr"], ["p", alice, "wss://x"]]
  assert.deepEqual(withOwnClientTag(tags, CLIENT_NAME), [own, ["t", "nostr"], ["p", alice, "wss://x"]])
})

test("withOwnClientTag: every old client tag goes, only one of ours stays", () => {
  const tags = [["t", "a"], ["client", "Amethyst"], ["p", alice], ["client", CLIENT_NAME]]
  assert.deepEqual(withOwnClientTag(tags, CLIENT_NAME), [["t", "a"], own, ["p", alice]])
  assert.deepEqual(withOwnClientTag([["p", alice], own], CLIENT_NAME), [["p", alice], own])
})

test("withOwnClientTag: no client tag adds ours at the end; the Linux window names itself", () => {
  assert.deepEqual(withOwnClientTag([["p", alice]], CLIENT_NAME), [["p", alice], own])
  assert.deepEqual(withOwnClientTag([], LINUX_CLIENT_NAME), [["client", LINUX_CLIENT_NAME]])
  assert.deepEqual(withOwnClientTag([["p", alice]], undefined), [["p", alice], ["client", CLIENT_NAME]], "a plain page is on Web")
})

const relays = ["wss://r0.example", "wss://r1.example", "wss://r2.example"]
function fakeVault(seed) {
  const evs = [...seed]
  return { outbox: { async query() { return evs }, async event(ev) { evs.push(ev); return { ok: true, message: "" } } } }
}
const follow = (base, target, on) => setFollow({ vault: fakeVault([base]), signer: { signEvent: async t => finalizeEvent(t, me) }, pubkey: mePk,
  target, follow: on, readRelays: [], writeRelays: relays, ownRelays: relays,
  ask: async url => ({ events: relays.includes(url) ? [base] : [], answered: relays.includes(url), connected: true }),
  publish: urls => urls.map(() => Promise.resolve("")) })

test("follow: the saved list says Nostr Vault, not the app that saved the one before", async () => {
  const base = finalizeEvent({ kind: 3, created_at: Math.floor(Date.now() / 1000) - 600, content: "{}",
    tags: [["p", alice, "wss://x", "al"], ["client", "Amethyst"], ["t", "nostr"]] }, me)
  const { event } = await follow(base, bob, true)
  assert.deepEqual(event.tags, [["p", alice, "wss://x", "al"], own, ["t", "nostr"], ["p", bob]])
  assert.equal(event.content, "{}")
})

test("unfollow: only the follow and the old client tag change", async () => {
  const base = finalizeEvent({ kind: 3, created_at: Math.floor(Date.now() / 1000) - 600, content: "",
    tags: [["p", alice], ["client", "Amethyst"], ["p", bob], ["p", carol], ["a", `30000:${bob}:x`]] }, me)
  const { event } = await follow(base, bob, false)
  assert.deepEqual(event.tags, [["p", alice], own, ["p", carol], ["a", `30000:${bob}:x`]])
})
