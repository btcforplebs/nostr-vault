// U3 (bug review 12-09): reaction chip taps work again as soon as the chat's thread div is back after Info or the
// voice room, not only after some later draw. preact/hooks is swapped for a small harness that draws the way Preact
// does: the hook reads during the draw, the div is attached after it, the effects run last.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

const HOOKS = "data:text/javascript," + encodeURIComponent(`
  const H = globalThis.__hooks
  export function useRef(v) { const s = H.slot(); if (!s.ref) s.ref = { current: v }; return s.ref }
  export function useEffect(fn, deps) {
    const s = H.slot()
    const same = deps && s.deps && deps.length === s.deps.length && deps.every((d, i) => Object.is(d, s.deps[i]))
    if (same) return
    s.deps = deps
    H.queue.push(() => { s.cleanup?.(); s.cleanup = fn() })
  }
  export const useState = v => [v, () => {}], useCallback = f => f, useMemo = f => f()
`)
registerHooks({
  // Only the hook under test draws with the harness; everything it imports keeps the real preact/hooks.
  resolve(spec, ctx, next) {
    return spec === "preact/hooks" && ctx.parentURL?.endsWith("/GroupReactorsSheet.jsx") ? { url: HOOKS, shortCircuit: true } : next(spec, ctx)
  },
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    return { format: "module", source: code, shortCircuit: true }
  },
})
const slots = []
let at = 0
globalThis.__hooks = { slot: () => (slots[at++] ??= {}), queue: [] }
const { useReactorTaps } = await import("../src/components/GroupReactorsSheet.jsx")

function div() {
  const on = new Map()
  return { on, querySelectorAll: () => [], addEventListener: (t, f) => on.set(t, f), removeEventListener: (t, f) => on.get(t) === f && on.delete(t) }
}
const box = { current: null }
/** One draw: the hook runs, then `attach` (what Preact commits), then the effects. */
function draw(onOpen, attach) {
  at = 0
  useReactorTaps(box, onOpen)
  box.current = attach
  for (const f of globalThis.__hooks.queue.splice(0)) f()
}

test("the new thread div after Info gets its tap listener in the draw that mounts it", () => {
  const onOpen = () => {}
  const first = div()
  draw(onOpen, first)
  assert.ok(first.on.has("click"), "first draw binds")
  draw(onOpen, null) // Info open: the thread div is gone
  assert.ok(!first.on.has("click"), "the old div is let go")
  draw(onOpen, null) // any draw while Info is open
  const back = div()
  draw(onOpen, back) // Info closed: a new div
  assert.ok(back.on.has("click"), "bound at once, not on some later draw")
  assert.ok(back.on.has("keydown"))
})
