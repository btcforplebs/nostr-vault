// Box screen, Storage: the vault folder, how full its disk is, and Move vault to…. `state`: the storage call's
// { value } | { error }; `status`: the status call's value, for the move that runs; `onMoved` reloads both when a move
// starts or ends.
import { useEffect, useRef, useState } from "preact/hooks"
import { Part, Row, Meter, DISK_FULL } from "./Parts.jsx"
import { MoveProgress, isMoving } from "./MoveProgress.jsx"
import { bytes } from "../format.js"

export function StorageSection({ api, state, status, onMoved }) {
  const storage = state?.value
  return (
    <Part title="Storage" state={state}>
      {storage && <Storage api={api} storage={storage} status={status} onMoved={onMoved} />}
    </Part>
  )
}

// How to get a drive into /mnt, the only place the vault can move to (linux/README.md has the same, and says more).
const MOUNT = `lsblk -f
sudo mkdir -p /mnt/ssd
sudo mount /dev/sda1 /mnt/ssd
sudo mkdir /mnt/ssd/nostr-vault
sudo chown nvvault: /mnt/ssd/nostr-vault`

function Storage({ api, storage, status, onMoved }) {
  const move = status?.move, running = isMoving(move)
  const [moving, setMoving] = useState(false)
  const [path, setPath] = useState("")
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState(null) // { ok, text }
  const was = useRef(running)
  useEffect(() => { if (was.current && !running) { setMsg(null); onMoved() } was.current = running }, [running])
  const start = async e => {
    e.preventDefault()
    if (typeof confirm === "function" && !confirm(`Move your vault from ${storage.path} to ${path.trim()}? The box stops serving while it copies.`)) return
    setBusy(true); setMsg(null)
    try { const r = await api.move(path.trim()); setMsg({ ok: true, text: r.message || `Moving your vault to ${r.path || path.trim()}.` }); setMoving(false); onMoved() }
    catch (err) { setMsg({ ok: false, text: String(err?.message ?? err) }) }
    setBusy(false)
  }
  return (
    <div class="settings-rows">
      <Row label="Vault folder" value={storage.path || "—"} />
      <Meter label="Used" used={storage.used} total={storage.total} full={DISK_FULL} />
      <Row label="Free" value={bytes(storage.free)} />
      <MoveProgress move={move} />
      {storage.move_off ? <p class="muted small box-pad">{status?.update_via ? "This box's app store manages its disk, so the vault stays where it is." : "This vault can't move to another drive: it stays in the folder its app gave it."}</p>
        : running ? null
        : !moving ? <button type="button" class="settings-row box-action" onClick={() => setMoving(true)}>Move vault to…</button>
        : <form class="box-form" onSubmit={start}>
          <label class="field"><span>New folder on the box</span>
            <input value={path} onInput={e => setPath(e.currentTarget.value)} placeholder="/mnt/ssd/nostr-vault" autocapitalize="off" spellcheck={false} />
          </label>
          <p class="muted small">Pick a new or empty folder on a drive that is mounted in /mnt.</p>
          <details class="small"><summary>How to get a drive into /mnt</summary>
            <p class="muted">Run these in a terminal on the box. The first one lists your drives: put your drive's name where it says /dev/sda1. The drive has to be formatted as ext4 or another Linux format.</p>
            <pre>{MOUNT}</pre>
            <p class="muted">Then type /mnt/ssd/nostr-vault above. To have the drive there again after a restart, add it to /etc/fstab too, or your vault can't start.</p>
          </details>
          <div class="box-buttons">
            <button type="button" class="small" onClick={() => setMoving(false)} disabled={busy}>Cancel</button>
            <button type="submit" class="small primary" disabled={busy || !path.trim()} aria-busy={busy || undefined}>{busy ? "Moving…" : "Move"}</button>
          </div>
        </form>}
      {msg && !(msg.ok && running) && <p class={`small box-pad ${msg.ok ? "muted" : "error"}`} role={msg.ok ? "status" : "alert"}>{msg.text}</p>}
    </div>
  )
}
