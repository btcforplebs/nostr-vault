// Two-scan pairing rules (src/net/mesh-pairing.js, which a box's Add a device uses) against the fixtures iOS and Android read too
// (HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/MeshPairing, made by reference.py).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { createHash } from "node:crypto"
import * as P from "../src/net/mesh-pairing.js"
import { WORDS } from "../src/net/mesh-pairing-words.js"

const dir = new URL("../../HavenApp/MediaLogicTests/Tests/MediaLogicTests/Fixtures/MeshPairing/", import.meta.url)
const fx = name => JSON.parse(readFileSync(new URL(name, dir), "utf8"))
const payload = fx("payload-cases.json"), hello = fx("hello-cases.json"), words = fx("checkwords-cases.json")

test("the rule's constants are the fixtures'", () => {
  assert.equal(payload.rule.name_max, P.NAME_MAX)
  assert.deepEqual(payload.rule.roles, P.ROLES)
  assert.equal(hello.rule.hello_kind, P.HELLO_KIND)
  assert.equal(hello.rule.code_lifetime, P.CODE_LIFETIME)
  assert.equal(hello.rule.scan_window, P.SCAN_WINDOW)
  assert.equal(hello.rule.ack_window, P.ACK_WINDOW)
  assert.equal(hello.rule.hello_skew, P.HELLO_SKEW)
  assert.ok(payload.parse.length > 30 && hello.cases.length > 30)
})

for (const c of payload.parse) {
  test(`parse: ${c.name}`, () => {
    const r = P.parse(c.uri, c.own)
    if (c.expect.refusal) return assert.equal(r.refusal, c.expect.refusal)
    const e = c.expect.payload
    assert.deepEqual(r.ok, { mesh: e.mesh, meshHex: e.mesh_hex, name: e.name, role: e.role, owner: e.owner, ownerHex: e.owner_hex,
      ...(e.secret != null ? { secret: e.secret } : { echo: e.echo, bSecret: e.b_secret }) })
  })
}

for (const c of payload.build) {
  test(`build: ${c.name}`, () => {
    const uri = P.build(c.args)
    assert.equal(uri, c.expect)
    assert.ok(P.parse(uri).ok)
  })
}

test("owner and role checks", () => {
  for (const c of payload.owner) assert.equal(P.ownerCheck(c.owner, c.active, c.accounts), c.expect, c.name)
  for (const c of payload.role) assert.equal(P.roleCheck(c.npub, c.role, c.existing), c.expect, c.name)
})

test("texts read as on the apps", () => {
  for (const c of payload.texts) {
    if (c.kind === "confirm") assert.equal(P.roleConfirmText(c.role, c.name, c.setup), c.expect)
    else if (c.kind === "short") assert.equal(P.shortAddress(c.npub), c.expect)
    // The web's Your devices page has no Mesh settings (plan NV_V35_DEVICES_DASHBOARD_FLOW §3): that one line points
    // there until the apps' own Devices pages change the shared words.
    else assert.equal(P.refusalText(c.code, { accountName: c.account_name ?? "", role: c.role ?? "" }), c.expect.replace("Remove it in Mesh settings first.", "Remove it under Vault Mesh first."), c.code)
  }
})

test("hello and ack builders", () => {
  for (const b of hello.builders) {
    const got = b.kind === "ack" ? P.ackJson(b.args.d, b.args.w) : P.helloJson(b.args)
    assert.equal(got, b.expect)
  }
})

test("check words and ack digest", async () => {
  const file = readFileSync(new URL("words.txt", dir))
  assert.equal(createHash("sha256").update(file).digest("hex"), words.rule.list_sha256)
  assert.deepEqual(WORDS, file.toString("utf8").split("\n").filter(Boolean))
  assert.equal(WORDS.length, 2048)
  for (const c of words.cases) {
    assert.deepEqual(await P.checkWords(c.a, c.b, c.secret), c.words)
    assert.equal(await P.ackDigest(c.secret, c.a, c.b), c.ack_digest)
    assert.equal(await P.ackDigest(c.secret, c.a, c.b, c.b_secret), c.ack_digest_scan)
  }
})

test("a new secret is fresh and readable", () => {
  const a = P.newSecret()
  assert.notEqual(a, P.newSecret())
  assert.ok(P.secretBytes(a))
  assert.equal(a.length, 22)
})
