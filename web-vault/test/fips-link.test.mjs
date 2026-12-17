// Both kinds of signer link: a relay bunker (Amber, nsec.app) and a FIPS bunker (Meshign through FIPS Node).
// fips-signer-kit vectors/links.json (copied from fips-signer-kit main ddc4cd1) pins the FIPS parse rules, the same file
// Apple's BunkerURIKitVectorTests and Android's FipsSignerLinkKitVectorTest run. The sign-ins below talk to a local
// fake signer on a loopback relay with throwaway keys; the FIPS one reaches it only through its mesh URL.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { WebSocketServer, WebSocket } from "ws"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { SimplePool } from "nostr-tools/pool"
import { parseFipsLink, namesFips, fipsRelayUrl, isFipsRelayUrl, fipsPageProblem } from "../src/signer/fips-link.js"
import { bunkerPointer, bunkerSignIn, setKeyStore } from "../src/signer/nip46.js"

const kit = JSON.parse(readFileSync(new URL("./fixtures/fips-signer-kit-links.json", import.meta.url)))
const LOCAL = { protocol: "http:", hostname: "localhost" }

test("kit vectors: every valid FIPS link parses to its parts", () => {
  for (const v of kit.valid) {
    const l = parseFipsLink(v.uri)
    assert.ok(l, v.note)
    assert.deepEqual({ signer: l.signer, node: l.node, port: l.port, addrs: l.addrs, secret: l.secret },
      { signer: v.signer, node: v.node, port: v.port, addrs: v.addrs, secret: v.secret }, v.note)
  }
})

test("kit vectors: every broken FIPS link is refused whole", () => {
  for (const v of kit.broken) {
    assert.ok(namesFips(v.uri), v.why)
    assert.throws(() => parseFipsLink(v.uri), e => e.broken === true, v.why)
  }
})

test("kit vectors: not_fips is never read as a FIPS link", () => {
  for (const u of kit.not_fips) { assert.equal(namesFips(u), false, u); assert.equal(parseFipsLink(u), null, u) }
})

test("a FIPS link's relay= is never kept; a broken one with a relay never reaches it", async () => {
  const good = kit.valid.find(v => v.uri.includes("relay=") && v.port === 4846)
  const bp = await bunkerPointer(good.uri, LOCAL)
  assert.deepEqual(bp.relays, [`ws://${good.node}.fips:4846`])
  assert.equal(bp.pubkey, good.signer)
  for (const v of kit.broken.filter(v => v.uri.includes("relay="))) await assert.rejects(bunkerPointer(v.uri, LOCAL), /broken/)
})

test("an https page refuses a FIPS link without touching a relay", async () => {
  const good = kit.valid.find(v => v.port === 4846)
  assert.ok(fipsPageProblem({ protocol: "https:" }))
  assert.equal(fipsPageProblem(LOCAL), "")
  await assert.rejects(bunkerPointer(good.uri, { protocol: "https:" }), /localhost/)
})

test("mesh URLs are told apart from relays", () => {
  const n = kit.valid[2].node
  assert.ok(isFipsRelayUrl(fipsRelayUrl({ node: n, port: 4846 })))
  assert.ok(!isFipsRelayUrl("wss://relay.example.com"))
  assert.ok(!isFipsRelayUrl("ws://example.fips:4846"))
})

// ---- end to end: a fake NIP-46 signer behind a loopback relay ----

