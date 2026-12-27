// Settings › Relays › "Check well-known relays" on a box (NV for Linux): the box's engine keeps the setting and does the
// check (box/api-relays.js), so this page never asks those relays itself (components/useExtraRelays.js). The switch
// shows only what the box answered: it can't be used before that, nor while a change is on its way.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { boxApi } from "../../box/api.js"
import { WELL_KNOWN } from "../../net/dm-extra-switch.js"
import { WellKnownRelaysView } from "./WellKnownRelaysSection.jsx"

export const BOX_WELL_KNOWN_NOTE = "When your vault starts, and when you turn this on, it also looks for messages on these relays, for every account on this box. They can see the box's internet address and which accounts it checks messages for, but not what the messages say. Old-style messages show who wrote to whom."
export const NOT_FIRST = "Only the box's first account can change this."
const STARTING = "Your vault is still starting. Try again in a moment."
const WHY = {
  400: "The box couldn't read this change, so nothing was saved. Reload the page, then try again.",
  401: "The box didn't accept this sign-in. Check the time on this device, then try again.",
  403: NOT_FIRST,
  409: "Your vault is moving to another disk. You can change this when the move ends.",
  503: "Your vault isn't running yet. Try again in a moment.",
}
/** Why it didn't work. A signer's own words ("You said no…") stay as they are; fetch's own ("Failed to fetch") don't. */
export const whyNot = e => WHY[e?.status] ?? (e instanceof TypeError ? "The box didn't answer. Check that it's on, then try again." : String(e?.message ?? e))
/** The box said no before anything changed, or nothing was sent. After anything else the change may have been made. */
const unchanged = e => [400, 401, 403, 409].includes(e?.status) || !!e?.fixed

/** `account`: the box vault's boxAccountCheck. -> its state: undefined until the box answers. */
function useAccountState(account) {
  const [state, setState] = useState(account?.state)
  useEffect(() => { if (!account) return; setState(account.state); return account.subscribe(n => setState(n.state)) }, [account])
  return account ? state : null
}

export function BoxWellKnownRelaysSection({ ctx, api: given }) {
  const api = useMemo(() => given ?? boxApi({ signer: ctx.signer }), [given, ctx.signer])
  const readOnly = !!ctx.signer?.readOnly
  const account = useAccountState(ctx.vault?.account)
  const other = account === "signedIn" || account === "watchOnly" || account === "none" // never asked to sign for a 403
  const may = !readOnly && !other && account !== undefined
  const [view, setView] = useState(null) // the box's last answer; null: not known
  const [busy, setBusy] = useState("") // "", "reading", "saving"
  const [err, setErr] = useState("")
  const turn = useRef(0) // answers to an account or page that is gone are dropped

  const read = async mine => {
    try { const v = await api.wellKnownRelays(); if (turn.current === mine) setView(v); return "" }
    catch (e) { if (turn.current === mine) setView(null); return whyNot(e) }
  }
  const load = async () => {
    const mine = ++turn.current
    setBusy("reading"); setErr("")
    const why = await read(mine)
    if (turn.current === mine) { setErr(why); setBusy("") }
  }
  useEffect(() => {
    setView(null); setErr(""); setBusy("")
    if (may) load()
    return () => { turn.current++ }
  }, [api, may])

  const change = async e => {
    const box = e.currentTarget, want = box.checked
    box.checked = !!view?.on // until the box says otherwise
    if (!view?.ready || busy) return
    const mine = ++turn.current
    setBusy("saving"); setErr("")
    let why = ""
    try {
      const v = await api.setWellKnownRelays(want)
      if (turn.current === mine) setView(v)
      if (!v.saved) why = `The box couldn't save this${v.on === want ? "" : `, so it's still ${v.on ? "on" : "off"}`}. Is its disk full?`
    } catch (e) {
      why = whyNot(e)
      if (!unchanged(e) && turn.current === mine) await read(mine)
    }
    if (turn.current === mine) { setErr(why); setBusy("") }
  }

  if (readOnly) return null
  const asking = busy === "reading" || (!other && !busy && !view && !err)
  const why = other ? NOT_FIRST : err || (view && !view.ready ? STARTING : "")
  return (
    <WellKnownRelaysView on={!!view?.on} disabled={!view?.ready || !!busy} busy={!!busy} onChange={change} note={BOX_WELL_KNOWN_NOTE} relays={view?.relays ?? WELL_KNOWN} err={other ? "" : why}>
      {other && <p class="settings-note muted small">{NOT_FIRST}</p>}
      {(busy || asking) && <p class="settings-note muted small" role="status">{asking ? "Asking the box…" : "Saving… Your signer may ask you first."}</p>}
      {may && !busy && !asking && !view?.ready && <div class="settings-note row"><button type="button" onClick={load}>Try again</button></div>}
    </WellKnownRelaysView>
  )
}
