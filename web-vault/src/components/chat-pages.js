// A chat draws a page at a time (Logen 2026-12-27: opening one drew every message it held, and the page jumped while
// you tried to reach the bottom). It opens with the newest page; scrolling up puts the page before it in at the top, and
// the message being read keeps its place (chat-scroll.js). What this browser already holds comes first, then `older`
// asks for more. A quote or a search result opens the page around that message, and pages come in below it too, until
// the newest is reached. Private chats and group chats alike.
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks"
import { justSent, scrollerOf, useChatScroll } from "./chat-scroll.js"
import { jumpTo } from "./DmReply.jsx"
import { CHAT_PAGE, hasNewer, mark, pageAround, pageOf, seenUpTo } from "../net/chat-page.js"
import { onChatOpenAt, takeChatOpenAt } from "../net/chat-open-at.js"

const viewOf = el => {
  const box = scrollerOf(el)?.getBoundingClientRect()
  return { top: box?.top ?? 0, bottom: Math.min(globalThis.innerHeight ?? 0, box?.bottom ?? Infinity) }
}

/**
 * For a chat screen: `end`, `thread`, `rows`, `me` and `key` as in useChatScroll. `older`: { auto, load } asks for messages
 * older than the first of `rows`; `auto` false waits for a tap;
 * `whenUp` waits until the reader has scrolled up (each private chat's page asks for the whole inbox's older ones).
 * -> { shown: the rows to draw, atTop: the first of `rows` is drawn, newest: "" | "new" | "away" (what the button to the
 * bottom is for), toNewest(), show(id): to a message, drawn or not }
 */
export function useChatPages({ end, thread, rows, me, key, older = null }) {
  const [, setDraws] = useState(0)
  const draw = () => setDraws(n => n + 1)
  const page = useRef({ key: undefined })
  if (page.current.key !== key) page.current = { key, from: null, to: null, seen: null, target: "", toEnd: false }
  const p = page.current
  const mine = r => r.from === me || !!r.mine
  if (p.to && justSent(rows.at(-1), me)) p.from = p.to = null // you wrote: back at the newest page
  const { start, stop } = pageOf(rows, p)
  if (p.to && stop === rows.length) p.to = null
  const shown = start === 0 && stop === rows.length ? rows : rows.slice(start, stop)
  const now = useRef({})
  now.current = { rows, start, stop, older }

  const scroll = useChatScroll({ end, thread, rows: shown, me, key, live: !p.to,
    // Reading older ones, the page's first message stays the first: new ones below don't push it out.
    onEnd: atEnd => { const n = now.current; if (!atEnd && !p.from) p.from = mark(n.rows[n.start]); draw() },
    onScroll: () => more() })

  // Another page when an end of this one is less than a screen away.
  const waiting = useRef(false)
  const more = () => {
    const el = thread.current, n = now.current, w = page.current
    if (!el?.getBoundingClientRect || waiting.current || !n.rows.length) return // (the tests draw without a layout)
    const view = viewOf(el), box = el.getBoundingClientRect(), near = view.bottom - view.top
    if (box.top > view.top - near) {
      // Asked for while a page is still held, so it is mostly here before you are.
      if (n.start < CHAT_PAGE && n.older?.auto && !(n.older.whenUp && scroll.atEnd.current)) n.older.load()
      if (n.start > 0) { w.from = mark(n.rows[Math.max(0, n.start - CHAT_PAGE)]); waiting.current = true; return draw() }
    }
    if (w.to && box.bottom < view.bottom + near) { w.to = mark(n.rows[Math.min(n.rows.length - 1, n.stop - 1 + CHAT_PAGE)]); waiting.current = true; draw() }
  }
  useLayoutEffect(() => {
    waiting.current = false
    if (p.toEnd) { p.toEnd = false; scroll.toEnd() }
    const id = p.target
    if (id) {
      p.target = ""
      thread.current?.querySelector(`[data-id="${CSS.escape(id)}"]`)?.scrollIntoView({ block: "center" })
      jumpTo(id)
    }
    if (!p.seen || (scroll.atEnd.current && !p.to)) p.seen = seenUpTo(rows)
  })
  useEffect(() => { more() })

  const show = id => {
    if (jumpTo(id)) return true
    const i = now.current.rows.findIndex(r => r.id === id)
    if (i < 0) return false
    Object.assign(page.current, pageAround(now.current.rows, i), { target: id })
    scroll.atEnd.current = false
    draw()
    return true
  }
  // A search result tapped: opens at the message found, once it is here.
  useEffect(() => { const id = takeChatOpenAt(key, id => rows.some(r => r.id === id)); if (id) show(id) })
  useEffect(() => onChatOpenAt(draw), [])

  const away = !scroll.atEnd.current
  return {
    shown, atTop: start === 0, show,
    newest: away && p.seen && hasNewer(rows, p.seen, mine) ? "new" : p.to ? "away" : "",
    toNewest: () => { Object.assign(page.current, { from: null, to: null, toEnd: true }); scroll.atEnd.current = true; draw() },
  }
}
