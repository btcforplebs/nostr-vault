// Publish a song (kind 36787) under your own account from the web (Apple NewSongView #3147/#3223, Android NewSongPage
// #3224): title, artist, the audio file (hashed once, sent to every public server on your media list, BUD-04 mirrors:
// net/audio-publish.js publishAudio), cover art, album and track number, genre, lyrics or notes, and who shares its
// zaps (NIP-57 zap tags, SongSplitEditor.jsx). Opened from the Post fan's Song. Posted only when you press Publish.
import { useEffect, useRef, useState } from "preact/hooks"
import { actionContext, publishAction } from "../../net/actions.js"
import { publishAudio } from "../../net/audio-publish.js"
import { mediaServers, uploadPhoto } from "../../net/upload.js"
import { EMPTY_SONG, songProblem, songTemplate, titleFromFile } from "./song-publish.js"
import { SongSplitEditor } from "./SongSplitEditor.jsx"
if (import.meta.env) import("../../styles/song-publish.css")

export function SongPublishScreen({ ctx = actionContext() }) {
  const [form, setForm] = useState(EMPTY_SONG)
  const [upload, setUpload] = useState({ state: "none" }) // + name, rows, audio, error
  const [art, setArt] = useState({ state: "none" })
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const [done, setDone] = useState(false)
  const stop = useRef(null)
  useEffect(() => () => stop.current?.abort(), [])
  const set = (k, v) => setForm(f => ({ ...f, [k]: v }))
  const readOnly = !ctx?.signer || ctx.signer.readOnly
  if (!ctx) return null

  const pickAudio = async file => {
    if (!file) return
    stop.current?.abort()
    const s = new AbortController(); stop.current = s
    setErr("")
    if (!form.title.trim()) set("title", titleFromFile(file.name))
    setUpload({ state: "sending", name: file.name, rows: null })
    try {
      const audio = await publishAudio(file, { ctx, servers: await mediaServers(ctx), signal: s.signal, onRows: r => setUpload(u => ({ ...u, rows: r })) })
      if (!s.signal.aborted) setUpload(u => ({ ...u, state: "done", audio }))
    } catch (e) {
      if (!s.signal.aborted) setUpload(u => ({ ...u, state: "failed", error: String(e?.message ?? e) }))
    }
  }
  const pickArt = async file => {
    if (!file) return
    setArt({ state: "sending", name: file.name })
    try {
      const up = await uploadPhoto(file, { ctx, servers: await mediaServers(ctx) })
      set("art", up.url); setArt({ state: "done" })
    } catch (e) { setArt({ state: "failed", error: String(e?.message ?? e) }) }
  }
  const problem = songProblem(form, upload)
  const publish = async () => {
    setBusy(true); setErr("")
    try {
      await publishAction(ctx, songTemplate(form, upload.audio, ctx.session.pubkey))
      setDone(true)
    } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy(false) }
  }
  const again = () => { setForm(EMPTY_SONG); setUpload({ state: "none" }); setArt({ state: "none" }); setDone(false) }

  return (
    <main class="screen song-publish">
      <header class="screen-head"><button type="button" class="small" onClick={() => history.back()}>‹ Back</button><h2>Publish a song</h2><span /></header>
      {readOnly ? <p class="card muted">Watch-only accounts can't publish. Sign in with your key or a signer to post a song.</p>
        : done ? (
          <section class="card song-done" role="status">
            <h3>Your song is out.</h3>
            <p class="muted small">It shows in the Music tab and on your profile.</p>
            <div class="song-row"><button type="button" class="primary" onClick={again}>Publish another</button><a class="button" href="#/feed">Done</a></div>
          </section>
        ) : (
          <form class="card song-form" onSubmit={e => { e.preventDefault(); if (!problem && !busy) publish() }}>
            <label class="song-field"><span>Title</span><input name="title" value={form.title} onInput={e => set("title", e.currentTarget.value)} autocomplete="off" /></label>
            <label class="song-field"><span>Artist</span><input name="artist" value={form.artist} onInput={e => set("artist", e.currentTarget.value)} autocomplete="off" /></label>
            <div class="song-field">
              <span>Audio</span>
              <label class="song-file">{upload.name ?? "Choose an audio file"}
                <input type="file" name="audio" accept="audio/*,.mp3,.m4a,.ogg,.opus,.wav,.flac" disabled={upload.state === "sending"} onChange={e => pickAudio(e.currentTarget.files?.[0])} /></label>
              {upload.rows && <ul class="song-servers">{upload.rows.order.map(s => {
                const r = upload.rows.rows[s]
                return <li key={s} class={`song-server ${r.state}`}><span>{new URL(s).host}</span><span class="muted small">{r.state === "done" ? "Done" : r.state === "failed" ? (r.reason ?? "Failed") : r.state === "sending" ? "Sending…" : "Waiting"}</span></li>
              })}</ul>}
              {upload.state === "failed" && <p class="small song-err" role="alert">{upload.error}</p>}
              {upload.audio?.vaultNote && <p class="muted small">{upload.audio.vaultNote}</p>}
            </div>
            <div class="song-field">
              <span>Cover art</span>
              <div class="song-art-row">
                {form.art ? <img class="song-art" src={form.art} alt="Cover art" referrerpolicy="no-referrer" /> : <span class="song-art empty" aria-hidden="true" />}
                <label class="song-file small">{art.state === "sending" ? "Uploading…" : form.art ? "Change" : "Choose a picture"}
                  <input type="file" name="art" accept="image/*" disabled={art.state === "sending"} onChange={e => pickArt(e.currentTarget.files?.[0])} /></label>
                {form.art && <button type="button" class="small" onClick={() => { set("art", ""); setArt({ state: "none" }) }}>Remove</button>}
              </div>
              {art.state === "failed" && <p class="small song-err" role="alert">{art.error}</p>}
            </div>
            <div class="song-row">
              <label class="song-field grow"><span>Album (optional)</span><input name="album" value={form.album} onInput={e => set("album", e.currentTarget.value)} autocomplete="off" /></label>
              <label class="song-field track"><span>Track no.</span><input name="track" inputmode="numeric" value={form.track} onInput={e => set("track", e.currentTarget.value)} autocomplete="off" /></label>
            </div>
            <label class="song-field"><span>Genre (optional)</span><input name="genre" value={form.genre} onInput={e => set("genre", e.currentTarget.value)} autocomplete="off" /></label>
            <label class="song-field"><span>Lyrics or notes (optional)</span><textarea name="notes" rows={4} value={form.notes} onInput={e => set("notes", e.currentTarget.value)} /></label>
            <SongSplitEditor splits={form.splits} owner={ctx.session.pubkey} onChange={v => set("splits", v)} />
            <button type="submit" class="primary song-publish-btn" disabled={!!problem || busy} aria-busy={busy || undefined}>{busy ? "Publishing…" : "Publish song"}</button>
            {problem && (upload.state !== "none" || form.title) && <p class="muted small">{problem}</p>}
            {err && <p class="small song-err" role="alert">{err}</p>}
          </form>
        )}
    </main>
  )
}