/** A minimal relay that also is the signer: answers kind 24133 requests for `userSk`, NIP-44 only. */
function fakeSignerRelay(signerSk, userSk, secret) {
  const wss = new WebSocketServer({ host: "127.0.0.1", port: 0 })
  const subs = new Map() // socket -> Map(subId -> filter)
  const seen = { connect: 0, requests: [] }
  const send = (ev) => { for (const [ws, m] of subs) for (const [id, f] of m) if ((f["#p"] ?? []).includes(ev.tags[0][1])) ws.send(JSON.stringify(["EVENT", id, ev])) }
  wss.on("connection", ws => {
    subs.set(ws, new Map())
    ws.on("close", () => subs.delete(ws))
    ws.on("message", raw => {
      const msg = JSON.parse(raw)
      if (msg[0] === "REQ") { subs.get(ws).set(msg[1], msg[2]); ws.send(JSON.stringify(["EOSE", msg[1]])); return }
      if (msg[0] === "CLOSE") { subs.get(ws).delete(msg[1]); return }
      if (msg[0] !== "EVENT") return
      const ev = msg[1]
      ws.send(JSON.stringify(["OK", ev.id, true, ""]))
      if (ev.kind !== 24133 || !verifyEvent(ev)) return
      const ck = nip44.getConversationKey(signerSk, ev.pubkey)
      const req = JSON.parse(nip44.decrypt(ev.content, ck))
      seen.requests.push(req.method)
      let result
      if (req.method === "connect") { seen.connect++; result = req.params[1] === secret ? secret : "ack" }
      else if (req.method === "get_public_key") result = getPublicKey(userSk)
      else if (req.method === "sign_event") result = JSON.stringify(finalizeEvent(JSON.parse(req.params[0]), userSk))
      else result = ""
      send(finalizeEvent({ kind: 24133, created_at: Math.floor(Date.now() / 1000), tags: [["p", ev.pubkey]], content: nip44.encrypt(JSON.stringify({ id: req.id, result }), ck) }, signerSk))
    })
  })
  return new Promise(r => wss.on("listening", () => r({ wss, port: wss.address().port, seen })))
}

/** A pool whose sockets record each URL dialed; a `.fips` host is this device's FIPS Node path, here the loopback signer. */
function poolVia(meshPort, dialed) {
  class MeshSocket extends WebSocket {
    constructor(url, ...rest) {
      dialed.push(String(url))
      const u = new URL(url)
      if (u.hostname.endsWith(".fips")) { u.hostname = "127.0.0.1"; u.port = String(meshPort) }
      super(u.href, ...rest)
    }
  }
  return new SimplePool({ websocketImplementation: MeshSocket })
}

const memKeyStore = () => { const m = new Map(); return { get: async k => m.get(k), add: async (k, v) => { if (m.has(k)) throw new Error("exists"); m.set(k, v) } } }

for (const kind of ["relay", "fips"]) {
  test(`a ${kind} bunker link signs in and signs`, async () => {
    setKeyStore(memKeyStore())
    globalThis.location = LOCAL
    const signerSk = generateSecretKey(), userSk = generateSecretKey()
    const signer = getPublicKey(signerSk)
    const { wss, port, seen } = await fakeSignerRelay(signerSk, userSk, "s1")
    const dialed = []
    const pool = poolVia(port, dialed)
    const node = kit.valid[2].node
    const link = kind === "relay"
      ? `bunker://${signer}?relay=ws://127.0.0.1:${port}&secret=s1`
      // A relay= beside it that must never be dialed.
      : `bunker://${signer}?relay=ws://127.0.0.1:1&fips=${node}&fips_port=4846&secret=s1`
    try {
      const { signer: s, session } = await bunkerSignIn(link, pool)
      assert.equal(session.pubkey, getPublicKey(userSk))
      assert.equal(session.bunker.secret, null)
      const ev = await s.signEvent({ kind: 1, created_at: 1, tags: [], content: "hi" })
      assert.ok(verifyEvent(ev))
      assert.deepEqual(seen.requests.slice(0, 2), ["connect", "get_public_key"])
      if (kind === "fips") {
        assert.deepEqual(session.bunker.relays, [`ws://${node}.fips:4846`])
        assert.ok(dialed.every(u => u.startsWith(`ws://${node}.fips:4846`)), `dialed ${dialed}`)
      } else {
        assert.deepEqual(session.bunker.relays, [`ws://127.0.0.1:${port}`])
      }
      s.close?.()
    } finally {
      pool.destroy?.()
      wss.close()
      delete globalThis.location
    }
  })
}
