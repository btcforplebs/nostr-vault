// Publish a song (kind 36787) under your own account from the web (Apple NewSongView #3147/#3223, Android NewSongPage
// #3224): title, artist, the audio file (hashed once, sent to every public server on your media list, BUD-04 mirrors:
// net/audio-publish.js publishAudio), cover art, album and track number, genre, lyrics or notes, and who shares its
// zaps (NIP-57 zap tags, SongSplitEditor.jsx). Opened from the Post fan's Song. Posted only when you press Publish.
import { useState } from "preact/hooks"
import { actionContext } from "../../net/actions.js"
import { publishSame } from "../../net/send-again.js"
import { EMPTY_SONG, songProblem, songTemplate, titleFromFile } from "./song-publish.js"
import { SongSplitEditor } from "./SongSplitEditor.jsx"
import { PictureField, formChanged, useAudioUpload, useLeaveForm } from "../podcasts/PodcastFields.jsx"
import { forgetForm, sameEachTry, useKept } from "../podcasts/kept-form.js"
if (import.meta.env) import("../../styles/song-publish.css")

export function SongPublishScreen({ ctx = actionContext() }) {
  const key = `${ctx?.session?.pubkey}:song`
  const [form, setForm] = useKept(key, "form", EMPTY_SONG)
  const [art, setArt] = useState("none")
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const [done, setDone] = useState(false)
  const set = (k, v) => setForm(f => ({ ...f, [k]: v }))
  const [audioField, upload, resetUpload] = useAudioUpload(ctx, file => { setErr(""); setForm(f => (f.title.trim() ? f : { ...f, title: titleFromFile(file.name) })) }, key)
  const uploading = upload.state === "sending" || art === "sending"
  const leave = useLeaveForm({ what: "this song", key, uploading, dirty: !busy && !done && (formChanged(form, EMPTY_SONG) || upload.state !== "none" || art === "sending") })
  const readOnly = !ctx?.signer || ctx.signer.readOnly
  if (!ctx) return null
  const problem = songProblem(form, upload, art)
  const publish = async () => {
    setBusy(true); setErr("")
    try {
      await publishSame(ctx, "song", songTemplate(form, upload.audio, ctx.session.pubkey, { d: sameEachTry(key, upload.audio).id }))
      setDone(true); forgetForm(key)
    } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy(false) }
  }
  const again = () => { setForm(EMPTY_SONG); resetUpload(); setArt("none"); setDone(false) }

  return (
    <main class="screen song-publish">
      <header class="screen-head"><button type="button" class="small" onClick={leave.back}>‹ Back</button><h2>Publish a song</h2><span /></header>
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
            {audioField}
            <PictureField ctx={ctx} label="Cover art" value={form.art} onChange={v => set("art", v)} onState={setArt} />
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
      {leave.dialog}
    </main>
  )
}
