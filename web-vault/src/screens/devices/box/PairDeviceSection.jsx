// Box › My Devices › Add a device: two-scan pairing with the box as the device that shows the code
// (docs/MESH_PAIRING_CONTRACT.md §8). The box has no camera, so it finishes with the four check words: the person
// checks them against the phone and taps They match, which also confirms the role shown. They match and Cancel answer
// for the pairing on screen; if another tab started a newer one, that one is shown for a fresh check. `api`: a boxApi
// (api-devices.js pairStart, pairStatus, pairConfirm, pairCancel). `onPaired`: called once a device is linked, so the
// device list reloads. `unsaved`: the box can't save that list now. The screen's words are pair-device.js; the code is drawn by components/QrCode.jsx.
import { useEffect, useRef, useState } from "preact/hooks"
import { QrCode } from "../../../components/QrCode.jsx"
import { changedLine, pairView, pairingChanged } from "../../../box/pair-device.js"

const POLL_MS = 2000

export function PairDeviceSection({ api, onPaired, unsaved = false, poll = POLL_MS }) {
  const [status, setStatus] = useState(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState(null)
  const [changed, setChanged] = useState(false)
  const [tick, setTick] = useState(0)
  const shown = useRef(null) // the status on screen, for the poll
  shown.current = status
  const turn = useRef(0) // goes up when an ask starts and ends, so a read from before or during one is dropped

  const ask = fn => {
    turn.current++; setBusy(true); setError(null); setChanged(false)
    return fn().then(setStatus, e => setError(String(e?.message ?? e))).finally(() => { turn.current++; setBusy(false) })
  }
  // They match or Cancel, for the pairing on screen. When the box refuses, show what it has now; a newer pairing is
  // only shown, never answered.
  const answer = fn => ask(async () => {
    try { return await fn(status) } catch (e) {
      const now = await api.pairStatus().catch(() => null)
      if (!now) throw e
      if (pairingChanged(status, now)) setChanged(true)
      else if (now.state !== "linked") setError(String(e?.message ?? e)) // linked: it was added, and the screen says how it went
      return now
    }
  })
  // While a code is shown, a device waits or someone else is adding one, ask the box every couple of seconds; the countdown ticks each second.
  useEffect(() => {
    if (!status || !["waiting", "hello", "busy"].includes(status.state)) return
    const read = () => {
      const at = turn.current
      api.pairStatus().then(now => {
        if (at !== turn.current || at % 2) return
        if (shown.current?.state === "hello" && pairingChanged(shown.current, now)) setChanged(true)
        setStatus(now)
      }, () => {})
    }
    const t = setInterval(read, poll)
    const c = setInterval(() => setTick(n => n + 1), 1000)
    return () => { clearInterval(t); clearInterval(c) }
  }, [status?.state, api, poll])
  useEffect(() => { if (status?.state === "linked" && status.acked > 0) onPaired?.() }, [status?.state])

  const v = pairView(status, Date.now(), { unsaved })
  void tick
  return (
    <div class="settings-rows box-pair" data-step={v.step}>
      <div class="settings-row box-row"><span class="settings-title">{v.title}</span>
        {v.canStart && <button type="button" class="small" disabled={busy} onClick={() => ask(api.pairStart)}>{v.step === "idle" ? "Add a device" : "Show a new code"}</button>}
        {v.canCancel && <button type="button" class="small" disabled={busy} onClick={() => answer(api.pairCancel)}>Cancel</button>}
      </div>
      <p class="muted small box-pad">{v.text}</p>
      {changed && v.step !== "idle" && <p class="error small box-pad" role="alert">{changedLine(v.step)}</p>}
      {v.step === "waiting" && v.code && <div class="box-pad box-pair-code">
        <QrCode text={v.code} label="Pairing code for your phone" size={220} />
        <p class="muted small">Expires in {v.secondsLeft} s. <span class="box-pair-text">{v.code}</span></p>
      </div>}
      {v.step === "hello" && <div class="box-pad">
        {v.canConfirm
          ? <>
            <p class="box-pair-words" aria-label="Check words">{v.words.map(w => <span key={w} class="box-pair-word">{w}</span>)}</p>
            <p class="small">{v.confirmText}</p>
            <button type="button" disabled={busy} onClick={() => answer(api.pairConfirm)}>They match: add this {v.roleWord}</button>
          </>
          : <p class="error small" role="alert">The box sent no check words for this device. Cancel and show a new code.</p>}
        <p class="muted small">{v.secondsLeft} s left.</p>
      </div>}
      {v.refusal && <p class="error small box-pad" role="alert">{v.refusal}</p>}
      {(error || v.error) && <p class="error small box-pad" role="alert">{error || v.error}</p>}
    </div>
  )
}
