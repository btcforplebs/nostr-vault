// The real haven.wasm under node (Haven picks its memstore there), driven through the same client the page uses.
// Skipped until tools/build-haven-wasm.sh has been run.
import { test, after } from "node:test"
import assert from "node:assert/strict"
import { existsSync, readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { npubEncode } from "nostr-tools/nip19"
import { wrap } from "../src/haven/haven.js"
import { HavenClient } from "../src/haven/client.js"

const WASM = new URL("../public/haven.wasm", import.meta.url)
const SHIM = new URL("../src/haven/wasm_exec.js", import.meta.url)
const built = existsSync(WASM) && existsSync(SHIM)
const note = (sk, content) => finalizeEvent({ kind: 1, created_at: Math.floor(Date.now() / 1000), tags: [], content }, sk)

let haven
// The Go runtime keeps node's event loop alive after havenStop; end the file's process once its tests are done.
after(() => { if (haven) setImmediate(() => process.exit(process.exitCode ?? 0)) })
async function boot() {
  if (haven) return haven
  await import(SHIM.href)
  const go = new globalThis.Go()
  const { instance } = await WebAssembly.instantiate(readFileSync(WASM), go.importObject)
  go.run(instance)
  for (let i = 0; typeof globalThis.havenStart !== "function"; i++) {
    if (i > 3000) throw new Error("entry point never registered")
    await new Promise(r => setTimeout(r, 10))
  }
  return (haven = wrap(globalThis))
}

test("real Haven: outbox takes the owner's note, refuses a stranger's, serves REQ", { skip: !built && "public/haven.wasm not built" }, async () => {
  const owner = generateSecretKey(), stranger = generateSecretKey()
  const h = await boot()
  const t0 = Date.now()
  await h.start({ ownerNpub: npubEncode(getPublicKey(owner)) })
  console.log(`havenStart ${Date.now() - t0} ms`)
  const c = new HavenClient(h.conn("page", { mode: "nip01", route: "/" }))
  const a = note(owner, "owner note")
  assert.equal((await c.event(a)).ok, true)
  const x = await c.event(note(stranger, "stranger note"))
  assert.equal(x.ok, false, "stranger's note must be refused on the outbox")
  console.log("stranger refused:", x.message)
  assert.equal((await c.event({ ...note(owner, "y"), sig: "00".repeat(64) })).ok, false, "bad signature refused")
  assert.deepEqual((await c.query({ ids: [a.id] })).map(e => e.id), [a.id])
  c.close()
  await h.stop()
})

test("real Haven: a stream reports buffered() and closes on a line over the Go cap", { skip: !built && "public/haven.wasm not built" }, async () => {
  const h = await boot()
  await h.start({ ownerNpub: npubEncode(getPublicKey(generateSecretKey())) })
  const s = h.conn("cap", { mode: "nip01", route: "/" })
  assert.equal(typeof s.buffered, "function", "the page's read backpressure needs buffered()")
  assert.equal(typeof s.buffered(), "number")
  const closed = new Promise(r => s.onClose(r))
  s.write(new Uint8Array(300_000).fill(0x61))
  assert.equal(s.buffered(), 300_000, "an unterminated line counts as buffered")
  s.write(new Uint8Array(300_000).fill(0x61))
  assert.equal(await closed, "line too long")
  assert.equal(s.buffered(), 0)
  await h.stop()
})

// The web Vault tab keeps what others sent the user in /inbox. The inbox asks a writer to AUTH before it takes an
// event (MustNotBeBlacklistedToPost), and the client used to answer AUTH for reads only, so every write was refused
// and each visit started empty.
test("real Haven: /inbox keeps others' replies, likes, zaps and follow lists once the page's stream AUTHs", { skip: !built && "public/haven.wasm not built" }, async () => {
  const { makeAuthEvent } = await import("nostr-tools/nip42")
  const owner = generateSecretKey(), device = generateSecretKey(), stranger = generateSecretKey()
  const me = getPublicKey(owner)
  const h = await boot()
  await h.start({ ownerNpub: npubEncode(me), whitelist: [npubEncode(getPublicKey(device))], env: { RELAY_URL: "vault.local" }, storePrefix: "inbox-auth" })
  const auth = ch => finalizeEvent(makeAuthEvent("wss://vault.local/inbox", ch), device)
  const c = new HavenClient(h.conn("ui-inbox", { mode: "nip01", route: "/inbox", owner: true }), { auth })
  const now = Math.floor(Date.now() / 1000), mine = note(owner, "mine")
  const ev = (kind, tags, content = "") => finalizeEvent({ kind, created_at: now, tags, content }, stranger)
  const sent = [ev(1, [["e", mine.id], ["p", me]], "a reply"), ev(7, [["e", mine.id], ["p", me]], "+"), ev(9735, [["e", mine.id], ["p", me]]), ev(3, [["p", me]])]
  for (const e of sent) assert.deepEqual(await c.event(e), { ok: true, message: "" }, `kind ${e.kind} kept`)
  assert.equal((await c.query({ kinds: [1, 3, 7, 9735], "#p": [me] })).length, 4)
  c.close()
  const anon = new HavenClient(h.conn("no-auth", { mode: "nip01", route: "/inbox", owner: true }))
  assert.match((await anon.event(ev(1, [["p", me]], "x"))).message, /^auth-required/, "no auth callback: refused, not retried")
  anon.close()
  await h.stop()
})
