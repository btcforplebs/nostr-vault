import test from "node:test"
import assert from "node:assert/strict"

const kept = new Map()
globalThis.localStorage = { getItem: k => kept.get(k) ?? null, setItem: (k, v) => kept.set(k, String(v)), removeItem: k => kept.delete(k) }
const { tellWindow } = await import("../src/net/notify-window.js")
const { setNotifyOn } = await import("../src/net/notify-watch.js")
const { setType } = await import("../src/net/notify-prefs.js")

test("the window hears the choice at the start, on each change, and off when signed out", () => {
  const got = []
  const stop = tellWindow({ webkit: { messageHandlers: { nvAlerts: { postMessage: m => got.push(JSON.parse(m)) } } } })
  setNotifyOn(true)
  setType("replies", false)
  setNotifyOn(false)
  setNotifyOn(true)
  stop()
  setNotifyOn(true) // after stop: nothing
  assert.deepEqual(got.map(m => [m.on, m.replies]), [[false, true], [true, true], [true, false], [false, false], [true, false], [false, false]])
  assert.deepEqual(Object.keys(got[0]).sort(), ["dms", "mentions", "on", "replies"])
})

test("a browser has no window to tell", () => {
  tellWindow({})()
  tellWindow({ webkit: { messageHandlers: {} } })()
})
