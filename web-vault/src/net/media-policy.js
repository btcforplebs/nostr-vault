// What each picture, avatar and video may load (NV 3.5 media engine). Pure rules, the same as the Apple and Android
// MediaPolicy (Logen 84f52f3e):
// 1. Photos load as they always have unless Low data is on. In Low data a photo over 5 MB waits for a tap with its
//    size; smaller ones load, the host's small copy first. A feed photo keeps its 1 MB tap tile in both modes.
// 2. A video never plays by itself. Up to 10 MB it preloads, then plays on a tap. Over 10 MB (or size unknown) its
//    still shows and nothing is read until a tap. In Low data, the still only until a tap.
// 3. Avatars: the host's small copy; in Low data no original at all (the constellation instead).
// 4. Banners and link-card images: none in Low data.
// The rest of the engine (size checks, cache, cancel, retry) is net/media-engine.js.

export const FEED_PHOTO_CAP = 1_000_000
export const LOW_DATA_PHOTO_CAP = 5_000_000
export const VIDEO_PRELOAD_CAP = 10_000_000

/**
 * A photo. `purpose`: "feed" | "grid" | "chat" | "inline"; `size`: bytes when known (imeta or HEAD), else undefined;
 * `small`: a small copy exists (imeta thumb or the host's own); `lowData`.
 * -> { source: "small" | "original" | "tap", cap } — cap: bytes the original may read before it stops (0 = no cap).
 */
export function photoPlan({ purpose, size, small = false, lowData = false }) {
  const capFor = purpose === "feed" ? FEED_PHOTO_CAP : 0
  if (!lowData) {
    if (capFor && size > capFor) return { source: "tap", cap: capFor }
    return { source: small && purpose === "grid" ? "small" : "original", cap: capFor }
  }
  if (small) return { source: "small", cap: 0 }
  const cap = capFor || LOW_DATA_PHOTO_CAP
  if (size > cap) return { source: "tap", cap }
  return { source: "original", cap }
}

/**
 * A video. `size`: bytes when known, else undefined; `lowData`.
 * -> { element, preload, autoplay } — element false: draw the still (or a plain tile) and no <video> until a tap.
 */
export function videoPlan({ size, lowData = false }) {
  if (lowData || !(size > 0) || size > VIDEO_PRELOAD_CAP) return { element: false, preload: "none", autoplay: false }
  return { element: true, preload: "auto", autoplay: false }
}

/** An avatar: "small" (the host's copy), "original", or "none" (the constellation; nothing fetched). */
export function avatarPlan({ small = false, lowData = false }) {
  if (small) return "small"
  return lowData ? "none" : "original"
}

/** A banner or link-card image: load it, or not at all (the gradient or the text card). */
export const decorPlan = ({ lowData = false }) => (lowData ? "none" : "original")
