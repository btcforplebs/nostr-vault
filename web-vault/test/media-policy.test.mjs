// NV 3.5 media engine rules (Logen 84f52f3e): Low data and what each picture, avatar and video may load.
import test from "node:test"
import assert from "node:assert/strict"
import { lowDataMode, lowDataOn, meteredLink, setLowDataMode } from "../src/net/low-data.js"
import { avatarPlan, decorPlan, photoPlan, videoPlan, FEED_PHOTO_CAP, LOW_DATA_PHOTO_CAP, VIDEO_PRELOAD_CAP } from "../src/net/media-policy.js"

const mem = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)) } }

test("Auto: Save-Data, 3g or slower, or cellular; no API (Safari) is not metered", () => {
  assert.equal(meteredLink(undefined), false)
  assert.equal(meteredLink({ effectiveType: "4g" }), false)
  assert.equal(meteredLink({ effectiveType: "3g" }), true)
  assert.equal(meteredLink({ effectiveType: "4g", saveData: true }), true)
  assert.equal(meteredLink({ effectiveType: "4g", type: "cellular" }), true)
  assert.equal(meteredLink({ effectiveType: "4g", type: "wifi" }), false)
})

test("the switch: Auto by default, On and Off win over the connection", () => {
  const s = mem()
  assert.equal(lowDataMode(s), "auto")
  assert.equal(lowDataOn({ type: "cellular" }, s), true)
  assert.equal(lowDataOn(undefined, s), false)
  setLowDataMode("on", s); assert.equal(lowDataOn(undefined, s), true)
  setLowDataMode("off", s); assert.equal(lowDataOn({ saveData: true }, s), false)
  setLowDataMode("bogus", s); assert.equal(lowDataMode(s), "off")
})

test("photos: as today with Low data off; in Low data the small copy, else a tap over 5 MB", () => {
  assert.deepEqual(photoPlan({ purpose: "grid", size: 9e6 }), { source: "original", cap: 0 })
  assert.deepEqual(photoPlan({ purpose: "grid", small: true }), { source: "small", cap: 0 })
  assert.deepEqual(photoPlan({ purpose: "chat", size: 30e6 }), { source: "original", cap: 0 })
  assert.deepEqual(photoPlan({ purpose: "feed", size: 2e6 }), { source: "tap", cap: FEED_PHOTO_CAP })
  assert.deepEqual(photoPlan({ purpose: "feed", small: true, size: 500e3 }), { source: "original", cap: FEED_PHOTO_CAP })
  assert.deepEqual(photoPlan({ purpose: "grid", small: true, lowData: true }), { source: "small", cap: 0 })
  assert.deepEqual(photoPlan({ purpose: "grid", size: 4e6, lowData: true }), { source: "original", cap: LOW_DATA_PHOTO_CAP })
  assert.deepEqual(photoPlan({ purpose: "grid", size: 6e6, lowData: true }), { source: "tap", cap: LOW_DATA_PHOTO_CAP })
  assert.deepEqual(photoPlan({ purpose: "chat", lowData: true }), { source: "original", cap: LOW_DATA_PHOTO_CAP })
  assert.deepEqual(photoPlan({ purpose: "feed", size: 2e6, lowData: true }), { source: "tap", cap: FEED_PHOTO_CAP })
})

test("videos never autoplay; up to 10 MB preload, over it or unknown a still; Low data a still", () => {
  assert.deepEqual(videoPlan({ size: 5e6 }), { element: true, preload: "auto", autoplay: false })
  assert.deepEqual(videoPlan({ size: VIDEO_PRELOAD_CAP + 1 }), { element: false, preload: "none", autoplay: false })
  assert.deepEqual(videoPlan({}), { element: false, preload: "none", autoplay: false })
  assert.deepEqual(videoPlan({ size: 1e6, lowData: true }), { element: false, preload: "none", autoplay: false })
})

test("avatars: the small copy; no original in Low data. Banners and link images: none in Low data", () => {
  assert.equal(avatarPlan({ small: true, lowData: true }), "small")
  assert.equal(avatarPlan({ lowData: true }), "none")
  assert.equal(avatarPlan({}), "original")
  assert.equal(decorPlan({ lowData: true }), "none")
  assert.equal(decorPlan({}), "original")
})
