// Add a device on a box, open in two tabs of one account (PairDeviceSection.jsx, api-devices.js): They match and Cancel
// answer only for the pairing on their own screen. A mock box in a small fake page; nothing is sent anywhere.
import { load } from "./message-dom.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, finalizeEvent } from "nostr-tools/pure"
import { h, render } from "preact"

const { PairDeviceSection } = await load("/src/screens/devices/box/PairDeviceSection.jsx")
const { boxApi } = await load("/src/box/api.js")
const { mockBox } = await load("/src/box/mock.js")
const { changedLine, pairingChanged, pairView, wordsOf } = await load("/src/box/pair-device.js")

const signer = { signEvent: async t => finalizeEvent(t, generateSecretKey()) }
const FIRST = wordsOf([172, 696, 1627, 1557]).join(""), SECOND = wordsOf([5, 60, 700, 1800]).join("")
const mounted = new Set()
test.afterEach(() => { for (const el of mounted) render(null, el); mounted.clear() })

const until = async (what, ok) => {
  for (let i = 0; i < 400; i++) { if (ok()) return; await new Promise(r => setTimeout(r, 5)) }
  assert.fail(`never: ${what}`)
}

/** The box both tabs talk to. `old`: one from before runs, which neither tells nor reads them. */
function sharedBox({ old = false } = {}) {
  const box = mockBox(), sent = []
  const fetchImpl = async (url, init) => {
    const name = new URL(url).pathname.replace("/api/box/", ""), body = init.body ? JSON.parse(init.body) : undefined
    if (init.method === "POST") sent.push({ name, body })
    if (!old) return box(url, init)
    const res = await box(url, { ...init, body: body && JSON.stringify({ role: body.role }) })
    const { run, ...rest } = await res.json()
    return new Response(JSON.stringify(rest), { status: res.status })
  }
  const api = boxApi({ signer, base: "http://box.test/api/box", fetchImpl })
  return { sent, api, added: async () => (await api.devices()).devices.slice(2).map(d => d.npub) }
}

/** One tab. `hold()`: it hears nothing new from the box until `go()`, as between two reads. */
function tab(box) {
  const el = document.createElement("div")
  mounted.add(el)
  let held = false
  const api = { ...box.api, pairStatus: () => held ? new Promise(() => {}) : box.api.pairStatus() }
  render(h(PairDeviceSection, { api, poll: 5 }), el)
  const button = label => el.all(n => n.localName === "button" && n.text.startsWith(label))[0]
  return {
    el, button, hold: () => { held = true }, go: () => { held = false },
    tap: label => { const b = button(label); assert.ok(b, `no ${label}: ${el.text}`); b.on.click() },
    words: () => el.cls("box-pair-words")[0]?.text,
    async hello() { this.tap("Add a device"); await until("the words", () => this.words()) },
  }
}

/** Tab one shows the first phone's words and has not heard that tab two started another. */
async function twoTabs(box) {
  const one = tab(box), two = tab(box)
  await one.hello()
  assert.equal(one.words(), FIRST)
  one.hold()
  await new Promise(r => setTimeout(r, 30)) // reads already on their way land first
  await two.hello()
  assert.equal(two.words(), SECOND)
  two.hold()
  return { one, two }
}

test("They match in one tab never adds the device the other tab is showing", async () => {
  const box = sharedBox()
  const { one, two } = await twoTabs(box)
  one.go(); one.tap("They match")
  await until("an answer to They match", () => one.words() !== FIRST)
  assert.deepEqual(await box.added(), [], "nothing is added until its own words are checked")
  await until("the newer words in tab one", () => one.words() === SECOND)
  assert.ok(one.el.text.includes(changedLine("hello")), one.el.text)
  await new Promise(r => setTimeout(r, 50))
  assert.deepEqual(await box.added(), [], "and it is not confirmed later either")
  assert.equal(box.sent.filter(s => s.name === "pair/confirm").length, 1)
  // The other tab's own answer still counts.
  two.go(); two.tap("They match")
  await until("linked", () => /Linked/.test(two.el.text))
  assert.deepEqual(await box.added(), [`npub1${"x".repeat(58)}`])
})

