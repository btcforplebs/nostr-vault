// Every media sign-in (kind 24242) names the server it is for (BUD-11): uploads, "copy to my servers", lists, deletes.
import test from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { sameToken, serverTags, tokensFor } from "../src/net/blossom-servers.js"
import { sha256Hex, uploadPhoto } from "../src/net/upload.js"
import { deleteBlob, listBlobs, mirrorBlob, resetListAuth } from "../src/net/blossom-gallery.js"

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

// Azzamo is reached at blossom.azzamo.media but checks the tag against azzamo.media, so its sign-ins name both.
test("Azzamo's sign-ins name both its addresses, for uploads, lists, copies and deletes; other servers' name only their own", async () => {
  const AZZ = "https://blossom.azzamo.media", BOTH = ["blossom.azzamo.media", "azzamo.media"]
  const bytes = new Uint8Array([5, 6, 7]), sha256 = await sha256Hex(bytes)
  const ctx = { session: { pubkey: me }, signer: { signEvent: async t => finalizeEvent(t, sk) } }
  // Azzamo here refuses as the real one does: a tag, and none of them azzamo.media.
  const run = async servers => {
    const seen = {}
    const fetch = async (url, { method = "GET", headers = {} } = {}) => {
      const u = new URL(url), out = (status, body) => ({ ok: status < 300, status, headers: { get: () => null }, json: async () => body, text: async () => "{}" })
      if (u.pathname === "/") return out(200)
      if (!headers.Authorization) return out(401)
      const { tags } = JSON.parse(atob(headers.Authorization.slice(6))), names = tags.filter(t => t[0] === "server").map(t => t[1])
      const what = method === "GET" ? "list" : method === "DELETE" ? "delete" : u.pathname.slice(1)
      ;(seen[u.origin] ??= {})[what] = names
      if (u.origin === AZZ && !names.includes("azzamo.media")) return out(401)
      return out(200, what === "list" ? [{ sha256, url: `${u.origin}/${sha256}.png`, type: "image/png", size: 3, uploaded: 1 }] : { url: `${u.origin}/${sha256}.png`, sha256 })
    }
    resetListAuth()
    const up = await uploadPhoto({ type: "image/png", arrayBuffer: async () => bytes.buffer }, { ctx, servers, raw: true, fetch })
    const { status } = await listBlobs(servers, me, { ctx, fetch })
    assert.deepEqual(status, Object.fromEntries(servers.map(s => [s, "ok"])))
    const copied = await mirrorBlob({ sha256, url: "https://elsewhere.example/x.png", servers: [] }, servers, { ctx, fetch })
    const deleted = await deleteBlob({ sha256, url: up.url, servers }, { ctx, fetch, servers })
    assert.ok([...copied, ...deleted].every(r => r.ok), JSON.stringify([copied, deleted]))
    return seen
  }
  assert.deepEqual((await run([AZZ]))[AZZ], { upload: BOTH, list: BOTH, mirror: BOTH, delete: BOTH })
  assert.deepEqual((await run([PUB[0]]))[PUB[0]], { upload: ["one.example"], list: ["one.example"], mirror: ["one.example"], delete: ["one.example"] })
  // Side by side, a copy or delete still names only the server it goes to. (Uploads and lists share one sign-in.)
  const both = await run([AZZ, PUB[0]])
  assert.deepEqual([both[AZZ].mirror, both[AZZ].delete, both[PUB[0]].mirror, both[PUB[0]].delete], [BOTH, BOTH, ["one.example"], ["one.example"]])
})
