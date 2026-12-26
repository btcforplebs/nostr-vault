// The line under the Messages search: older messages are being loaded, or some aren't loaded yet and why
// (net/dm-older.js). Mounted only while something is typed, so nothing older is read otherwise.
import { useEffect, useRef, useState } from "preact/hooks"
import { inboxRelays } from "../net/dm-inbox-relays.js"
import { loadOlder, olderState, onOlder } from "../net/dm-older.js"
import { Spinner } from "../components/Loading.jsx"

const hostOf = url => { try { return new URL(url).host } catch { return url || "this browser" } }

/** What the line says. `once`: a bunker account, where older messages load only on a tap. -> { text, button } | null */
export function olderWords({ busy, done, failed }, { online = true, once = false } = {}) {
  if (busy) return { text: once ? "Loading older messages. Your signer may ask you to approve." : "Loading older messages…", button: null }
  if (!online) return { text: "You're offline, so some older messages aren't loaded.", button: null }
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

export function MessagesOlder({ older }) {
  const words = olderWords(older, { online: navigator.onLine, once: older.once })
  if (!words) return null
  return (
    <div class="status-line dm-older" role="status">
      {older.busy && <Spinner />} {words.text} {words.button && <button type="button" class="small" onClick={() => older.load({ retry: true })}>{words.button}</button>}
    </div>
  )
}
