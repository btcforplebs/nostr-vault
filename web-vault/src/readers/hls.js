// Live video in browsers that don't play HLS themselves (Chrome, Firefox, Edge): hls.js feeds the stream to a
// <video> through Media Source Extensions. Safari keeps its own player. hls.js runs without a worker, since the
// vault's CSP (worker-src 'self') blocks the blob worker it would otherwise start, and it is loaded only when a
// stream is opened.

/** How this browser plays an HLS stream: "native" (Safari, iOS), "hlsjs" (Media Source), else "none" (link out). */
export function playMode(video, { mse = globalThis.MediaSource ?? globalThis.ManagedMediaSource } = {}) {
  if (video?.canPlayType?.("application/vnd.apple.mpegurl")) return "native"
  if (typeof mse?.isTypeSupported === "function" && mse.isTypeSupported('video/mp4; codecs="avc1.42E01E,mp4a.40.2"')) return "hlsjs"
  return "none"
}

/** hls.js settings: no worker (CSP), and a live stream starts at the live edge. */
export const HLS_CONFIG = Object.freeze({ enableWorker: false, lowLatencyMode: true, backBufferLength: 30 })

/** Sound only (a minimized stream, a hidden tab) has no use for low-latency parts: a steadier, cheaper poll. */
export const SOUND_ONLY_CONFIG = Object.freeze({ ...HLS_CONFIG, lowLatencyMode: false })

/** The audio-only playlist a master playlist names (`#EXT-X-MEDIA:TYPE=AUDIO,URI=…`, the default one first), as an
 *  absolute URL, or null. zap.stream sends its sound this way beside a single 1080p video variant, so without it
 *  "sound only" downloads the whole picture. */
export function audioRendition(text, base) {
  const found = []
  for (const line of String(text ?? "").split(/\r?\n/)) {
    if (!line.startsWith("#EXT-X-MEDIA:") || !/(^|[:,])TYPE=AUDIO(,|$)/.test(line)) continue
    const uri = line.match(/(?:^|[:,])URI="([^"]+)"/)?.[1]
    if (uri) found.push({ uri, first: /(^|[:,])DEFAULT=YES(,|$)/.test(line) })
  }
  const pick = found.find(f => f.first) ?? found[0]
  if (!pick) return null
  try { return new URL(pick.uri, base).href } catch { return null }
}

/** Where sound-only playback should load from: the master's audio rendition, else the master itself (then the
 *  lowest video level is used, see attachHls). `fetchText` is for tests. */
export async function soundOnlySource(url, fetchText = u => fetch(u).then(r => (r.ok ? r.text() : ""))) {
  try { return audioRendition(await fetchText(url), url) ?? url } catch { return url }
}

/** Plays `url` in `video` with hls.js. `onFail` runs once on a fatal error hls.js couldn't recover from (the
 *  player then shows the link out). Returns a stop function. `load` is for tests. `soundOnly`: only the sound is
 *  wanted (a minimized stream), so it loads the audio rendition, or the lowest level where there is none, without
 *  low-latency mode. */
export function attachHls(video, url, onFail, load = () => import("hls.js"), { soundOnly = false, fetchText } = {}) {
  let hls = null, stopped = false, recovered = false
  const source = soundOnly ? soundOnlySource(url, fetchText) : Promise.resolve(url)
  Promise.all([load(), source]).then(([{ default: Hls }, src]) => {
    if (stopped) return
    if (!Hls.isSupported()) return onFail?.()
    hls = new Hls(soundOnly ? SOUND_ONLY_CONFIG : HLS_CONFIG)
    // No audio rendition to switch to: the smallest picture (hls.js keeps its levels lowest bitrate first).
    if (soundOnly && src === url) hls.on(Hls.Events.MANIFEST_PARSED, () => { if (hls) hls.autoLevelCapping = 0 })
    hls.on(Hls.Events.ERROR, (_, data) => {
      if (!data?.fatal) return
      // One retry for a media error (a decode hiccup) as hls.js advises; anything else, or a second one, gives up.
      if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !recovered) { recovered = true; return hls.recoverMediaError() }
      stop()
      onFail?.()
    })
    hls.loadSource(src)
    hls.attachMedia(video)
  }).catch(() => { if (!stopped) onFail?.() })
  const stop = () => { stopped = true; hls?.destroy(); hls = null }
  return stop
}

/** How long a tab stays hidden before an open stream drops its picture (a quick look elsewhere doesn't touch it). */
export const HIDDEN_SOUND_ONLY_MS = 30_000

/** The live window's hls.js, which stops paying for a picture nobody can see: once the tab has been hidden for
 *  `after` ms with the stream playing (and not floating in picture-in-picture), it switches to sound only (see
 *  attachHls); when the tab is shown again it goes back to the full stream. Returns a stop function. `doc`, `load`,
 *  `fetchText` and the timers are for tests. */
export function attachLiveVideo(video, url, onFail, { doc = globalThis.document, after = HIDDEN_SOUND_ONLY_MS, load, fetchText, setTimer = setTimeout, clearTimer = clearTimeout } = {}) {
  let soundOnly = false, timer = null
  let stopHls = attachHls(video, url, onFail, load)
  const swap = on => {
    soundOnly = on
    stopHls()
    // The new source plays as soon as there is something, as the one before it was playing.
    video.addEventListener?.("loadedmetadata", () => { video.play?.()?.catch?.(() => {}) }, { once: true })
    stopHls = attachHls(video, url, onFail, load, { soundOnly: on, fetchText })
  }
  const hiddenLong = () => {
    timer = null
    if (doc?.visibilityState === "hidden" && !soundOnly && !video.paused && doc.pictureInPictureElement !== video) swap(true)
  }
  const changed = () => {
    if (timer != null) { clearTimer(timer); timer = null }
    if (doc?.visibilityState === "hidden") timer = setTimer(hiddenLong, after)
    else if (soundOnly) swap(false)
  }
  doc?.addEventListener?.("visibilitychange", changed)
  return () => {
    if (timer != null) clearTimer(timer)
    doc?.removeEventListener?.("visibilitychange", changed)
    stopHls()
  }
}
