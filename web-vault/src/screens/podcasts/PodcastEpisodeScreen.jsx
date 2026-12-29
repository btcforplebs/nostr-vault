// Publish an episode of your show from the web (Apple PodcastNewEpisodeView #3132; the Post fan's Episode, Apple #3172):
// your account is the show, so the episode (kind 54) is signed by you. The audio goes to every public server on your
// media list (net/audio-publish.js publishAudio). No show yet: Start your show first. Posted only when you press Publish.
import { useState } from "preact/hooks"
import { actionContext, publishAction } from "../../net/actions.js"
import { publishSame } from "../../net/send-again.js"
import { titleFromFile } from "../song/song-publish.js"
import { EMPTY_EPISODE, asMeBlocked, episodeProblem, episodeTemplate, findOwnShow, showFormFrom } from "./podcast-publish.js"
import { PictureField, formChanged, useAudioUpload, useLeaveForm, useOwnShow } from "./PodcastFields.jsx"
import { forgetForm, sameEachTry, useKept } from "./kept-form.js"
if (import.meta.env) import("../../styles/song-publish.css")

export function PodcastEpisodeScreen({ ctx = actionContext(), find = findOwnShow, publish = publishAction }) {
  const [own, again] = useOwnShow(ctx, find)
  const key = `${ctx?.session?.pubkey}:episode`
  const [form, setForm] = useKept(key, "form", EMPTY_EPISODE)
  const [art, setArt] = useState("none")
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const [done, setDone] = useState(false)
  const set = (k, v) => setForm(f => ({ ...f, [k]: v }))
  const [audioField, upload, resetUpload] = useAudioUpload(ctx, file => setForm(f => (f.title.trim() ? f : { ...f, title: titleFromFile(file.name) })), key)
  const uploading = upload.state === "sending" || art === "sending"
  const leave = useLeaveForm({ what: "this episode", key, uploading, dirty: !busy && !done && (formChanged(form, EMPTY_EPISODE) || upload.state !== "none" || art === "sending") })
  if (!ctx) return null
  const readOnly = !ctx.signer || ctx.signer.readOnly
  const found = own.found
  const showTitle = showFormFrom(found?.show).title
  const problem = episodeProblem(form, upload, art)
  const doPublish = async () => {
    setBusy(true); setErr("")
    const { id: guid, at: now } = sameEachTry(key, upload.audio)
    try { await publishSame(ctx, "episode", episodeTemplate(form, upload.audio, { guid, now }), { publish }); setDone(true); forgetForm(key) } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy(false) }
  }
  const another = () => { setForm(EMPTY_EPISODE); resetUpload(); setDone(false) }

  return (
    <main class="screen song-publish podcast-publish">
      <header class="screen-head"><button type="button" class="small" onClick={leave.back}>‹ Back</button><h2>Publish an episode</h2><span /></header>
      {readOnly ? <p class="card muted">Watch-only accounts can't publish. Sign in with your key or a signer to post an episode.</p>
        : own.state === "checking" ? <p class="card muted" role="status">Checking your relays for your show…</p>
        : found.slot === "unknown" ? <p class="card" role="alert">{asMeBlocked("unknown")} <button type="button" class="link" onClick={again}>Check again</button></p>
        : !found.show ? (
          <section class="card song-done">
            <h3>Start your show first</h3>
            <p class="muted small">Your episodes go out under your show. On the web your show is your account: signed by you, zaps to your lightning address.</p>
            <div class="song-row"><a class="button primary" href="#/show">Start your show</a></div>
          </section>
        ) : done ? (
          <section class="card song-done" role="status">
            <h3>Your episode is out.</h3>
            <p class="muted small">It shows under {showTitle || "your show"} in Podcasts.</p>
            <div class="song-row"><button type="button" class="primary" onClick={another}>Publish another</button><a class="button" href="#/feed">Done</a></div>
          </section>
        ) : (
          <form class="card song-form" onSubmit={e => { e.preventDefault(); if (!problem && !busy) doPublish() }}>
            <p class="muted small">Episode of <strong>{showTitle || "your show"}</strong> · <a href="#/show">Edit show</a></p>
            <label class="song-field"><span>Title</span><input name="title" value={form.title} onInput={e => set("title", e.currentTarget.value)} autocomplete="off" /></label>
            {audioField}
            <label class="song-field"><span>Description (optional)</span><textarea name="description" rows={2} value={form.description} onInput={e => set("description", e.currentTarget.value)} /></label>
            <label class="song-field"><span>Show notes (optional)</span><textarea name="notes" rows={4} value={form.notes} onInput={e => set("notes", e.currentTarget.value)} /></label>
            <PictureField ctx={ctx} label="Episode art (optional)" value={form.image} onChange={v => set("image", v)} onState={setArt} />
            <button type="submit" class="primary song-publish-btn" disabled={!!problem || busy} aria-busy={busy || undefined}>{busy ? "Publishing…" : "Publish episode"}</button>
            {problem && (upload.state !== "none" || form.title) && <p class="muted small">{problem}</p>}
            {err && <p class="small song-err" role="alert">{err}</p>}
          </form>
        )}
      {leave.dialog}
    </main>
  )
}
