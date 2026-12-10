// The old napplet preview switch is gone (plan NV_WEB_ONE_PLAN.md step 11): the layout decides. An old bookmark's
// ?napplets=1 or =0 is taken out of the address without changing anything, and the stored tick is cleared.
import test from "node:test"
import assert from "node:assert/strict"
import { nappletsOn, setDeskLayout, forgetOldSwitch } from "../src/napplet/flag.js"

const mem = () => { const m = new Map(); return { m, getItem: k => m.has(k) ? m.get(k) : null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }
const hist = () => ({ state: null, urls: [], replaceState(_s, _t, u) { this.urls.push(u) } })

test("the layout decides: desktop on, phone off", () => {
  setDeskLayout(true); assert.equal(nappletsOn(), true)
  setDeskLayout(false); assert.equal(nappletsOn(), false)
})

test("?napplets=1 or =0 in an old bookmark: taken out, the rest of the address kept, nothing switched", () => {
  for (const v of ["1", "0", "yes"]) {
    const store = mem(), h = hist()
    setDeskLayout(false)
    assert.equal(forgetOldSwitch({ href: `https://nv.home.arpa:8443/vault/?napplets=${v}&x=2#/feed` }, store, h), true)
    assert.deepEqual(h.urls, ["/vault/?x=2#/feed"])
    assert.equal(nappletsOn(), false)
  }
})

test("the old stored tick is cleared; an address without ?napplets is left alone", () => {
  const store = mem(), h = hist(); store.setItem("nv-napplets", "1")
  assert.equal(forgetOldSwitch({ href: "https://a.example/vault/?shell=1" }, store, h), false)
  assert.equal(store.getItem("nv-napplets"), null)
  assert.deepEqual(h.urls, [])
})

test("a build with the desktop napplets off (NV for Linux) keeps them off on the desktop layout too", () => {
  setDeskLayout(true, false); assert.equal(nappletsOn(), false)
  setDeskLayout(false, false); assert.equal(nappletsOn(), false)
  setDeskLayout(true, true); assert.equal(nappletsOn(), true)
  setDeskLayout(false)
})

test("vite: every build has the desktop napplets off (site and NV_BOX=1, Logen 2026-12-10); only NV_DESK_NAPPLETS=1 turns them on", async () => {
  const { readFileSync } = await import("node:fs")
  const cfg = readFileSync(new URL("../vite.config.js", import.meta.url), "utf8")
  assert.match(cfg, /const deskNapplets = process\.env\.NV_DESK_NAPPLETS === "1"\n/)
  assert.match(cfg, /__NV_DESK_NAPPLETS__: JSON\.stringify\(deskNapplets\)/)
  assert.match(readFileSync(new URL("../src/napplet/flag.js", import.meta.url), "utf8"), /export const DESK_NAPPLETS = typeof __NV_DESK_NAPPLETS__ === "undefined" \|\| __NV_DESK_NAPPLETS__ !== false/)
})

test("no way in from the UI with the napplets off (Logen 2026-12-10): + Add offers only our cards, no app card is drawn", async () => {
  const { readFileSync } = await import("node:fs")
  const add = readFileSync(new URL("../src/desktop/space/AddSheet.jsx", import.meta.url), "utf8")
  assert.match(add, /apps: withApps = DESK_NAPPLETS/)
  assert.match(add, /const look = \(\) => \{ if \(!withApps\) return;/, "no catalog read on the relays")
  assert.match(add, /installed: withApps \? apps\.list\(\) : \[\]/)
  assert.match(add, /\{withApps && <section aria-label="Other people's">/)
  const col = readFileSync(new URL("../src/desktop/space/CardColumn.jsx", import.meta.url), "utf8")
  assert.match(col, /export function drawableFor\(me, apps = DESK_NAPPLETS\)/)
  assert.match(col, /new Set\(apps \? appStore\(localStorage, me\)\.list\(\)\.map\(a => a\.line\) : \[\]\)/)
})
