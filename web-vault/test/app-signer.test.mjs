// Signing with a key the Linux app keeps (session method "app"), against a stand-in that answers as
// src/signer/APP_SIGNER.md says. Every key here is made by the test.
import "./support/no-network.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { finalizeEvent, generateSecretKey, getPublicKey, verifyEvent } from "nostr-tools/pure"
import { encrypt as lock } from "nostr-tools/nip49"
import { nsecEncode } from "nostr-tools/nip19"
import { standInApp } from "./support/app-signer.mjs"
import { appHello, setAppChannel } from "../src/signer/app-channel.js"
import { appSigner, appSignIn, backUpKey, checkAppAccount, moveKeyToApp, unusedKeys, wholeEvents } from "../src/signer/app.js"
import { signerFor } from "../src/signer/index.js"
import { switchAccount } from "../src/signer/accounts.js"
import { loadAccounts, loadSession, rememberAccount, saveSession } from "../src/session.js"
import { cryptoFor } from "../src/net/dms.js"
import { decrypterFor } from "../src/net/blocks.js"
import { timedSigner } from "../src/net/in-turn.js"
import { publishFollowList } from "../src/net/follows.js"
import { followFailure } from "../src/net/follow-failure.js"

const storage = () => { const m = new Map(); return { m, get length() { return m.size }, key: i => [...m.keys()][i] ?? null, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const sk = generateSecretKey(), me = getPublicKey(sk), otherSk = generateSecretKey(), other = getPublicKey(otherSk)
const at = () => Math.floor(Date.now() / 1000)
const post = (more = {}) => ({ kind: 1, created_at: at(), tags: [], content: "hello", ...more })
afterEach(() => setAppChannel(null))

test("with no app nothing is asked, and nothing can be signed", async () => {
  const target = new EventTarget(); let asked = 0
  target.addEventListener("nv-signer-ask", () => asked++)
  setAppChannel({ target: () => target }) // its own check: not a box build, not the app's window
  assert.equal(await appHello(), null)
  await assert.rejects(appSigner(me).signEvent(post()), { appCode: "no_answer", unreachable: true })
  assert.equal(asked, 0)
})

test("an app that doesn't answer, or an older one, is no app", async () => {
  setAppChannel({ here: () => true, target: () => new EventTarget(), helloMs: 10 })
  assert.equal(await appHello(), null)
})

test("sign: only the event's own four fields and the account go to the app; the answer is the signed event", async () => {
  const app = standInApp({ keys: [sk] })
  const event = await signerFor({ method: "app", pubkey: me }).signEvent({ ...post(), extra: "x" })
  assert.ok(verifyEvent(event) && event.pubkey === me)
  const q = app.asked[0]
  assert.deepEqual(Object.keys(q).sort(), ["event", "id", "op", "pubkey", "tapped", "v"])
  assert.deepEqual(Object.keys(q.event).sort(), ["content", "created_at", "kind", "tags"])
  assert.match(q.id, /^[0-9a-f]{32}$/)
})

test("a secret key never goes to the app", async () => {
  const app = standInApp({ keys: [sk] })
  await assert.rejects(appSigner(me).signEvent(post({ content: nsecEncode(otherSk) })))
  assert.deepEqual(app.asked, [])
})

test("messages and the block list open through the app, both schemes", async () => {
  standInApp({ keys: [sk, otherSk] })
  const session = { method: "app", pubkey: me }, signer = signerFor(session)
  const crypto = cryptoFor(session, { signer }), theirs = appSigner(other).crypto
  assert.equal(await theirs.decrypt(me, await crypto.encrypt(other, "hi")), "hi")
  assert.equal(await crypto.decrypt04(other, await theirs.encrypt04(me, "old")), "old")
  const { decrypt } = await decrypterFor(session, { signer })
  assert.equal(await decrypt(await crypto.encrypt(me, "[]")), "[]")
  assert.equal(await decrypt(await crypto.encrypt04(me, "[]")), "[]")
})

test("each error is the page's own sentence; one nobody answered is told apart from a no", async () => {
  const app = standInApp({ keys: [sk] })
  const failing = async code => { app.says.sign = () => { throw app.no(code) }; return appSigner(me).signEvent(post()).then(() => assert.fail(), e => e) }
  for (const code of ["secret_key", "mesh", "no_server", "unclear_login", "wrong_date", "bad_request", "declined", "no_key", "locked", "signer_gone", "wrong_place", "internal"]) {
    const e = await failing(code)
    assert.ok(e.fixed && e.message.length > 20, code)
    assert.equal(!!e.unreachable, ["locked", "signer_gone"].includes(code), code)
  }
  assert.equal((await failing("<b>made up</b>")).message, (await failing("internal")).message, "nothing the app writes is shown")
  assert.equal((await failing("constructor")).appCode, "internal")
})

test("every code and request the page knows is in APP_SIGNER.md", () => {
  const doc = readFileSync(new URL("../src/signer/APP_SIGNER.md", import.meta.url), "utf8")
  const js = readFileSync(new URL("../src/signer/app-channel.js", import.meta.url), "utf8")
  const codes = [...js.split("const WORDS = {")[1].split("\n}")[0].matchAll(/^  (\w+):/gm)].map(m => m[1]).filter(c => !["no_answer", "closed"].includes(c))
  for (const c of [...codes, ...Object.keys(standInApp().does), "stop"]) assert.ok(doc.includes(`\`${c}\``), c)
})

test("closing the signer, or stopping one send, tells the app to close its question; a late answer is dropped", async () => {
  const app = standInApp({ keys: [sk], says: { sign: () => new Promise(() => {}) } })
  const signer = appSigner(me), stop = new AbortController()
  const one = signer.signEvent(post(), { signal: stop.signal }), two = signer.signEvent(post())
  stop.abort()
  await assert.rejects(one, { appCode: "closed" })
  assert.deepEqual(app.asked.at(-1).stop, app.asked[0].id)
  signer.close()
  await assert.rejects(two, { appCode: "closed" })
  assert.equal(app.asked.at(-1).stop, app.asked[1].id)
  await assert.rejects(signer.signEvent(post()), { appCode: "closed" })
  assert.equal(app.ops().filter(o => o === "sign").length, 2, "a closed signer asks nothing")
})

test("a request nobody answers ends by itself", async () => {
  const app = standInApp({ keys: [sk], says: { sign: () => new Promise(() => {}) }, answerMs: 20 })
  await assert.rejects(appSigner(me).signEvent(post()), { appCode: "no_answer", unreachable: true })
  assert.equal(app.ops().at(-1), "stop")
})

test("a list change waits for the app's question longer than an extension's minute", async t => {
  const app = standInApp({ keys: [sk] })
  let yes
  app.says.sign = q => new Promise(r => { yes = () => r(app.does.sign(q)) })
  t.mock.timers.enable({ apis: ["setTimeout"] })
  const signed = timedSigner(appSigner(me)).signEvent(post({ kind: 3 }))
  await new Promise(r => setImmediate(r))
  t.mock.timers.tick(4 * 60_000)
  yes()
  assert.ok(verifyEvent(await signed))
})

test("a list dated ahead: the reason and the date, on the follow button too; a post with a wrong clock says the clock", async () => {
  const app = standInApp({ keys: [sk], says: { sign: () => { throw app.no("wrong_date") } } })
  const ahead = at() + 86_400 * 40, list = post({ kind: 3, created_at: ahead, content: "", tags: [["p", other]] })
  const e = await appSigner(me).signEvent(list).then(() => assert.fail(), x => x)
  assert.match(e.message, /^Not saved: the version you have now is dated ahead, .+ can't be saved until then\..+Nothing was changed\.$/)
  assert.ok(e.message.includes(String(new Date(ahead * 1000).getFullYear())))
  const f = await publishFollowList({ signer: timedSigner(appSigner(me)), pubkey: me, template: list, writeRelays: [] }).then(() => assert.fail(), x => x)
  assert.equal(followFailure(f.code, { detail: f.message }), `Couldn't follow. ${e.message}`)
  for (const kind of [0, 10000, 10002, 10063, 30078]) assert.match((await appSigner(me).signEvent({ ...list, kind }).catch(x => x)).message, /dated ahead/, kind)
  assert.match((await appSigner(me).signEvent(post()).catch(x => x)).message, /clock looks wrong/)
})

test("a deletion carries the whole events it names, and only those", async () => {
  const app = standInApp({ keys: [sk] })
  const like = finalizeEvent(post({ kind: 7, content: "+" }), sk), another = finalizeEvent(post(), sk)
  const del = { kind: 5, created_at: at(), content: "", tags: [["e", like.id], ["k", "7"]] }
  await appSigner(me).signEvent(del, { deleted: [like, another, { ...like, tags: [[7]] }, { id: like.id, kind: 7 }] })
  const { kind, created_at, tags, content } = like
  assert.deepEqual(app.asked[0].deleted, [{ kind, created_at, tags, content }])
  await appSigner(me).signEvent(del)
  assert.deepEqual(app.asked[1].deleted, [])
  await appSigner(me).signEvent(post(), { deleted: [like] })
  assert.ok(!("deleted" in app.asked[2]), "only on a deletion")
  assert.deepEqual(wholeEvents(undefined, del.tags), [])
})

test("adding a key: the app's window does it, the page keeps only whose it is; closing it changes nothing", async () => {
  const app = standInApp({ says: { add: () => ({ pubkey: app.put(sk) }) } }), s = storage()
  const got = await appSignIn()
  assert.deepEqual(got.session, { method: "app", pubkey: me })
  saveSession(got.session, s)
  assert.deepEqual(loadAccounts(s), [{ method: "app", pubkey: me }])
  assert.ok(verifyEvent(await got.signer.signEvent(post())))
  delete app.says.add
  assert.equal(await appSignIn(), null)
  app.says.add = () => ({ pubkey: "not a key" })
  await assert.rejects(appSignIn())
})

test("back up opens in the app; closed is not an error", async () => {
  const app = standInApp({ keys: [sk] })
  assert.equal(await backUpKey(me), true)
  assert.deepEqual(app.asked[0].pubkey, me)
  app.says.backup = () => { throw app.no("cancelled") }
  assert.equal(await backUpKey(me), false)
})

test("keys the app has that this page can't sign with are offered; a read-only account's is", () => {
  assert.deepEqual(unusedKeys([me, other], [{ method: "app", pubkey: me }]), [other])
  assert.deepEqual(unusedKeys([me], [{ method: "readonly", pubkey: me }]), [me])
})

test("switching to an account whose key is gone, or with no app, stops before anything does", async () => {
  const app = standInApp({ keys: [sk] }), s = storage()
  saveSession({ method: "app", pubkey: me }, s); rememberAccount({ method: "app", pubkey: other }, s)
  let stopped = 0
  const go = () => switchAccount({ account: { method: "app", pubkey: other }, vault: { haven: { stop: async () => { stopped++ } } }, storage: s, reload: () => {} })
  await assert.rejects(go(), { appCode: "no_key" })
  app.leave()
  await assert.rejects(go(), { appCode: "no_answer" })
  assert.equal(stopped, 0); assert.equal(loadSession(s).pubkey, me)
  await assert.rejects(checkAppAccount({ pubkey: me }))
})

test("a 3.3.3 key moves into the app: the locked key goes over, then this browser's copies go; the rest stays", async () => {
  const app = standInApp(), s = storage(), ncryptsec = lock(sk, "throwaway", 4)
  app.password = "throwaway"
  const old = { method: "local", pubkey: me, ncryptsec, skSealed: "sealed-bytes" }
  saveSession(old, s); rememberAccount({ method: "nip07", pubkey: other }, s); s.setItem(`nv-drafts:${me}`, "a draft"); s.setItem("nv-feed", "x")
  const before = JSON.stringify([...s.m])
  const same = why => assert.equal(JSON.stringify([...s.m]), before, why)

  for (const says of [() => { throw app.no("cancelled") }, () => { throw app.no("internal") }, () => ({ pubkey: other }), () => ({})]) {
    app.says.move = says
    const r = await moveKeyToApp(old, s).catch(e => e)
    assert.notEqual(r, true); same(String(r))
  }
  delete app.says.move
  assert.equal(await moveKeyToApp(old, s), true)
  assert.deepEqual(app.asked.at(-1).ncryptsec, ncryptsec)
  assert.ok(!JSON.stringify(app.asked).includes(Buffer.from(sk).toString("hex")), "never the plain key")
  assert.deepEqual(loadSession(s), { method: "app", pubkey: me })
  assert.deepEqual(loadAccounts(s), [{ method: "app", pubkey: me }, { method: "nip07", pubkey: other }])
  assert.doesNotMatch([...s.m.values()].join("\n"), /ncryptsec|sealed-bytes/)
  assert.equal(s.getItem(`nv-drafts:${me}`), "a draft"); assert.equal(s.getItem("nv-feed"), "x")
})

test("a move that ends after another window changed the account leaves that change alone", async () => {
  const app = standInApp(), s = storage(), old = { method: "local", pubkey: me, ncryptsec: lock(sk, "throwaway", 4) }
  saveSession(old, s)
  app.says.move = () => { saveSession({ method: "nip07", pubkey: other }, s); return { pubkey: me } }
  await assert.rejects(moveKeyToApp(old, s), /changed in another window/)
  assert.equal(loadSession(s).pubkey, other)
})
