// Calls follow-up: Call and Video in the desktop Messages napplet (call-intent.js, MessagesPane.jsx, the napplet's
// header), by the classic Call buttons' rules; and the narrow-phone conversation header, where the name used to get
// no room at all beside Back, Call, Video and Profile.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import vm from "node:vm"
import { callHandlers, callState, callBusy } from "../src/napplet/call-intent.js"
import { MESSAGES_DTAG } from "../src/napplet/first-party-list.js"
import { createBus } from "../src/napplet/bus.js"

const src = p => readFileSync(new URL(`../${p}`, import.meta.url), "utf8")
const ME = "a".repeat(64), ANN = "b".repeat(64), EVE = "e".repeat(64)

function rig({ can = true, phase = "idle", error = "" } = {}) {
  const placed = []
  const deps = { me: ME, canCall: () => can, blocked: () => new Set([EVE]), getCall: () => ({ state: { phase }, error }), placeCall: (pk, t) => { placed.push([pk, t]) } }
  const bus = createBus({ handlers: callHandlers(deps) })
  const messages = { dTag: MESSAGES_DTAG }, other = { dTag: "someone-else" }
  return { bus, placed, messages, other, ask: (from, action, payload) => bus.invoke(from, { archetype: "call", action, payload }) }
}

test("call/state: the buttons show by the classic rules (a sign-in that can call, not blocked, not yourself)", async () => {
  const r = rig()
  assert.deepEqual((await r.ask(r.messages, "state", { pubkey: ANN })).data, { show: true, busy: false, error: "" })
  for (const pubkey of [EVE, ME, "nope", undefined]) assert.equal((await r.ask(r.messages, "state", { pubkey })).data.show, false, String(pubkey))
  assert.equal((await rig({ can: false }).ask(rig().messages, "state", { pubkey: ANN })).data.show, false, "a sign-in that can't call")
})

test("call/state: off while a call is on; a call that couldn't start says why", async () => {
  for (const phase of ["calling", "ringing", "connecting", "connected"]) assert.equal(callBusy(phase), true, phase)
  for (const phase of ["idle", "ended"]) assert.equal(callBusy(phase), false, phase)
  const busy = rig({ phase: "connected", error: "old" })
  assert.deepEqual((await busy.ask(busy.messages, "state", { pubkey: ANN })).data, { show: true, busy: true, error: "" })
  const failed = rig({ error: "Nostr Vault can't use your microphone." })
  assert.equal((await failed.ask(failed.messages, "state", { pubkey: ANN })).data.error, "Nostr Vault can't use your microphone.")
  assert.equal(callState(EVE, { me: ME, canCall: () => true, blocked: () => new Set([EVE]), getCall: () => ({ state: { phase: "idle" }, error: "x" }) }).error, "", "no sentence where there are no buttons")
})

test("call/place rings once with the type asked; refused where the buttons wouldn't show or are off", async () => {
  const r = rig()
  assert.equal((await r.ask(r.messages, "place", { pubkey: ANN, callType: "video" })).ok, true)
  assert.deepEqual(r.placed, [[ANN, "video"]])
  for (const p of [{ pubkey: EVE, callType: "voice" }, { pubkey: ME, callType: "voice" }, { pubkey: ANN, callType: "screen" }, { pubkey: ANN }])
    assert.equal((await r.ask(r.messages, "place", p)).ok, false, JSON.stringify(p))
  const busy = rig({ phase: "calling" })
  assert.equal((await busy.ask(busy.messages, "place", { pubkey: ANN, callType: "voice" })).ok, false)
  assert.deepEqual(busy.placed, [])
  assert.deepEqual(r.placed, [[ANN, "video"]], "nothing else rang")
})

test("only the Messages napplet can ask or ring", async () => {
  const r = rig()
  const st = await r.ask(r.other, "state", { pubkey: ANN }), pl = await r.ask(r.other, "place", { pubkey: ANN, callType: "voice" })
  assert.equal(st.ok, false); assert.equal(st.data, undefined)
  assert.equal(pl.ok, false); assert.deepEqual(r.placed, [])
})

test("the napplet's pure callsView: hidden without an answer, off while busy, the reason only when it can call", () => {
  const html = src("napplets/messages/index.html"), box = {}
  vm.runInNewContext(`${html.slice(html.indexOf("// ---- pure"), html.indexOf("// ---- end pure ----"))}\n;Object.assign(box, { callsView })`, { box, Date })
  const view = st => ({ ...box.callsView(st) }) // made in another realm: copied so deepEqual sees plain objects
  assert.deepEqual(view(null), { hidden: true, disabled: false, note: "" })
  assert.deepEqual(view({ show: false, busy: false, error: "x" }), { hidden: true, disabled: false, note: "" })
  assert.deepEqual(view({ show: true, busy: true, error: "x" }), { hidden: false, disabled: true, note: "" })
  assert.deepEqual(view({ show: true, busy: false, error: "No microphone." }), { hidden: false, disabled: false, note: "No microphone." })
})

test("wired: the pane answers call/*, tells the napplet on a change, the napplet takes dm/calls and asks per chat", () => {
  const pane = src("src/napplet/MessagesPane.jsx"), html = src("napplets/messages/index.html")
  assert.match(pane, /handlers: callHandlers\(/)
  assert.match(pane, /dm: \["open", "refresh", "calls"\]/)
  assert.match(pane, /onCall\(\(\) => live\.current\?\.invoke\(\{ archetype: "dm", action: "calls"/)
  assert.match(src("src/napplet/first-party-list.js"), /intents: \["dm\/open", "dm\/refresh", "dm\/calls"\]/)
  // The classic buttons' names, so a screen reader hears the same thing in both.
  assert.match(html, /id="voiceBtn" aria-label="Voice call"/); assert.match(html, /id="videoBtn" aria-label="Video call"/)
  assert.match(src("src/components/calls/CallButtons.jsx"), /aria-label="Voice call"[\s\S]*aria-label="Video call"/)
  assert.match(html, /napplet:call\/state/); assert.match(html, /napplet:call\/place/)
  assert.match(html, /d\.action === "calls"\) \{ drawCalls\(\)/)
  assert.match(html, /\$\("calls"\)\.hidden = true; \$\("callNote"\)\.hidden = true; drawCalls\(\)/, "a chat opening hides the last chat's buttons until its own answer")
})

test("narrow header: the name gets its own full-width row, the buttons never shrink (classic and napplet)", () => {
  const css = src("src/styles/calls.css"), html = src("napplets/messages/index.html")
  assert.match(css, /@media \(max-width: 500px\)[\s\S]*> \.dm-title \{ order: 3; flex: 1 0 100%;/)
  assert.match(css, /\.screen-head > \.call-buttons, \.dm-screen \.screen-head > \.call-buttons button \{ flex: none; \}/)
  assert.match(css, /> \.dm-title \{ flex: 0 1 auto; min-width: 0; max-width: none;/, "the old max-width: 60% is lifted where the buttons are")
  assert.match(html, /@media \(max-width: 400px\) \{ #thread header \{ flex-wrap: wrap;[^}]*\} #thread \.peer \{ order: 3; flex: 1 0 100%; \} \}/)
  assert.match(html, /\.calls \{ display: flex; gap: 6px; flex: none;/)
})
