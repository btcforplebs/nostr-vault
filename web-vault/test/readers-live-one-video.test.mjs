// Live minimize / reopen with one <video> (RESEARCH/NV_LIVE_MINIMIZE_AUDIO_2026_12_16.md, web): the window's element
// and its hls.js move to the bar and back. Nothing is stopped, reloaded or made again either way.
import test from "node:test"
import assert from "node:assert/strict"
import { element, playLive, playList, playerState, current, stop, toggle, makeWayForLive, resetPlayer } from "../src/readers/player.js"
import { takeLive, giveToBar, leaveWindow, heldLive, dropLive, resetLive, moveInto } from "../src/readers/live-video.js"
import { attachHls } from "../src/readers/hls.js"

function fakeEl(tag = "video") {
  const on = {}
  const el = {
    tag, paused: true, src: "", controls: false, parentNode: null, isConnected: false, children: [], loads: 0, attrs: {},
    addEventListener(k, f) { (on[k] ??= new Set()).add(f) }, removeEventListener(k, f) { on[k]?.delete(f) },
    fire(k) { for (const f of on[k] ?? []) f() }, listeners: k => on[k]?.size ?? 0,
    setAttribute(k, v) { el.attrs[k] = v }, removeAttribute(k) { if (k === "src") el.src = "" }, load() { el.loads++ },
    play() { el.paused = false; el.fire("play"); return Promise.resolve() }, pause() { if (!el.paused) { el.paused = true; el.fire("pause") } },
    canPlayType: () => "maybe",
    appendChild(c) { if (c.parentNode) c.parentNode.children = c.parentNode.children.filter(x => x !== c); c.parentNode = el; c.isConnected = true; el.children.push(c); el.moves = (el.moves ?? 0) + 1 },
    remove() { if (el.parentNode) el.parentNode.children = el.parentNode.children.filter(x => x !== el); el.parentNode = null; el.isConnected = false },
  }
  return el
}
function fakeDoc() {
  const body = fakeEl("body"), ids = {}
  return { body, getElementById: id => ids[id] ?? null, createElement: t => { const e = fakeEl(t); Object.defineProperty(e, "id", { set(v) { ids[v] = e }, get() { return "" } }); return e } }
}
function fakeAttach() {
  const log = []
  const attach = (video, url, onFail) => {
    log.push(["attach", url])
    const stop = () => log.push(["stop"])
    stop.cap = on => log.push(["cap", on])
    stop.fail = onFail
    attach.last = stop
    return stop
  }
  attach.log = log
  return attach
}
const stream = (a = "30311:h:a") => ({ address: a, title: a, streaming: `https://z/${a}.m3u8`, image: "https://z/p.jpg" })

let doc, win, attach
test.beforeEach(() => {
  resetPlayer(); resetLive()
  element(() => fakeEl("audio"))
  doc = fakeDoc(); win = fakeEl("div"); doc.body.appendChild(win)
  attach = fakeAttach()
})
const open = (s, mode = "hlsjs") => {
  const h = takeLive(s, mode, { make: () => fakeEl(), attach })
  moveInto(win, h.video)
  makeWayForLive(s.address)
  return h
}

test("minimize: the bar drives the window's own element, still playing, with no new hls.js and no reload", () => {
  const s = stream()
  const h = open(s)
  h.video.play()
  playLive(s, "Host", giveToBar(s.address))
  leaveWindow(h, doc)
  assert.equal(current().live, true)
  assert.equal(playerState().playing, true)
  assert.equal(h.video.paused, false, "never paused")
  assert.equal(h.video.loads, 0, "never reloaded")
  assert.deepEqual(attach.log, [["attach", s.streaming], ["cap", false], ["cap", true]], "one hls.js, capped, not rebuilt")
  assert.equal(h.video.parentNode.id, "", "moved to the hidden parking spot")
  assert.equal(h.video.parentNode.hidden, true)
  assert.equal(h.video.isConnected, true, "kept in the page, so it keeps playing")
  assert.equal(h.video.controls, false)
  assert.equal(element().src, "", "the audio element plays nothing")
})

