// Every media sign-in (kind 24242) names the server it is for (BUD-11): uploads, "copy to my servers", lists, deletes.
import test from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { sameToken, serverTags, tokensFor } from "../src/net/blossom-servers.js"
import { sha256Hex, uploadPhoto } from "../src/net/upload.js"

const sk = generateSecretKey(), me = getPublicKey(sk)
const PUB = ["https://one.example", "https://two.example"], HOME = "https://nas.local", BOX = "http://127.0.0.1:3355"

test("one tag a host; a mesh name is never named", () => {
  assert.deepEqual(serverTags([...PUB, "https://one.example/other", "https://npub1x.fips", "not a url"]), [["server", "one.example"], ["server", "two.example"]])
  assert.deepEqual(serverTags(undefined), [])
})

test("public servers share a token; one at home has its own, so its address isn't told to the others", async () => {
  const all = [BOX, ...PUB, HOME]
  assert.deepEqual(sameToken(PUB[1], all), PUB)
  assert.deepEqual(sameToken(BOX, all), [BOX])
  const signed = [], tokenFor = tokensFor(all, async group => { signed.push(group); return `token${signed.length}` })
  assert.deepEqual([await tokenFor(PUB[0]), await tokenFor(PUB[1]), await tokenFor(HOME)], ["token1", "token1", "token2"])
  assert.deepEqual(signed, [PUB, [HOME]])
})

test("an upload asks the signer once for the public servers, and names them", async () => {
  const bytes = new Uint8Array([1, 2, 3, 4]), sha256 = await sha256Hex(bytes), seen = []
  const file = { type: "image/png", arrayBuffer: async () => bytes.buffer }
  const signs = []
  const ctx = { session: { pubkey: me }, signer: { signEvent: async t => { signs.push(t); return finalizeEvent(t, sk) } } }
  const answer = (status, body) => ({ ok: status < 300, status, headers: { get: () => null }, json: async () => body })
  const up = servers => uploadPhoto(file, { ctx, servers, raw: true, wait: async () => {}, fetch: async (url, o) => {
    seen.push([url, JSON.parse(atob(o.headers.Authorization.slice(6))).tags.filter(t => t[0] === "server").map(t => t[1])])
    return url.startsWith(PUB[1]) ? answer(200, { url: `${PUB[1]}/${sha256}.png`, sha256 }) : answer(403)
  } })
  await up(PUB)
  assert.equal(signs.length, 1)
  assert.ok(seen.every(s => s[1].join() === "one.example,two.example"))
  signs.length = seen.length = 0
  await up([BOX, ...PUB])
  assert.deepEqual(signs.map(t => t.tags.filter(x => x[0] === "server").map(x => x[1])), [["127.0.0.1"], ["one.example", "two.example"]])
  assert.ok(seen.filter(s => !s[0].startsWith(BOX)).every(s => !s[1].includes("127.0.0.1")))
})

test("a signer that says no ends the upload; it isn't put down to the server", async () => {
  const ctx = { session: { pubkey: me }, signer: { signEvent: async () => { throw new Error("said no") } } }
  await assert.rejects(uploadPhoto({ type: "image/png", arrayBuffer: async () => new ArrayBuffer(4) }, { ctx, servers: PUB, raw: true, fetch: () => assert.fail("asked") }), /^Error: said no$/)
})
