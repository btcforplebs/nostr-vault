// Logen 12-14: with Autoplay off every feed video starts from a tap, and a tap on play is a choice to watch, so the
// tapped InlineVideo (MediaParts.jsx) plays with sound, falling back to muted when the browser refuses sound.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("a tapped video unmutes before it plays, and falls back to muted", () => {
  const parts = src("components/MediaParts.jsx")
  const tapped = parts.slice(parts.indexOf("if (!v || sound || !play) return"), parts.indexOf("}, [src, play])"))
  assert.ok(tapped.length > 0, "the tap effect is there")
  assert.match(tapped, /v\.muted = false\s*\n\s*v\.play\(\)\?\.catch\?\.\(\(\) => \{ v\.muted = true; v\.play\(\)\?\.catch\?\.\(\(\) => \{\}\) \}\)/)
})