test("reopen: the window takes the same element back, uncapped, and the bar lets go without stopping it", () => {
  const s = stream()
  const h = open(s)
  h.video.play()
  playLive(s, "Host", giveToBar(s.address))
  leaveWindow(h, doc)
  const back = open(s)
  assert.equal(back.video, h.video, "the same element")
  assert.equal(back.video.parentNode, win)
  assert.equal(back.video.paused, false, "still playing")
  assert.equal(back.video.loads, 0)
  assert.equal(current(), null, "the bar goes")
  assert.deepEqual(attach.log.filter(x => x[0] !== "cap"), [["attach", s.streaming]], "never stopped or attached again")
  assert.deepEqual(attach.log.at(-1), ["cap", false])
  assert.equal(back.video.controls, true)
  // The bar's listeners are off it: pausing in the window doesn't touch the (empty) bar.
  back.video.pause()
  assert.equal(current(), null)
})

test("bar controls pause and play the held element; ✕ stops and lets it go", () => {
  const s = stream()
  const h = open(s)
  h.video.play()
  playLive(s, "Host", giveToBar(s.address))
  leaveWindow(h, doc)
  toggle()
  assert.equal(h.video.paused, true)
  assert.equal(playerState().playing, false)
  toggle()
  assert.equal(h.video.paused, false)
  assert.equal(playerState().playing, true)
  stop()
  assert.equal(h.video.paused, true)
  assert.equal(heldLive(s.address), null)
  assert.equal(h.video.isConnected, false)
  assert.deepEqual(attach.log.at(-1), ["stop"])
})

test("Back (no minimize) lets the element go; another stream's window drops the minimized one", () => {
  const a = stream("30311:h:a"), b = stream("30311:h:b")
  let h = open(a)
  leaveWindow(h, doc)
  assert.equal(heldLive(a.address), null)
  h = open(a); h.video.play()
  playLive(a, "Host", giveToBar(a.address))
  leaveWindow(h, doc)
  const hb = open(b)
  assert.notEqual(hb.video, h.video)
  assert.equal(h.video.paused, true, "the other stream stopped")
  assert.equal(current(), null)
})

test("a song after a minimized stream stops the held element", () => {
  const s = stream()
  const h = open(s); h.video.play()
  playLive(s, "Host", giveToBar(s.address))
  leaveWindow(h, doc)
  playList([{ id: "s1", title: "s1", artist: "A", mediaUrl: "https://c/s1.mp3", duration: 100 }])
  assert.equal(h.video.paused, true)
  assert.equal(heldLive(s.address), null)
})

test("hls.js giving up in the bar: the bar says so and Play loads the stream its own way", () => {
  const s = stream()
  const h = open(s); h.video.play()
  playLive(s, "Host", giveToBar(s.address))
  leaveWindow(h, doc)
  attach.last.fail()
  assert.equal(playerState().error, "The stream didn't load.")
  assert.equal(heldLive(s.address), null)
})

test("Safari's own player: the element plays the stream's URL, no hls.js", () => {
  const s = stream()
  const h = open(s, "native")
  assert.equal(h.video.src, s.streaming)
  assert.deepEqual(attach.log, [])
  let failed = 0
  h.onFail = () => failed++
  h.video.fire("error")
  assert.equal(failed, 1)
  dropLive()
})

test("hls.js cap: the smallest level while minimized, any in the window, on the same instance", async () => {
  const made = []
  class Hls {
    static isSupported() { return true }
    static Events = { MANIFEST_PARSED: "mp", FRAG_LOADED: "fl", ERROR: "e" }
    static ErrorTypes = { MEDIA_ERROR: "m", NETWORK_ERROR: "n" }
    constructor() { this.autoLevelCapping = -1; made.push(this) }
    on() {} loadSource() {} attachMedia() {} destroy() {}
  }
  const stopHls = attachHls({}, "u", () => {}, () => Promise.resolve({ default: Hls }))
  await new Promise(r => setTimeout(r, 0))
  stopHls.cap(true)
  assert.equal(made[0].autoLevelCapping, 0)
  stopHls.cap(false)
  assert.equal(made[0].autoLevelCapping, -1)
  assert.equal(made.length, 1)
})
