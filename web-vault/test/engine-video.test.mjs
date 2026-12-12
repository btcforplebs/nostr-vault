// Videos never autoplay; up to 10 MB they load ahead, else (or in Low data) a still until tapped (Logen 84f52f3e).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { VideoStill } = await import("../src/components/EngineVideo.jsx")
const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("the still: poster or a plain tile, the size when known, a tap and nothing else", () => {
  let tapped = 0
  const v = VideoStill({ poster: "https://x/p.jpg", size: 23_200_000, onTap: () => tapped++ })
  assert.equal(v.type, "button")
  assert.equal(v.props["aria-label"], "Play video, 23 MB")
  assert.equal(v.props["data-media-wait"], "video")
  v.props.onClick({ stopPropagation() {}, preventDefault() {} })
  assert.equal(tapped, 1)
  assert.equal(VideoStill({ onTap() {} }).props["aria-label"], "Play video")
})

test("feed, group chat and lightbox: no <video> reads ahead past the rules", () => {
  assert.match(src("components/GroupMessageMedia.jsx"), /<EngineVideo key=\{u \+ i\} url=\{u\} \/>/)
  assert.doesNotMatch(src("components/GroupMessageMedia.jsx"), /<video /)
  assert.match(src("components/MediaLightbox.jsx"), /preload=\{i === at \? "metadata" : "none"\}/)
  const ev = src("components/EngineVideo.jsx")
  assert.match(ev, /const plan = videoPlan\(\{ size, lowData: low \}\)/)
  assert.match(ev, /if \(tapped \|\| \(asked && plan\.element\)\)/)
  assert.doesNotMatch(src("screens/settings/MediaCachePage.jsx"), /<AutoplaySwitch/)
})
