// Back, or an iPhone's swipe back, closes what is open over the page (a photo full screen) and leaves the page where it
// is. Opening it adds a history entry with the page's own address (history.state.nvOver says whose), which the app's
// router and leave-guard.js never hear of: they listen for a changed address. Closed any other way, the entry goes too.

const open = new Map() // window -> Set of ids open now

/** Adds, once a window, what passes over an entry left behind: a link followed from inside the photo goes on top of it,
 *  so coming Back would stop at the same page twice. */
function passOver(win) {
  if (open.has(win)) return open.get(win)
  const ids = new Set()
  open.set(win, ids)
  const depth = () => win.history.state?.nvDepth ?? 0 // nav-depth.js: an entry over the page has the page's own
  let last = depth()
  const later = () => win.setTimeout(() => { last = depth() }, 0) // once nav-depth has numbered a new one
  win.addEventListener("popstate", () => {
    const id = win.history.state?.nvOver
    if (id && !ids.has(id)) last > depth() ? win.history.back() : win.history.forward()
    later()
  })
  win.addEventListener("hashchange", later)
  return ids
}

let count = 0
/** `close()` runs on Back while this is open. -> stop(), for when it closes. Inside a frame it does nothing: the entry
 *  would join the outer page's history. */
export function backCloses(close, win = globalThis.window) {
  if (!win?.history?.pushState || win.parent !== win) return () => {}
  const ids = passOver(win), id = `${Date.now()}-${++count}`
  try { win.history.pushState({ ...win.history.state, nvOver: id }, "") } catch { return () => {} }
  ids.add(id)
  const pop = () => { if (win.history.state?.nvOver !== id) close() }
  win.addEventListener("popstate", pop)
  return () => {
    win.removeEventListener("popstate", pop)
    ids.delete(id)
    // After the click that closed it: a link in it has gone to its page by then, and that stays.
    win.setTimeout(() => { if (win.history.state?.nvOver === id) win.history.back() }, 0)
  }
}
