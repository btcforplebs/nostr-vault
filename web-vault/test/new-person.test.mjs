// What someone brand new sees after the Linux app makes their key (net/new-person.js, screens/new-person), drawn with
// the stand-in app. The rule: only a key the app says it just made. An account that was brought in never sees these
// screens, even when no relay answers, and nothing signed here can replace a list saved later. Throwaway keys; no relay
// is reached: every socket fails.
import { dialed } from "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test, { afterEach } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { h } from "preact"
import { generateSecretKey, getPublicKey, verifyEvent } from "nostr-tools/pure"
import { nsecEncode } from "nostr-tools/nip19"
import { standInApp } from "./support/app-signer.mjs"
import { setAppChannel } from "../src/signer/app-channel.js"
import { appSigner } from "../src/signer/app.js"
import { NEW_FOR_S, endNewPerson, loadProgress, mayBeNew, newPerson, saveProgress } from "../src/net/new-person.js"
import { NEW_ACCOUNT_RELAYS, newAccountTemplates, starterPacks } from "../src/net/new-account.js"
import { accountKeys } from "../src/haven/vault.js"
import { keepSending, loadPending, _reset } from "../src/net/first-publish.js"
import { useNewPerson } from "../src/components/useNewPerson.js"
const { NewPersonScreen } = await import("../src/screens/new-person/NewPersonScreen.jsx")
const { StartStep } = await import("../src/screens/new-person/StartStep.jsx")
const { tourOwed } = await import("../src/net/first-run.js")

const now = () => Math.floor(Date.now() / 1000)
const sk = generateSecretKey(), ME = getPublicKey(sk), session = { method: "app", pubkey: ME }
const PIXEL = "data:image/jpeg;base64,/9j/2Q=="
const silent = () => new Promise(() => {}) // relays that never answer
const nothing = async () => false
const send = (pk, events, o) => keepSending(pk, events, { ...o, publish: () => [silent()] }) // kept, and no relay answers
afterEach(() => { setAppChannel(null); localStorage.clear(); _reset() })

/** The part of main.jsx that decides, on its own: what is drawn, and what the vault would start with. */
function Page({ session, out }) {
  const [person, leave] = useNewPerson(session)
  if (person === undefined) return h("p", null, "asking")
  if (person) return h(NewPersonScreen, { session, signer: appSigner(session.pubkey), person, send, onDone: events => { out.events = events; leave() } })
  return h("p", null, "the app")
}
const open = async (s = session) => { const out = {}, c = await draw(Page, { session: s, out }); for (let i = 0; i < 10 && c.text() === "asking"; i++) await settle(1); return { c, out } }
const title = c => c.root.all(n => n.localName === "h1")[0]?.textContent
const boxes = c => c.root.all(n => n.localName === "input" && n.on.change)

test("an existing account never sees these screens, even with every relay silent and nothing found for it", async () => {
  const asked = dialed.length
  const app = standInApp({ keys: [sk] }) // brought in: the app has the key and doesn't say it made it
  let looked = 0
  assert.equal(await newPerson(session, { look: () => { looked++; return silent() } }), null)
  assert.equal(looked, 0, "no relay is even asked: what they say or don't say decides nothing")
  localStorage.clear()
  const { c, out } = await open()
  assert.equal(c.text(), "the app")
  assert.deepEqual([out.events, app.ops().includes("sign"), dialed.length - asked], [undefined, false, 0])
  c.unmount()
})