test("Cancel in one tab never ends the pairing the other tab is showing", async () => {
  const box = sharedBox()
  const { one, two } = await twoTabs(box)
  one.go(); one.tap("Cancel")
  await until("an answer to Cancel", () => one.words() !== FIRST)
  const now = await box.api.pairStatus()
  assert.equal(now.state, "hello", "the other tab's pairing goes on")
  await until("the newer words in tab one", () => one.words() === SECOND)
  assert.ok(one.el.text.includes(changedLine("hello")))
  two.go(); two.tap("They match")
  await until("linked", () => /Linked/.test(two.el.text))
})

test("a newer pairing that comes with a read asks for a fresh check too", async () => {
  const { one } = await twoTabs(sharedBox())
  one.go()
  await until("the newer words", () => one.words() === SECOND)
  await until("the notice", () => one.el.text.includes(changedLine("hello")))
})

test("the answers name the run and the device on screen", async () => {
  const box = sharedBox(), one = tab(box)
  await one.hello(); one.tap("They match")
  await until("linked", () => /Linked/.test(one.el.text))
  assert.deepEqual(box.sent.at(-1), { name: "pair/confirm", body: { role: "phone", device: `npub1${"w".repeat(58)}`, run: "run1" } })
  one.tap("Show a new code")
  await until("the next words", () => one.words())
  assert.ok(!one.el.text.includes("took the place"), "its own new code is no surprise")
  one.tap("Cancel")
  await until("idle", () => one.button("Add a device"))
  assert.deepEqual(box.sent.at(-1), { name: "pair/cancel", body: { run: "run2" } })
})

test("a box from before runs still adds and cancels", async () => {
  const box = sharedBox({ old: true }), one = tab(box)
  await one.hello(); one.tap("Cancel")
  await until("idle", () => one.button("Add a device"))
  assert.deepEqual(box.sent.at(-1), { name: "pair/cancel", body: undefined })
  await one.hello(); one.tap("They match")
  await until("linked", () => /Linked/.test(one.el.text))
  assert.ok(!("run" in box.sent.at(-1).body))
  assert.equal((await box.added()).length, 1)
})

test("the box's terminal takes over: the page says so, and offers Add a device again once that is done", async () => {
  const box = sharedBox(), one = tab(box)
  await one.hello()
  let state = "busy"
  const real = box.api.pairStatus
  box.api.pairStatus = async () => state === "busy" ? { state } : real()
  await until("busy", () => /already being added/.test(one.el.text))
  assert.match(one.el.text, /in the box's own terminal/)
  assert.ok(!one.button("They match") && !one.button("Add a device"))
  await box.api.pairCancel({}); state = "idle"
  await until("Add a device again", () => one.button("Add a device"))
  assert.ok(!one.el.text.includes("took the place"))
})

test("what counts as another pairing", () => {
  const a = { npub: "npub1a" }, b = { npub: "npub1b" }
  const hello = { state: "hello", run: "1", device: a }
  assert.ok(pairingChanged(hello, { state: "waiting", run: "2" }))
  assert.ok(pairingChanged(hello, { state: "hello", run: "1", device: b }))
  assert.ok(pairingChanged(hello, { state: "busy" }), "the box's terminal or another account took over")
  assert.ok(pairingChanged({ state: "hello", device: a }, { state: "waiting" }), "an older box, by what it shows")
  assert.ok(pairingChanged({ state: "hello", device: a }, { state: "hello", device: b }))
  for (const now of [hello, { state: "linked", run: "1", device: a }, { state: "expired", run: "1" }, { state: "idle" }, null]) assert.ok(!pairingChanged(hello, now), JSON.stringify(now))
  assert.ok(!pairingChanged({ state: "waiting", run: "1" }, { state: "hello", run: "1", device: a }))
  assert.ok(!pairingChanged(null, hello))
  assert.equal(pairView({ state: "busy" }).step, "busy")
  assert.doesNotMatch(changedLine("busy"), /words/)
})
