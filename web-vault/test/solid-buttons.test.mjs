// Settings › Appearance › Buttons › Solid Buttons (src/net/solid-buttons.js, styles/solid-buttons.css,
// public/theme-boot.js): off by default under the iPhone's key `solidButtons`; on puts data-buttons="solid" on <html>
// before the first paint and from the switch; the sheet only acts on that attribute, so off is today's glass untouched.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import vm from "node:vm"
import { solidButtons, setSolidButtons, paintSolidButtons, startSolidButtons, SOLID_BUTTONS_KEY } from "../src/net/solid-buttons.js"

const store = (init = {}) => { const m = new Map(Object.entries(init)); return { getItem: k => m.has(k) ? m.get(k) : null, setItem: (k, v) => m.set(k, String(v)) } }
const doc = () => ({ documentElement: { dataset: {} } })
const read = p => readFileSync(new URL(p, import.meta.url), "utf8")

test("off by default under the iPhone's key; only 1 or true is on", () => {
  assert.equal(SOLID_BUTTONS_KEY, "solidButtons")
  assert.equal(solidButtons(store()), false)
  assert.equal(solidButtons(store({ solidButtons: "0" })), false)
  assert.equal(solidButtons(store({ solidButtons: "yes" })), false)
  assert.equal(solidButtons(store({ solidButtons: "1" })), true)
  assert.equal(solidButtons(store({ solidButtons: "true" })), true)
  assert.equal(solidButtons({ getItem() { throw new Error("blocked") } }), false)
})

test("the switch saves and paints; off takes the attribute away", () => {
  const s = store(), d = doc()
  setSolidButtons(true, s, d)
  assert.equal(s.getItem("solidButtons"), "1")
  assert.equal(d.documentElement.dataset.buttons, "solid")
  setSolidButtons(false, s, d)
  assert.equal(s.getItem("solidButtons"), "0")
  assert.equal(d.documentElement.dataset.buttons, undefined)
  paintSolidButtons(true, d)
  assert.equal(d.documentElement.dataset.buttons, "solid")
})

test("startup paints the saved choice and follows another tab", () => {
  const listeners = {}
  const win = { localStorage: store({ solidButtons: "1" }), document: doc(), addEventListener: (t, f) => { listeners[t] = f } }
  startSolidButtons(win)
  assert.equal(win.document.documentElement.dataset.buttons, "solid")
  win.localStorage.setItem("solidButtons", "0")
  listeners.storage({ key: "solidButtons" })
  assert.equal(win.document.documentElement.dataset.buttons, undefined)
})

test("theme-boot paints solid before the app loads, and only when on", () => {
  const src = read("../public/theme-boot.js")
  for (const [v, want] of [["1", "solid"], ["true", "solid"], ["0", undefined], [null, undefined]]) {
    const d = { documentElement: { dataset: {} }, head: { appendChild() {} }, querySelector: () => null }
    const ls = store(v == null ? {} : { solidButtons: v })
    vm.runInNewContext(src, { localStorage: ls, document: d, matchMedia: () => ({ matches: false }) })
    assert.equal(d.documentElement.dataset.buttons, want)
  }
})

test("the sheet is one switch: every rule keys on data-buttons=solid, and it turns the glass tokens opaque", () => {
  const css = read("../src/styles/solid-buttons.css").replace(/\/\*[\s\S]*?\*\//g, "")
  const selectors = css.split("}").map(r => r.split("{")[0].trim()).filter(Boolean)
  assert.ok(selectors.length > 0)
  for (const sel of selectors) for (const part of sel.split(/,(?![^(]*\))/)) assert.match(part.trim(), /^:root\[data-buttons="solid"\]/, part)
  assert.match(css, /--glass: var\(--solid-fill\)/)
  assert.match(css, /--glass-blur: none/)
  assert.match(css, /--menu: var\(--solid-fill\)/)
  assert.match(read("../src/styles/boot-sheets.js"), /solid-buttons\.css/)
})
