// Settings › Send feedback: the same questions, message and recipient as the Apple apps (Models/FeedbackForm.swift).
import test from "node:test"
import assert from "node:assert/strict"
import { nip19 } from "nostr-tools"
import { FEEDBACK_QUESTIONS, FEEDBACK_RECIPIENT, feedbackAnswered, feedbackDeviceLine, feedbackMessage } from "../src/net/feedback-form.js"
import { SUPPORT_NPUB } from "../src/net/settings.js"
import { settingsHref } from "../src/napplet/settings-answer.js"

test("it goes to the Nostr Vault account, never to the developer's own", () => {
  assert.equal(FEEDBACK_RECIPIENT, "4f5f4c7482314c2cc54d54ee6987ccba6aadd9814944339ba5b6411a2fe30c28")
  assert.equal(nip19.npubEncode(FEEDBACK_RECIPIENT), "npub1fa05cayzx9xze32d2nhxnp7vhf42mkvpf9zr8xa9keq35tlrps5q7k0z97")
  assert.notEqual(nip19.decode(SUPPORT_NPUB).data, FEEDBACK_RECIPIENT)
})

test("Apple's five questions, word for word and in order", () => {
  assert.deepEqual(FEEDBACK_QUESTIONS.map(q => q.text), [
    "What did you try, and on which device?", "What worked well?", "What broke or felt wrong? Which step?",
    "What felt slow or confusing?", "One thing you'd want next.",
  ])
})

test("the message: a title, the answered questions in order, then the version line", () => {
  const device = feedbackDeviceLine("3.5.4")
  assert.equal(device, "Nostr Vault 3.5.4, Web")
  assert.equal(feedbackDeviceLine("3.5.4", { linux: true }), "Nostr Vault 3.5.4, Linux")
  assert.equal(feedbackMessage({ next: "  Dark mode \n", tried: "Posting, on a laptop" }, { device }),
    "Nostr Vault feedback\n\nWhat did you try, and on which device?\nPosting, on a laptop\n\nOne thing you'd want next.\nDark mode\n\nNostr Vault 3.5.4, Web")
})

test("the switch leaves the version line out, and nothing else is ever added", () => {
  assert.equal(feedbackMessage({ worked: "Zaps" }, { device: "Nostr Vault 3.5.4, Linux", addsDevice: false }), "Nostr Vault feedback\n\nWhat worked well?\nZaps")
  assert.equal(feedbackMessage({ worked: "Zaps", other: "not a question" }, { addsDevice: false }), "Nostr Vault feedback\n\nWhat worked well?\nZaps")
})

test("no answer, no message: blanks don't count", () => {
  assert.equal(feedbackAnswered({}), false); assert.equal(feedbackAnswered({ tried: " \n " }), false); assert.equal(feedbackAnswered({ broke: "x" }), true)
  assert.equal(feedbackMessage({ tried: "  " }, { device: "Nostr Vault 3.5.4, Web" }), null)
  assert.equal(feedbackMessage(undefined), null)
})

test("the Settings napplet opens the shell's form with the go it already has", () => {
  assert.equal(settingsHref("feedback"), "#/settings/feedback")
})
