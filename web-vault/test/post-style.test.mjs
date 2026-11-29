// Settings › Appearance › Posts › Carded / Uncarded (src/net/post-style.js, styles/post-style.css, public/theme-boot.js):
// Carded by default under the iPhone's and Android's key `postStyle`; Uncarded puts data-post-style on <html> before
// the first paint and from the picker; the sheet only acts on that attribute, so Carded is today's cards untouched.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import vm from "node:vm"
import { postStyle, setPostStyle, paintPostStyle, startPostStyle, POST_STYLE_KEY, POST_STYLES, POST_STYLE_LABELS } from "../src/net/post-style.js"

const store = (init = {}) => { const m = new Map(Object.entries(init)); return { getItem: k => m.has(k) ? m.get(k) : null, setItem: (k, v) => m.set(k, String(v)) } }
const doc = () => ({ documentElement: { dataset: {} } })
const read = p => readFileSync(new URL(p, import.meta.url), "utf8")

test("the key and values are the other apps' own; Carded is the default and anything unknown reads as Carded", () => {
  assert.equal(POST_STYLE_KEY, "postStyle")
  assert.deepEqual(POST_STYLES, ["carded", "uncarded"])
  assert.deepEqual(POST_STYLE_LABELS, { carded: "Carded", uncarded: "Uncarded" })
  assert.equal(postStyle(store()), "carded")
  assert.equal(postStyle(store({ postStyle: "flat" })), "carded")
  assert.equal(postStyle(store({ postStyle: "uncarded" })), "uncarded")
  assert.equal(postStyle({ getItem() { throw new Error("blocked") } }), "carded")
})

test("setting saves the choice and paints the page; Carded takes the attribute off", () => {
  const s = store(), d = doc()
  setPostStyle("uncarded", s, d)
  assert.equal(s.getItem("postStyle"), "uncarded")
  assert.equal(d.documentElement.dataset.postStyle, "uncarded")
  setPostStyle("carded", s, d)
  assert.equal(s.getItem("postStyle"), "carded")
  assert.equal(d.documentElement.dataset.postStyle, undefined)
  setPostStyle("nonsense", s, d)
  assert.equal(s.getItem("postStyle"), "carded")
  paintPostStyle("uncarded", d)
  assert.equal(d.documentElement.dataset.postStyle, "uncarded")
})

test("startup paints the saved choice and follows another tab", () => {
  const listeners = {}
  const win = { localStorage: store({ postStyle: "uncarded" }), document: doc(), addEventListener: (t, f) => { listeners[t] = f } }
  startPostStyle(win)
  assert.equal(win.document.documentElement.dataset.postStyle, "uncarded")
  win.localStorage.setItem("postStyle", "carded")
  listeners.storage({ key: "postStyle" })
  assert.equal(win.document.documentElement.dataset.postStyle, undefined)
  assert.match(read("../main.jsx"), /\nstartPostStyle\(\)\n/)
})

test("the boot script sets Uncarded before the first paint, and only Uncarded", () => {
  const src = read("../public/theme-boot.js")
  for (const [saved, want] of [["uncarded", "uncarded"], ["carded", undefined], [null, undefined], ["junk", undefined]]) {
    const document = { documentElement: { dataset: {} }, head: { appendChild() {} }, createElement: () => ({}), querySelector: () => null }
    vm.runInNewContext(src, { document, localStorage: store(saved ? { postStyle: saved } : {}), matchMedia: () => ({ matches: false }) })
    assert.equal(document.documentElement.dataset.postStyle, want, `saved ${saved}`)
  }
})

test("the sheet is in the boot stylesheet, last, and every rule keys on Uncarded", () => {
  const boot = read("../src/styles/boot-sheets.js").trim().split("\n").filter(l => l.startsWith("import "))
  assert.match(boot.at(-1), /^import "\.\/post-style\.css"/)
  const css = read("../src/styles/post-style.css").replace(/\/\*[\s\S]*?\*\//g, "")
  const selectors = [...css.matchAll(/([^{}]+)\{/g)].map(m => m[1].trim())
  assert.ok(selectors.length >= 4)
  for (const sel of selectors) assert.match(sel, /^:root\[data-post-style="uncarded"\]/, sel)
  // The line between posts is the accent, and only on a list's own rows.
  assert.match(css, /::after\s*\{[^}]*background: rgb\(var\(--accent-rgb\)/)
  assert.match(css, /:not\(:is\(\.note, \.article, \.note-card\.focused\) \*\)::after/)
})

test("Settings › Appearance › Posts has the Carded / Uncarded picker and never says theme", () => {
  assert.match(read("../src/screens/settings/AppearancePage.jsx"), /<Section label="Posts"><PostStylePicker \/><NostrVaultLogoSwitch \/><\/Section>/)
  const picker = read("../src/components/PostStylePicker.jsx")
  assert.match(picker, /role="radiogroup"/)
  assert.doesNotMatch(picker.replace(/^\/\/.*$/gm, ""), /theme/i)
})
