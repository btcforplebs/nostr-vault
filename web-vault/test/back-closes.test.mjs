// Back with a photo open closes the photo, not the page (web bug hunt 2026-12-22). A window with a history of its own.
import test from "node:test"
import assert from "node:assert/strict"
import { backCloses } from "../src/components/back-closes.js"
import { startNavDepth } from "../src/components/nav-depth.js"

/** Entries { hash, state }; back, forward and links tell the listeners later, as a browser does. */
function browser() {
  const on = { popstate: new Set(), hashchange: new Set() }, entries = [{ hash: "#/start", state: null }]
  let at = 0
  const tell = async type => { for (const f of [...on[type]]) f({ type }) }
  const go = n => setTimeout(() => {
    if (!entries[at + n]) return
    const was = entries[at].hash; at += n; tell("popstate"); if (entries[at].hash !== was) tell("hashchange")
  }, 0)
  const win = { setTimeout, addEventListener: (t, f) => on[t].add(f), removeEventListener: (t, f) => on[t].delete(f),
    history: { get state() { return entries[at].state }, pushState(s) { entries.splice(++at, Infinity, { hash: entries[at - 1].hash, state: s }) }, replaceState(s) { entries[at].state = s }, back: () => go(-1), forward: () => go(1) } }
  win.parent = win
  startNavDepth(win)
  return { win, page: () => entries[at].hash, link(hash) { entries.splice(++at, Infinity, { hash, state: null }); tell("popstate"); tell("hashchange") } }
}
const later = () => new Promise(r => setTimeout(r, 20))
const opened = b => { const o = { shown: true, close() { o.shown = false; stop() } }, stop = backCloses(() => o.close(), b.win); return o }

test("Back closes the photo and stays on the page; the next Back leaves it", async () => {
  const b = browser(); b.link("#/note"); await later()
  const photo = opened(b); await later()
  b.win.history.back(); await later()
  assert.equal(photo.shown, false); assert.equal(b.page(), "#/note")
  b.win.history.back(); await later(); assert.equal(b.page(), "#/start")
})

test("closed by its button, one Back still leaves the page", async () => {
  const b = browser(); b.link("#/note"); await later()
  opened(b).close(); await later()
  assert.equal(b.page(), "#/note"); b.win.history.back(); await later(); assert.equal(b.page(), "#/start")
})

test("a link followed from the photo: Back goes to the page once, Forward to the link again", async () => {
  const b = browser(); b.link("#/note"); await later()
  const photo = opened(b); await later()
  photo.close(); b.link("#/thread/x"); await later()
  assert.equal(b.page(), "#/thread/x")
  b.win.history.back(); await later(); assert.equal(b.page(), "#/note")
  b.win.history.forward(); await later(); assert.equal(b.page(), "#/thread/x")
  b.win.history.back(); await later(); b.win.history.back(); await later(); assert.equal(b.page(), "#/start")
})

test("inside another page's frame nothing is added to its history", () => {
  const b = browser(); b.win.parent = {}; b.win.history.pushState = () => assert.fail("added")
  backCloses(() => {}, b.win)()
})
