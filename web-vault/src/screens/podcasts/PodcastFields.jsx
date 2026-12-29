// Fields the show and episode forms share (PodcastShowScreen.jsx, PodcastEpisodeScreen.jsx), drawn as the Song form
// draws them (styles/song-publish.css): a picture picker and an audio picker with one row per media server.
import { useEffect, useRef, useState } from "preact/hooks"
import { publishAudio } from "../../net/audio-publish.js"
import { mediaServers, uploadPhoto } from "../../net/upload.js"
import { useLeaveDraft } from "../../components/LeaveDraft.jsx"
import { opensOver } from "../../net/leave-guard.js"
import { goBack } from "../../components/nav-depth.js"
import { forgetForm, keep, keptOf } from "./kept-form.js"

/** The file picked in `input`, which is then emptied: the same file can be picked again after it failed. */
const fileOf = input => { const f = input.files?.[0]; input.value = ""; return f }

/** A picture, uploaded to the account's media servers as it's picked. `value` is its link, `onChange(url)`;
 *  `onState("none" | "sending" | "done" | "failed")` follows the upload, so Publish can wait for it. Remove, another pick
 *  or leaving the page stops an upload, also one the signer says yes to later. */
export function PictureField({ ctx, label, value, onChange, onState }) {
  const [art, setArtNow] = useState({ state: "none" })
  const setArt = a => { setArtNow(a); onState?.(a.state) }
  const stop = useRef(null)
  useEffect(() => () => stop.current?.abort(), [])
  const pick = async file => {
    if (!file) return
    stop.current?.abort()
    const { signal } = stop.current = new AbortController()
    setArt({ state: "sending" })
    try { const up = await uploadPhoto(file, { ctx, servers: await mediaServers(ctx), signal }); if (!signal.aborted) { onChange(up.url); setArt({ state: "done" }) } }
    catch (e) { if (!signal.aborted) setArt({ state: "failed", error: String(e?.message ?? e) }) }
  }
  return (
    <div class="song-field">
      <span>{label}</span>
      <div class="song-art-row">
        {value ? <img class="song-art" src={value} alt={label} referrerpolicy="no-referrer" /> : <span class="song-art empty" aria-hidden="true" />}
        <label class="song-file small">{art.state === "sending" ? "Uploading…" : value ? "Change" : "Choose a picture"}
          <input type="file" accept="image/*" disabled={art.state === "sending"} onChange={e => pick(fileOf(e.currentTarget))} /></label>
        {(value || art.state === "failed" || art.state === "sending") && <button type="button" class="small" onClick={() => { stop.current?.abort(); onChange(""); setArt({ state: "none" }) }}>Remove</button>}
      </div>
      {art.state === "failed" && <p class="small song-err" role="alert">{art.error}</p>}
    </div>
  )
}

/** The audio file: hashed once and sent to every public server on the account's media list (publishAudio).
 *  `key`: the form it belongs to (kept-form.js), so a finished upload is still there when the form is opened again.
 *  -> [field, upload, reset]; `upload` is { state, name?, rows?, audio?, error? }. `onPicked(file)` runs as it's chosen. */
export function useAudioUpload(ctx, onPicked, key) {
  const [upload, setUpload] = useState(() => keptOf(key, "audio") ?? { state: "none" })
  useEffect(() => { keep(key, "audio", upload.state === "done" ? upload : undefined) }, [upload.state])
  const stop = useRef(null)
  useEffect(() => () => stop.current?.abort(), [])
  const pick = async file => {
    if (!file) return
    stop.current?.abort()
    const s = new AbortController(); stop.current = s
    onPicked?.(file)
    setUpload({ state: "sending", name: file.name, rows: null })
    try {
      const audio = await publishAudio(file, { ctx, servers: await mediaServers(ctx), signal: s.signal, onRows: r => setUpload(u => ({ ...u, rows: r })) })
      if (!s.signal.aborted) setUpload(u => ({ ...u, state: "done", audio }))
    } catch (e) {
      if (!s.signal.aborted) setUpload(u => ({ ...u, state: "failed", error: String(e?.message ?? e) }))
    }
  }
  const field = (
    <div class="song-field">
      <span>Audio</span>
      <label class="song-file">{upload.name ?? "Choose an audio file"}
        <input type="file" name="audio" accept="audio/*,.mp3,.m4a,.ogg,.opus,.wav,.flac" disabled={upload.state === "sending"} onChange={e => pick(fileOf(e.currentTarget))} /></label>
      {upload.rows && <ul class="song-servers">{upload.rows.order.map(s => {
        const r = upload.rows.rows[s]
        return <li key={s} class={`song-server ${r.state}`}><span>{new URL(s).host}</span><span class="muted small">{r.state === "done" ? "Done" : r.state === "failed" ? (r.reason ?? "Failed") : r.state === "sending" ? "Sending…" : "Waiting"}</span></li>
      })}</ul>}
      {upload.state === "failed" && <p class="small song-err" role="alert">{upload.error}</p>}
      {upload.audio?.vaultNote && <p class="muted small">{upload.audio.vaultNote}</p>}
    </div>
  )
  return [field, upload, () => { stop.current?.abort(); setUpload({ state: "none" }) }]
}

/** The account's own show, looked up once as the page opens: { state: "checking" | "done", found? }, and `again()`. */
export function useOwnShow(ctx, find) {
  const [own, setOwn] = useState({ state: "checking" })
  const look = () => {
    setOwn({ state: "checking" })
    let live = true
    find(ctx).then(found => { if (live) setOwn({ state: "done", found }) }, () => { if (live) setOwn({ state: "done", found: { show: null, list: null, slot: "unknown" } }) })
    return () => { live = false }
  }
  useEffect(look, [ctx?.session?.pubkey])
  return [own, look]
}

/** Whether `form` differs from `was`, field by field. */
export const formChanged = (form, was) => Object.keys(was).some(k => JSON.stringify(form[k]) !== JSON.stringify(was[k]))

/** Asks "Discard <what>?" before Back, a swipe or closing the tab loses a form. Another page opened over it (a tab,
 *  "Edit show") doesn't ask: the form is kept (kept-form.js) and Back finds it as it was, unless something is still
 *  uploading, which leaving stops. -> { back(), dialog } */
export function useLeaveForm({ what, key, dirty, uploading, onDiscard = () => forgetForm(key) }) {
  const sending = useRef(false); sending.current = uploading
  const leave = useLeaveDraft({ dirty, stays: () => opensOver() && !sending.current, title: `Discard ${what}?`, note: "Nothing here has been published.", onDiscard })
  return { back: () => leave.ask(goBack), dialog: leave.dialog }
}
