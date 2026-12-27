// No message shows between the message box and the bottom of the screen on a phone: the box paints the page's own
// colour from its lower edge down, behind the tab bar or the keyboard (styles/dms.css).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"

const css = readFileSync(new URL("../src/styles/dms.css", import.meta.url), "utf8").replace(/\/\*[\s\S]*?\*\//g, "")
const rule = sel => css.match(new RegExp(`(?:^|\\n)${sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")} \\{([^}]*)\\}`))?.[1] ?? ""

test("the cover reaches from the box to the bottom of the screen, whatever height the box sits at", () => {
  const cover = rule(".dm-compose::after")
  for (const p of ["position: fixed", "left: 0", "right: 0", "bottom: 0", "background: var(--bg)", "pointer-events: none"]) assert.ok(cover.includes(p), p)
  assert.match(cover, /height: calc\(var\(--box-lift\) \+ 1px\)/)
  assert.match(rule(".dm-compose"), /--box-lift: calc\(var\(--tabbar-h\).*bottom: var\(--box-lift\)/s)
  assert.match(rule(".dm-compose.kb"), /--box-lift: calc\(var\(--kb-lift\) \+ 8px\)/)
})

test("on a wide screen the box is at the bottom already, so there is no cover over the columns beside it", () => {
  assert.match(rule(".desk-pane .dm-compose::after"), /content: none/)
})