test("nor does one whose app says anything less than 'I made this key, then'", async () => {
  const other = getPublicKey(generateSecretKey()), t = now()
  const says = { "another key": [{ pubkey: other, at: t }], "no time": [{ pubkey: ME }], "a word for a time": [{ pubkey: ME, at: "today" }], "a list of keys": [ME],
    "not a list": { [ME]: t }, yes: true, "made next week": [{ pubkey: ME, at: t + 7 * 86400 }], "made too long ago": [{ pubkey: ME, at: t - NEW_FOR_S }] }
  for (const [name, made] of Object.entries(says)) {
    standInApp({ keys: [sk], says: { hello: () => ({ keys: [ME], made }) } })
    assert.equal(await newPerson(session, { look: silent }), null, name)
    localStorage.clear()
  }
  standInApp({ keys: [], says: { hello: () => ({ keys: [], made: [{ pubkey: ME, at: t }] }) } })
  assert.equal(await newPerson(session, { look: silent }), null, "a key the app no longer has")
})

test("no app, an app that doesn't answer, and every other way to sign in: nothing is asked and nothing new shows", async () => {
  assert.equal(await newPerson(session), null, "no app")
  for (const method of ["nip07", "nip46", "readonly", "local"]) {
    const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
    assert.equal(await newPerson({ method, pubkey: ME }), null, method)
    assert.deepEqual(app.asked, [], method)
    const { c } = await open({ method, pubkey: ME }); assert.equal(c.text(), "the app"); c.unmount()
  }
  standInApp({ keys: [sk], says: { hello: silent } })
  assert.equal(await newPerson(session, { look: nothing }), null)
  assert.equal(mayBeNew(session), true, "not known isn't no: it is asked again next time")
})

test("a key the app just made: three steps, and what was picked is signed, dated at least a day before the key", async () => {
  const app = standInApp({ keys: [sk] }), at = now() - 3600
  app.made.set(ME, at)
  const { c, out } = await open()
  assert.equal(title(c), "Your Profile")
  assert.equal(c.root.all(n => n.localName === "input" && n.type === "password").length, 0)
  await c.type(c.root.all(n => n.placeholder === "Your name")[0] ?? c.root.all(n => n.localName === "input").at(-1), "Ada")
  await c.press("Continue")
  assert.equal(title(c), "Fill Your Feed")
  await c.press(/^Continue with \d+ people$/)
  assert.match(title(c), /shared through these servers/)
  await c.press("Continue")
  assert.match(c.text(), /Your profile, Ada, is published/)
  assert.equal(app.ops().includes("sign"), false, "nothing is signed before the last step")
  await c.press("Start Exploring"); await settle(8)
  assert.equal(c.text(), "the app")
  assert.deepEqual(out.events.map(e => e.kind), [10002, 10050, 0, 3])
  const dates = [...new Set(out.events.map(e => e.created_at))]
  assert.equal(dates.length, 1); assert.ok(dates[0] <= at - 86400 && dates[0] > at - 86400 - 3700, "a day before the key, and the hour since it was made")
  assert.ok(out.events.every(e => e.pubkey === ME && verifyEvent({ ...e })))
  assert.equal(JSON.parse(out.events[2].content).name, "Ada")
  assert.deepEqual(out.events[3].tags.map(t => t[1]).sort(), starterPacks().filter(p => p.on).flatMap(p => p.accounts.map(a => a.pubkey)).filter((x, i, l) => l.indexOf(x) === i).sort())
  assert.equal(loadPending(ME).events.length, 4, "kept until a relay takes them")
  assert.equal(app.made.has(ME), false, "the app says it no longer")
  c.unmount()
  const again = await open(); assert.equal(again.c.text(), "the app", "never twice"); again.c.unmount()
  localStorage.clear() // this page forgot everything: the app's word is enough
  const bare = await open(); assert.equal(bare.c.text(), "the app", "nor after the page's own data is lost"); bare.c.unmount()
})

test("the first events carry the date they are given", () => {
  const at = now() - 86400
  for (const t of newAccountTemplates({ name: "Ada", follows: [ME], relays: NEW_ACCOUNT_RELAYS, at })) assert.equal(t.created_at, at)
})

