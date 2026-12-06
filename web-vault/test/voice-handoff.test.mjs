// Linux window voice rooms (Logen 12-06, option 1): no packaged WebKitGTK has RTCPeerConnection, so Join hands the room
// to the default browser with a one-line note. A browser, or a Linux window whose WebKit has WebRTC, joins in place.
import test from "node:test"
import assert from "node:assert/strict"
import { groupRef } from "../src/net/group-ref.js"
import { VOICE_HANDOFF_NOTE, openVoiceInBrowser, voiceHandoffUrl, voiceNeedsBrowser } from "../src/net/voice-handoff.js"

const LINUX_UA = "Mozilla/5.0 (X11; Linux aarch64) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15 NostrVaultLinux/1"
const FIREFOX_UA = "Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"
const ref = groupRef("wss://pyramid.example", "talk").ref

test("only the Linux window without RTCPeerConnection hands voice to the browser", () => {
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: LINUX_UA } }), true, "today's WebKitGTK: no WebRTC")
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: LINUX_UA }, RTCPeerConnection: function () {} }), false,
    "a WebKitGTK built with WebRTC joins in place")
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: FIREFOX_UA }, RTCPeerConnection: function () {} }), false)
  assert.equal(voiceNeedsBrowser({ navigator: { userAgent: FIREFOX_UA } }), false,
    "a browser never hands off to itself, even one without WebRTC")
  assert.equal(voiceNeedsBrowser(undefined), false)
})

test("the handoff opens the group's page at nostrvault.app, off the window's own origin", () => {
  const url = voiceHandoffUrl(ref)
  assert.match(url, /^https:\/\/nostrvault\.app\/vault\/#\/group\//)
  assert.ok(url.endsWith(encodeURIComponent("pyramid.example'talk")), url)
  const opened = []
  openVoiceInBrowser(ref, { open: (...a) => opened.push(a) })
  assert.deepEqual(opened, [[url, "_blank", "noopener"]])
  assert.doesNotThrow(() => openVoiceInBrowser(ref, { open: () => { throw new Error("blocked") } }))
})

test("the note is one line and says why", () => {
  assert.ok(!VOICE_HANDOFF_NOTE.includes("\n"))
  assert.match(VOICE_HANDOFF_NOTE, /WebRTC/)
  assert.match(VOICE_HANDOFF_NOTE, /browser/)
})
