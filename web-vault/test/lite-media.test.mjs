// Thumbnails only and no autoplay during the guide and on slow links (Logen go ee12548d).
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
const { liteMedia, slowLink, setGuide, guideFor } = await import("../src/net/lite-media.js")
const { LitePicture, LiteVideo, TAP_TO_LOAD } = await import("../src/components/LiteMedia.jsx")

test("slow links: Save-Data or 3g and slower; no API (Safari) is not slow", () => {
  assert.equal(slowLink({ effectiveType: "4g" }), false)
  assert.equal(slowLink({ effectiveType: "3g" }), true)
  assert.equal(slowLink({ effectiveType: "slow-2g" }), true)
  assert.equal(slowLink({ effectiveType: "4g", saveData: true }), true)
  assert.equal(slowLink(undefined), false)
})

test("the guide: a new account until its tour closes, or anyone under 5 follows", () => {
  assert.equal(guideFor({ tourOpen: true, locked: false }), true)
  assert.equal(guideFor({ tourOpen: false, locked: true }), true)
  assert.equal(guideFor({ tourOpen: false, locked: false }), false)
  setGuide(true); assert.equal(liteMedia({ effectiveType: "4g" }), true)
  setGuide(false); assert.equal(liteMedia({ effectiveType: "4g" }), false)
  assert.equal(liteMedia({ effectiveType: "2g" }), true)
})


test("a light video never plays or preloads by itself, and shows its poster", () => {
  const v = LiteVideo({ item: { url: "https://x.example/a.mp4", type: "video" }, tags: [["imeta", "url https://x.example/a.mp4", "image https://x.example/p.jpg"]] })
  assert.equal(v.type, "video")
  assert.equal(v.props.preload, "none")
  assert.ok(!v.props.autoplay && !v.props.autoPlay)
  assert.equal(v.props.poster, "https://x.example/p.jpg")
})

test("NoteMedia and the grid read the light mode; the full photo is never drawn before a tap without a thumb", () => {
  const nm = readFileSync(new URL("../src/components/NoteMedia.jsx", import.meta.url), "utf8")
  assert.match(nm, /if \(item\.type === "video"\) return <EngineVideo /) // Low data: its still until a tap (EngineVideo.jsx)
  assert.match(nm, /if \(lite && inGuide\(\)\) return <LitePicture/)
  assert.match(nm, /const small = lite \? photoThumb\(item\.url, tags\) : undefined/) // Low data: the small copy first
  const grid = readFileSync(new URL("../src/components/MediaGrid.jsx", import.meta.url), "utf8")
  assert.match(grid, /if \(inGuide\(\)\) return null/) // the guide: thumbs only; Low data: the 5 MB rule (media-policy.js)
  assert.match(grid, /photoPlan\(\{ purpose: "grid", size, lowData: liteMedia\(\) \}\)/)
  const lite = readFileSync(new URL("../src/components/LiteMedia.jsx", import.meta.url), "utf8")
  assert.ok(lite.includes("onClick={() => setFull(true)}") && lite.includes("{TAP_TO_LOAD}"))
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /setGuide\(guideFor\(\{ tourOpen: tour, locked:/)
  assert.equal(typeof LitePicture, "function")
  assert.equal(TAP_TO_LOAD, "Tap to load photo")
})
