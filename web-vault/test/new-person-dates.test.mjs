// The dates on a new person's first events (screens/new-person/StartStep.jsx): a list the same key saved anywhere else has
// to win, whatever this computer's clock said when the key was made, and also when the steps are finished twice from a
// copied home folder. Throwaway keys; no relay is reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { standInApp } from "./support/app-signer.mjs"
import { setAppChannel } from "../src/signer/app-channel.js"
import { appSigner } from "../src/signer/app.js"
import { newPerson } from "../src/net/new-person.js"
import { NEW_ACCOUNT_RELAYS } from "../src/net/new-account.js"
const { StartStep } = await import("../src/screens/new-person/StartStep.jsx")
const now = () => Math.floor(Date.now() / 1000), DAY = 86400
const sk = generateSecretKey(), ME = getPublicKey(sk), session = { method: "app", pubkey: ME }, other = getPublicKey(generateSecretKey())
afterEach(() => { setAppChannel(null); localStorage.clear() })
/** NIP-01: newest wins; on the same second, the lowest id. */
const winner = (a, b) => a.created_at !== b.created_at ? (a.created_at > b.created_at ? a : b) : (a.id < b.id ? a : b)
async function finish(at, existing = Promise.resolve(false), during, follows = [ME]) {
  localStorage.clear(); const app = standInApp({ keys: [sk] }); app.made.set(ME, at)
  const got = [], person = await newPerson(session, { look: () => existing })
  if (!person) return null
  const c = await draw(StartStep, { session, signer: appSigner(ME), person, set: () => {}, send: () => {}, onDone: e => got.push(e), choices: { name: "Ada", photo: null, picture: null, follows, relays: NEW_ACCOUNT_RELAYS } })
  await c.press("Start Exploring"); await during?.(); await settle(8); c.unmount()
  return got[0]
}
const phone = at => finalizeEvent({ kind: 3, created_at: at, content: "", tags: [["p", other]] }, sk)
const keeps = async (madeAt, savedAt) => { const evs = await finish(madeAt), saved = phone(savedAt); return !evs || winner(saved, evs.find(e => e.kind === 3)) === saved }

test("right clock: a phone's list saved a minute after the key wins", async () => assert.ok(await keeps(now() - 3600, now() - 3540)))
test("clock was behind when the key was made: phone's list wins", async () => assert.ok(await keeps(now() - 3 * DAY, now() - 60)))
test("clock was a day ahead when the key was made, since put right: phone's list wins", async () => {
  // made really 25 h ago, stamped 1 h ago; the phone saved its list 20 h ago
  assert.ok(await keeps(now() - 3600, now() - 20 * 3600))
})
test("same key finished twice (a copied or restored home folder): the first list is kept", async () => {
  const at = now() - 3600; let lost = 0
  for (let i = 0; i < 6; i++) {
    const first = (await finish(at, undefined, undefined, [getPublicKey(generateSecretKey())])).find(e => e.kind === 3)
    localStorage.clear(); const second = (await new Promise(r => setTimeout(r, 1100)).then(() => finish(at))).find(e => e.kind === 3)
    assert.notEqual(first.id, second.id); if (winner(first, second) !== first) lost++
  }
  assert.equal(lost, 0, `${lost} of 6 replaced`)
})
test("a relay that answers late, after Start was pressed: nothing is signed", async () => {
  let say; const p = new Promise(r => { say = r })
  assert.equal(await finish(now(), p, async () => { await settle(3); say(true) }), null)
})
