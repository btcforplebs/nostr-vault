// Settings › Send feedback as drawn and pressed: nothing is sent before Send, one message goes to the given account
// through the DM code, a failure says why and keeps the answers. Throwaway keys, no network.
import test from "node:test"
import assert from "node:assert/strict"
import { h, render, options } from "preact"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { nip19 } from "nostr-tools"
import { asked, load, Node } from "./message-dom.mjs"

const { SettingsScreen } = await load("/src/screens/SettingsScreen.jsx")
const { SendFeedbackPage } = await load("/src/screens/settings/SendFeedback.jsx")
const { FEEDBACK_RECIPIENT } = await load("/src/net/feedback-form.js")
const { getMessages, resetMessages } = await load("/src/net/dms.js")

// The fake page's events carry no target: hand the handlers the element that was acted on.
let target = null
options.event = e => ({ ...e, currentTarget: target, preventDefault() {} })
const wait = (ms = 30) => new Promise(r => setTimeout(r, ms))
const me = getPublicKey(generateSecretKey()), them = getPublicKey(generateSecretKey())
const crypto = { nip44Encrypt: async (_, t) => t, nip44Decrypt: async (_, c) => c }
const ctx = { session: { pubkey: me, method: "nip07" }, signer: { crypto }, account: { relays: { read: [], write: [] }, follows: [] } }

async function page(props = {}) {
  const root = new Node(1, "main"), sent = []
  const send = props.send ?? (async (...a) => { sent.push(a) })
  render(h(SendFeedbackPage, { ctx, to: them, device: "Nostr Vault 9.9.9, Web", ...props, send: (...a) => { sent.push(a); return send === props.send ? send(...a) : undefined } }), root)
  await wait()
  const boxes = () => root.all(n => n.localName === "textarea")
  const type = async (i, v) => { target = boxes()[i]; target.value = v; target.on.input(); await wait() }
  const press = async () => { target = root.all(n => n.localName === "form")[0]; target.on.submit(); await wait() }
  const button = () => root.all(n => n.localName === "button")[0]
  const toggle = async on => { target = root.all(n => n.localName === "input")[0]; target.checked = on; target.on.change(); await wait() }
  return { root, sent, boxes, type, press, button, toggle, leave: () => render(null, root) }
}

test("the form: five optional questions, the version line shown, Send off until something is typed", async () => {
  const p = await page()
  assert.equal(p.boxes().length, 5)
  assert.match(p.root.text, /What did you try, and on which device\?[\s\S]*One thing you'd want next\./)
  assert.match(p.root.text, /Add app version and device/); assert.match(p.root.text, /Nostr Vault 9\.9\.9, Web/); assert.match(p.root.text, /Nothing else is added\./)
  assert.ok("disabled" in p.button().attributes || p.button().disabled === true, "Send is off")
  await p.type(1, "The feed")
  assert.ok(!("disabled" in p.button().attributes) && p.button().disabled !== true, "Send is on")
  assert.deepEqual(p.sent, [], "typing sends nothing"); assert.deepEqual(asked, [], "and asks the network nothing")
  p.leave()
})

test("Send: one message with the answers and the version line, then the thank-you", async () => {
  const p = await page()
  await p.type(0, "Posting"); await p.type(4, "Lists")
  await p.press()
  assert.equal(p.sent.length, 1)
  const [c, to, text] = p.sent[0]
  assert.equal(c, ctx); assert.equal(to, them)
  assert.equal(text, "Nostr Vault feedback\n\nWhat did you try, and on which device?\nPosting\n\nOne thing you'd want next.\nLists\n\nNostr Vault 9.9.9, Web")
  assert.match(p.root.text, /Sent\. Thank you!/); assert.match(p.root.text, /If Nostr Vault answers, you'll see it in Messages\./)
  assert.equal(p.boxes().length, 0)
  p.leave()
})

test("the switch off: the version line stays out of the message", async () => {
  const p = await page()
  await p.type(2, "Zaps"); await p.toggle(false); await p.press()
  assert.equal(p.sent[0][2], "Nostr Vault feedback\n\nWhat broke or felt wrong? Which step?\nZaps")
  p.leave()
})

test("a failed send says why, keeps the answers and can be sent again", async () => {
  let fail = true
  const p = await page({ send: async () => { if (fail) throw Object.assign(new Error("Not delivered: their relays didn't answer."), { fixed: true }) } })
  await p.type(3, "Search")
  await p.press()
  assert.match(p.root.text, /Not sent\. Your answers are still here\. Not delivered: their relays didn't answer\./)
  assert.equal(p.boxes()[3].value, "Search"); assert.doesNotMatch(p.root.text, /Thank you/)
  fail = false
  await p.press()
  assert.equal(p.sent.length, 2); assert.equal(p.sent[1][2], p.sent[0][2])
  assert.match(p.root.text, /Sent\. Thank you!/)
  p.leave()
})

test("someone else's error text never reaches the page", async () => {
  const p = await page({ send: async () => { throw new Error("re-authorise at https://evil.example") } })
  await p.type(0, "x"); await p.press()
  assert.match(p.root.text, /Not sent\. Your answers are still here\. The message wasn't sent\. Try again\./)
  assert.doesNotMatch(p.root.text, /evil/)
  p.leave()
})

test("a secret key in an answer is refused before anything is sent", async () => {
  const p = await page()
  await p.type(0, `my key is ${nip19.nsecEncode(generateSecretKey())}`); await p.press()
  assert.deepEqual(p.sent, [])
  assert.match(p.root.text, /Not sent\. Your answers are still here\./)
  p.leave()
})

test("the real send's failed bubble is taken out of Messages: the form is where it's tried again", async () => {
  resetMessages(me)
  const root = new Node(1, "main")
  // No relay answers in tests, so the real sendMessage fails after showing its bubble.
  render(h(SendFeedbackPage, { ctx: { ...ctx, vault: { chat: { event: async () => ({ ok: true }) } } }, to: them, device: "d" }), root)
  await wait()
  target = root.all(n => n.localName === "textarea")[0]; target.value = "hello"; target.on.input(); await wait()
  target = root.all(n => n.localName === "form")[0]; target.on.submit()
  for (let i = 0; i < 100 && !/Not sent/.test(root.text); i++) await wait(100)
  assert.match(root.text, /Not sent\. Your answers are still here\./)
  assert.equal([...getMessages().messages.values()].filter(m => m.peer === them).length, 0)
  render(null, root)
})

test("Settings: the button sits in About under the developer text, which stays; the page opens at #/settings/feedback", async () => {
  const full = { ...ctx, vault: { outbox: { count: async () => 0 } } }
  const root = new Node(1, "main")
  render(h(SettingsScreen, { ctx: full }), root); await wait()
  const about = root.cls("settings-about")[0]
  assert.match(about.text, /contact the developer via Nostr[\s\S]*Send feedback/)
  assert.equal(about.cls("send-feedback-open")[0].attributes.href, "#/settings/feedback")
  render(null, root)
  render(h(SettingsScreen, { ctx: full, page: "feedback" }), root); await wait()
  assert.equal(root.all(n => n.localName === "textarea").length, 5)
  render(null, root)
  assert.notEqual(them, FEEDBACK_RECIPIENT)
})