test("name and photo, and relays, can be skipped: only their own events are left out", async () => {
  const run = async skips => {
    localStorage.clear(); _reset()
    const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
    const { c, out } = await open()
    if (!skips.includes(0)) await c.type(c.root.all(n => n.localName === "input").at(-1), "Ada")
    for (let i = 0; i < 3; i++) await c.press(skips.includes(i) ? "Skip for Now" : /^Continue/)
    const said = c.text()
    await c.press("Start Exploring"); await settle(8); c.unmount()
    return [out.events.map(e => e.kind), said]
  }
  assert.deepEqual((await run([0]))[0], [10002, 10050, 3])
  assert.deepEqual((await run([2]))[0], [0, 3])
  const [kinds, said] = await run([0, 2])
  assert.deepEqual(kinds, [3])
  assert.match(said, /no name or photo yet.*You follow \d+ people.*haven't picked servers/s)
})

test("5 people to follow are required: no skip, and Continue stays off with fewer", async () => {
  const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
  const { c } = await open()
  await c.press("Skip for Now")
  assert.equal(title(c), "Fill Your Feed")
  assert.ok(!c.button(/skip/i)); assert.doesNotMatch(c.text(), /skip/i)
  const rows = () => boxes(c).filter(n => /^Follow (?!everyone)/.test(n.attributes["aria-label"]))
  const picked = () => Number(/(\d+)(?: of 5)? picked/.exec(c.text())[1])
  for (let i = 0; picked() > 4; i++) await c.fire(rows()[i], "change")
  const more = c.button("Pick 1 more")
  assert.equal(more.disabled, true)
  await c.fire(more, "click") // a click that gets through anyway
  assert.equal(title(c), "Fill Your Feed")
  await c.fire(rows()[0], "change")
  assert.equal(title(c), "Fill Your Feed", "the fifth only turns Continue on")
  await c.press("Continue with 5 people")
  assert.match(title(c), /shared through these servers/)
  c.unmount()
})

test("saved progress never gets anyone past the follows step with fewer than 5", async () => {
  const all = [...new Set(starterPacks().flatMap(p => p.accounts.map(a => a.pubkey)))], junk = Array(9).fill(0).map((_, i) => String(i).repeat(64))
  const kept = { "none": [], "four": all.slice(0, 4), "one five times": Array(5).fill(all[0]), "people it doesn't offer": [...all.slice(0, 4), ...junk] }
  for (const step of ["relays", "start"]) for (const [name, picked] of Object.entries(kept)) {
    const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
    localStorage.setItem(`nv-new-person:${ME}`, JSON.stringify({ step, picked, skipped: { follows: true } }))
    const { c } = await open()
    assert.equal(title(c), "Fill Your Feed", `${name}, kept on ${step}`)
    c.unmount(); localStorage.clear()
  }
  const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
  saveProgress(ME, { step: "start", name: "", relays: [], picked: all.slice(0, 5), skipped: {} })
  const { c } = await open(); assert.equal(title(c), "Welcome to Nostr!"); c.unmount()
})

test("closed halfway: the next open is on the same step with everything kept, and sign-out forgets it", async () => {
  const app = standInApp({ keys: [sk] }); app.made.set(ME, now() - 60)
  const first = await open()
  await first.c.type(first.c.root.all(n => n.localName === "input").at(-1), "Ada")
  await first.c.press("Continue")
  const count = () => Number(/(\d+) picked/.exec(first.c.text())[1]), before = count()
  await first.c.fire(boxes(first.c)[1], "change")
  assert.equal(count(), before - 1)
  first.c.unmount()

  const { c, out } = await open()
  assert.equal(title(c), "Fill Your Feed")
  assert.ok(c.button(`Continue with ${before - 1} people`), "the person dropped is still dropped")
  await c.press("‹ Back")
  assert.equal(c.root.all(n => n.localName === "input").at(-1).value, "Ada")
  await c.press("Continue"); await c.press(/^Continue/); await c.press("Continue"); await c.press("Start Exploring"); await settle(8)
  assert.equal(out.events.find(e => e.kind === 3).tags.length, before - 1)
  assert.deepEqual(accountKeys(ME, localStorage).filter(k => k.startsWith("nv-new-person")), [`nv-new-person:${ME}`])
  c.unmount()
})

test("a relay that has something for the key ends the steps, and nothing is signed", async () => {
  const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
  const person = await newPerson(session, { look: async () => true }), got = []
  const c = await draw(StartStep, { session, signer: appSigner(ME), person, set: () => {}, onDone: e => got.push(e), choices: { name: "Ada", photo: null, picture: null, follows: [ME], relays: NEW_ACCOUNT_RELAYS } })
  await c.press("Start Exploring"); await settle()
  assert.deepEqual(got, [null])
  assert.equal(app.ops().includes("sign"), false)
  assert.equal(mayBeNew(session), false)
  assert.equal(tourOwed(ME), false, "an account a relay already knew is owed no tour")
  c.unmount()
})

test("the last step: a photo no server takes is said, a locked key changes nothing, and trying again works", async () => {
  const app = standInApp({ keys: [sk], says: { sign: () => { throw app.no("locked") } } }); app.made.set(ME, now())
  const sets = [], got = [], sent = []
  const choices = { name: "Ada", photo: PIXEL, picture: null, follows: [], relays: [] }
  const props = { session, signer: appSigner(ME), person: { at: now(), existing: Promise.resolve(false) }, set: s => sets.push(s), onDone: e => got.push(e), send: (...a) => sent.push(a), choices }
  const c = await draw(StartStep, { ...props, upload: async () => { throw new Error("refused") } })
  await c.press("Start Exploring"); await settle()
  assert.match(c.text(), /photo couldn't be uploaded, so it was left out/)
  assert.deepEqual([sets, got, sent], [[{ photo: null }], [], []])

  let file
  await c.again({ ...props, upload: async f => { file = f; return { url: "https://media.example/a.jpg" } } })
  await c.press("Start Exploring"); await settle()
  assert.match(c.text(), /key is locked/)
  assert.deepEqual([file.type, file.size, sets.at(-1)], ["image/jpeg", 4, { picture: "https://media.example/a.jpg" }])
  assert.deepEqual([got, sent, app.made.has(ME)], [[], [], true], "still to finish")
  assert.equal(tourOwed(ME), false, "no tour owed until the steps finish")

  delete app.says.sign
  await c.again({ ...props, choices: { ...choices, picture: "https://media.example/a.jpg" }, upload: () => assert.fail("not uploaded twice") })
  await c.press("Start Exploring"); await settle()
  assert.deepEqual(got[0].map(e => JSON.parse(e.content).picture), ["https://media.example/a.jpg"])
  assert.deepEqual(sent[0][2].relays, NEW_ACCOUNT_RELAYS, "relays skipped: sent to the usual ones, but no list is made")
  assert.equal(tourOwed(ME), true, "finished: the tour is owed from here, also after a reload (net/first-run.js)")
  c.unmount()
})

test("a secret key pasted as the name holds Continue and is never kept", async () => {
  const app = standInApp({ keys: [sk] }); app.made.set(ME, now())
  const { c } = await open()
  await c.type(c.root.all(n => n.localName === "input").at(-1), nsecEncode(generateSecretKey()))
  assert.equal(c.button("Continue").disabled, true)
  assert.equal(loadProgress(ME).name, "")
  c.unmount()
})

test("once over it stays over", () => {
  endNewPerson(ME)
  saveProgress(ME, { step: "profile" })
  assert.equal(mayBeNew(session), false)
})

test("main.jsx: the vault waits for these steps, and only useNewPerson opens them", () => {
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /const \[person, leaveFirstSteps\] = useNewPerson\(session\)/)
  assert.match(main, /if \(person !== null\) return /)
  assert.match(main, /\[session\?\.pubkey, bootTry, person === null\]/)
  assert.match(main, /if \(person\) return <NewPersonScreen /)
  assert.equal(main.split("<NewPersonScreen").length, 2)
})
