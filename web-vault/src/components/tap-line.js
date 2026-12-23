// The one line a tapped post's top lands on, in the Feed and on the thread screen, as the iPhone's TapLandingLine:
// 20 px under the top bar's buttons. The Feed's tap glides the opened post's top onto it; the thread screen puts the
// note you opened there, a reply as well as the root. One value on every phone; larger text makes a post taller, not
// its top lower. The page scrolls the document, so the line is a window y, and the bars are sticky, so it stays put.

export const TAP_GAP = 20

/** The line's y in the window: TAP_GAP under the lowest button in `bar` (the screen's sticky top bar), measured from
 *  where the bar sticks, so it is the same before the bar has reached the top of the screen. */
export function tapLine(bar, gap = TAP_GAP) {
  if (!bar) return gap
  const box = bar.getBoundingClientRect()
  const buttons = [...bar.querySelectorAll("button, a")].map(b => b.getBoundingClientRect()).filter(r => r.height > 0)
  const bottom = buttons.length ? Math.max(...buttons.map(r => r.bottom)) : box.bottom
  const stick = parseFloat(getComputedStyle(bar).top) || 0
  return Math.round(bottom - box.top + stick + gap)
}

/** The window scroll that puts a post whose top is at `top` (window y) on `line`. Never above the page top. */
export const landingScroll = (scrollY, top, line) => Math.max(0, Math.round(scrollY + top - line))

/** Puts `el`'s top on `line` at once: the thread screen's first landing. A tap's move is motion.js's. */
export function landOn(el, line) {
  if (!el) return
  const top = landingScroll(scrollY, el.getBoundingClientRect().top, line)
  if (Math.abs(top - scrollY) >= 1) scrollTo({ top, behavior: "instant" })
}

/** The tap line's window y in the Feed: under its head, in the window or in the desktop `pane` its list scrolls in. */
export const feedLine = pane => (pane ? pane.getBoundingClientRect().top : 0) + tapLine((pane ?? document).querySelector(".feed-head"))

/** What to take off the window's height for the room under a list, so its open post can reach the line and no more:
 *  `above` the line, `under` the view (the desktop's pane may end higher), and the `rest` of the list from the post's
 *  top down. At the window's height or more there is no room. */
export const tapRoomCut = (above, under, rest) => Math.floor(above + under + rest)

/** Fits the room at the end of the Feed's `main` (TapRoom.jsx) to the post open in place there; none when no post of
 *  this list is open. The window's height stays CSS's part (dvh): iPhone Safari's changes as its toolbar folds. A
 *  hidden list keeps the room it has: Back puts its scroll back first. */
export function fitTapRoom(main) {
  const room = main?.querySelector?.(".tap-room"), pane = room?.closest(".desk-list") ?? null
  if (!room || !main.offsetHeight || pane?.clientHeight === 0) return
  const post = main.querySelector("[data-tap-open]")
  let height = ""
  if (post) {
    const at = room.getBoundingClientRect(), end = main.getBoundingClientRect().bottom - at.bottom // the padding under it
    const under = pane ? innerHeight - pane.getBoundingClientRect().bottom : 0
    height = `calc(100dvh - ${tapRoomCut(feedLine(pane), under, at.top - post.getBoundingClientRect().top + end)}px)`
  }
  if (height !== room.style.height) room.style.height = height
}

/** The room's height now: it isn't list, so it doesn't count as something left to read. */
export const tapRoomHeight = main => main?.querySelector?.(".tap-room")?.offsetHeight ?? 0
