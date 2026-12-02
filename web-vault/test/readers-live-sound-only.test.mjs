// Perf review 2026-12-02 #2 and #3: sound-only playback (a minimized stream, a hidden tab) loads the stream's audio
// rendition, not its 1080p picture, and drops low-latency mode; with no audio rendition it caps at the lowest level.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { audioRendition, soundOnlySource, attachHls, attachLiveVideo, HLS_CONFIG, SOUND_ONLY_CONFIG, HIDDEN_SOUND_ONLY_MS } from "../src/readers/hls.js"

// zap.stream's real master (Cyberspace TV, 2026-12-02): one 1080p variant, sound as its own rendition.
const ZAP = `#EXTM3U
#EXT-X-VERSION:6
#EXT-X-MEDIA:TYPE=AUDIO,URI="b3c55261/live.m3u8",GROUP-ID="b3c55261",NAME="audio",DEFAULT=YES,AUTOSELECT=YES,CHANNELS="2"
#EXT-X-STREAM-INF:BANDWIDTH=24883200,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,FRAME-RATE=30,AUDIO="b3c55261",CLOSED-CAPTIONS=NONE
4e4af023/live.m3u8?vt=abc
`
const BASE = "https://api-uk.zap.stream/6ee4924b/hls/live.m3u8"

test("the audio rendition is found and resolved against the master; the default one wins", () => {
  assert.equal(audioRendition(ZAP, BASE), "https://api-uk.zap.stream/6ee4924b/hls/b3c55261/live.m3u8")
  const two = `#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="en",URI="en.m3u8"\r\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",DEFAULT=YES,URI="x.m3u8"\r\n`
  assert.equal(audioRendition(two, BASE), "https://api-uk.zap.stream/6ee4924b/hls/x.m3u8")
})

test("no audio rendition: video-only masters, subtitles, an audio group without a URI, garbage", () => {
  assert.equal(audioRendition("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\na.m3u8\n", BASE), null)
  assert.equal(audioRendition('#EXT-X-MEDIA:TYPE=SUBTITLES,URI="s.m3u8"\n', BASE), null)
  assert.equal(audioRendition('#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="muxed"\n', BASE), null)
  assert.equal(audioRendition(undefined, BASE), null)
})

test("soundOnlySource falls back to the master when the master can't be read", async () => {
  assert.equal(await soundOnlySource(BASE, async () => ZAP), "https://api-uk.zap.stream/6ee4924b/hls/b3c55261/live.m3u8")
  assert.equal(await soundOnlySource(BASE, async () => { throw new Error("offline") }), BASE)
  assert.equal(await soundOnlySource(BASE, async () => ""), BASE)
})

function fakeHls() {
  const log = [], on = {}
  class Hls {
    static isSupported() { return true }
    static Events = { ERROR: "hlsError", MANIFEST_PARSED: "manifestParsed" }
    static ErrorTypes = { MEDIA_ERROR: "mediaError" }
    constructor(cfg) { log.push(["new", cfg]); Hls.last = this; this.autoLevelCapping = -1 }
    on(ev, fn) { on[ev] = fn }
    loadSource(u) { log.push(["load", u]) }
    attachMedia() {}
    destroy() { log.push(["destroy"]) }
  }
  return { log, Hls, on, load: async () => ({ default: Hls }) }
}
const tick = () => new Promise(r => setTimeout(r, 0))

test("#2: sound only loads the audio rendition without low-latency mode; the window still loads the master", async () => {
  assert.equal(SOUND_ONLY_CONFIG.lowLatencyMode, false)
  assert.equal(SOUND_ONLY_CONFIG.enableWorker, false, "still no worker (CSP)")
  const f = fakeHls()
  attachHls({}, BASE, null, f.load, { soundOnly: true, fetchText: async () => ZAP })
  await tick()
  assert.deepEqual(f.log, [["new", SOUND_ONLY_CONFIG], ["load", "https://api-uk.zap.stream/6ee4924b/hls/b3c55261/live.m3u8"]])
  const g = fakeHls()
  attachHls({}, BASE, null, g.load)
  await tick()
  assert.deepEqual(g.log, [["new", HLS_CONFIG], ["load", BASE]])
})

test("#2: sound only with no audio rendition caps at the lowest level", async () => {
  const f = fakeHls()
  attachHls({}, BASE, null, f.load, { soundOnly: true, fetchText: async () => "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\na.m3u8\n" })
  await tick()
  assert.deepEqual(f.log.at(-1), ["load", BASE])
  f.on.manifestParsed()
  assert.equal(f.Hls.last.autoLevelCapping, 0)
})

test("#2: the minimized stream in the bar asks for sound only", () => {
  assert.match(readFileSync(new URL("../src/readers/player.js", import.meta.url), "utf8"), /attachHls\(a, t\.mediaUrl, [^\n]*\{ soundOnly: true \}\)/)
})

function fakeDoc() {
  const on = {}
  return { visibilityState: "visible", pictureInPictureElement: null, addEventListener: (k, f) => { on[k] = f }, removeEventListener: k => { delete on[k] },
    hide() { this.visibilityState = "hidden"; on.visibilitychange?.() }, show() { this.visibilityState = "visible"; on.visibilitychange?.() }, on }
}
function timers() {
  const pending = new Map(); let n = 0
  return { setTimer: (f, ms) => { pending.set(++n, { f, ms }); return n }, clearTimer: id => pending.delete(id), pending,
    run() { for (const [id, t] of [...pending]) { pending.delete(id); t.f() } } }
}

test("#3: hidden long enough while playing → sound only; shown → the full stream again", async () => {
  const f = fakeHls(), doc = fakeDoc(), t = timers(), video = { paused: false, addEventListener() {} }
  const stop = attachLiveVideo(video, BASE, null, { doc, load: f.load, fetchText: async () => ZAP, ...t })
  await tick()
  assert.deepEqual(f.log, [["new", HLS_CONFIG], ["load", BASE]])
  doc.hide()
  assert.equal([...t.pending.values()][0].ms, HIDDEN_SOUND_ONLY_MS)
  t.run(); await tick()
  assert.deepEqual(f.log.slice(2), [["destroy"], ["new", SOUND_ONLY_CONFIG], ["load", "https://api-uk.zap.stream/6ee4924b/hls/b3c55261/live.m3u8"]])
  doc.show(); await tick()
  assert.deepEqual(f.log.slice(5), [["destroy"], ["new", HLS_CONFIG], ["load", BASE]])
  stop()
  assert.deepEqual(f.log.at(-1), ["destroy"])
  assert.equal(doc.on.visibilitychange, undefined, "the listener goes with the player")
})

test("#3: a quick look away, a paused stream, or picture-in-picture keep the picture", async () => {
  for (const setup of [
    (doc, t) => { doc.hide(); doc.show(); t.run() },
    (doc, t, v) => { v.paused = true; doc.hide(); t.run() },
    (doc, t, v) => { doc.pictureInPictureElement = v; doc.hide(); t.run() },
  ]) {
    const f = fakeHls(), doc = fakeDoc(), t = timers(), video = { paused: false, addEventListener() {} }
    attachLiveVideo(video, BASE, null, { doc, load: f.load, fetchText: async () => ZAP, ...t })
    await tick()
    setup(doc, t, video); await tick()
    assert.deepEqual(f.log, [["new", HLS_CONFIG], ["load", BASE]])
  }
})
