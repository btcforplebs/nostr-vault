// The line about older messages (net/dm-older.js): they are being loaded, or some aren't loaded yet and why. Under the
// Messages search while something is typed, at the end of the conversations, and over a chat's first message
// (components/ChatOlder.jsx).
import { useEffect, useRef, useState } from "preact/hooks"
import { inboxRelays } from "../net/dm-inbox-relays.js"
import { loadOlder, olderState, onOlder } from "../net/dm-older.js"
import { dmFewSent } from "../net/dms.js"
import { getAuthProblems } from "../net/dm-read-auth.js"
import { endInView } from "../components/chat-scroll.js"
import { CHAT_PAGE } from "../net/chat-page.js"
import { Spinner } from "../components/Loading.jsx"

const hostOf = url => { try { return new URL(url).host } catch { return url || "this browser" } }

/** What the line says. `once`: a bunker account, where older messages load only on a tap. `signIn`: relays that want a
 *  sign-in first (AuthTrouble says so, with its button). -> { text, button } | null */
export function olderWords({ busy, done, failed }, { online = true, once = false, signIn = [] } = {}) {
  if (busy) return { text: once ? "Loading older messages. Your signer may ask you to approve." : "Loading older messages…", button: null }
  if (!online) return { text: "You're offline, so some older messages aren't loaded.", button: null }
  if (failed.length && failed.every(u => signIn.includes(hostOf(u)))) return { text: `Older messages on ${failed.map(hostOf).join(", ")} load once you sign in there.`, button: "Try again" }
  if (failed.length) return { text: `Some older messages may be missing: ${failed.map(hostOf).join(", ")} didn't answer.`, button: "Try again" }
  if (!done) return { text: "Some older messages aren't loaded yet.", button: "Load older messages" }
  return null
}

/** Loads older messages while it is on screen. A bunker account taps for each lot: every message is a request there. */
export function useOlderMessages(ctx, searching, loaded) {
  const me = ctx.session.pubkey, once = ctx.session.method === "nip46"
  const [state, setState] = useState(() => olderState(me))
  const want = useRef(false)
  want.current = searching
  useEffect(() => { const f = () => setState(olderState(me)); f(); return onOlder(f) }, [me])
  const load = (opts = {}) => loadOlder(ctx, inboxRelays(ctx), { wanted: () => want.current, ...opts }).catch(() => {})
  // After the first load, which says where each relay stopped.
  useEffect(() => { if (searching && loaded && !once && !olderState(me).done) load() }, [searching, loaded, me])
  useEffect(() => () => { want.current = false }, [])
  return { ...state, busy: state.busy || (searching && !loaded && !once), once, load } // the first load is still running: these come after it
}

/** olderWords for this account now. */
export const wordsFor = older => olderWords(older, { online: navigator.onLine, once: older.once, signIn: getAuthProblems().map(p => hostOf(p.url)) })

/** Older messages outside the search. `count`: how many rows there are now (a chat's messages, or conversations); a load
 *  reads on until `step` more are here, or nothing is older. `auto`: may it load by itself as you get to the end of what
 *  is here: not on a bunker account, not after a failure, and not again when the last load brought no row, so it always
 *  stops; the line has a button then. An account whose inboxes sent only a few messages is checked to the end at once. */
export function useOlder(ctx, { count, loaded, step = CHAT_PAGE }) {
  const older = useOlderMessages(ctx, false, loaded)
  const now = useRef({ count }), stuck = useRef(-1), here = useRef(true), running = useRef(false)
  const [, setTick] = useState(0)
  now.current.count = count
  useEffect(() => { here.current = true; return () => { here.current = false } }, [])
  const load = async (opts = {}) => {
    if (running.current) return
    running.current = true
    const from = now.current.count, all = opts.all
    await older.load({ wanted: () => here.current && (all || now.current.count < from + step), retry: !!opts.retry })
    // A moment later: the rows it brought are drawn after it ends. Only then may another load start by itself.
    setTimeout(() => { stuck.current = now.current.count <= from ? now.current.count : -1; running.current = false; if (here.current) setTick(t => t + 1) }, 50)
  }
  useEffect(() => { if (loaded && !older.once && !older.done && !older.busy && dmFewSent() && navigator.onLine) load({ all: true }) }, [loaded])
  return { ...older, load, auto: loaded && !running.current && !older.once && !older.busy && !older.done && !older.failed.length && navigator.onLine && stuck.current !== count }
}

/** At the end of the conversations: loads on as you scroll down to it, with a button besides. */
export function MessagesOlderEnd({ older }) {
  const end = useRef(null), now = useRef(older)
  now.current = older
  useEffect(() => {
    const look = () => { if (now.current.auto && endInView(end.current)) now.current.load() }
    addEventListener("scroll", look, { passive: true, capture: true })
    return () => removeEventListener("scroll", look, { capture: true })
  }, [])
  return <div ref={end}><MessagesOlder older={older} /></div>
}

export function MessagesOlder({ older }) {
  const words = wordsFor(older)
  if (!words) return null
  return (
    <div class="status-line dm-older" role="status">
      {older.busy && <Spinner />} {words.text} {words.button && <button type="button" class="small" onClick={() => older.load({ retry: true })}>{words.button}</button>}
    </div>
  )
}
