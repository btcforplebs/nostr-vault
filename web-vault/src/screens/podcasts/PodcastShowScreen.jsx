// Start or edit your podcast show from the web, "Publish as me" (Apple PodcastShowEditorView #3132): the show is your
// account, so its 10154 is signed by you and zaps go to your own lightning address. One show per account (10154 is
// replaceable): the page checks your relays first and edits the show you have. A show with its own key is published
// from the phone or a box (net/audio-publish.js SHOW_KEY_ELSEWHERE). Posted only when you press Publish.
import { useEffect, useRef, useState } from "preact/hooks"
import { actionContext } from "../../net/actions.js"
import { EMPTY_SHOW, asMeBlocked, findOwnShow, publishShow, rebasedForm, showFormFrom, showProblem } from "./podcast-publish.js"
import { PictureField, formChanged, useLeaveForm, useOwnShow } from "./PodcastFields.jsx"
import { isNewer } from "../../readers/podcasts/podcast-host-claims.js"
import { forgetForm, keep, keptOf } from "./kept-form.js"
if (import.meta.env) import("../../styles/song-publish.css")

export function PodcastShowScreen({ ctx = actionContext(), find = findOwnShow, publish: send = publishShow }) {
  const [own, again] = useOwnShow(ctx, find)
  const key = `${ctx?.session?.pubkey}:show`
  const [form, setForm] = useState(() => keptOf(key, "form") ?? EMPTY_SHOW)
  const [art, setArt] = useState("none")
  const out = useRef(null) // the show that went out when its list didn't: Publish again finishes it, as an edit
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const [done, setDone] = useState(false)
  const found = own.found
  const editing = !!found?.show
  // The show's own words fill the form. Changes kept from before (kept-form.js) go on top, also when the show was edited
  // elsewhere since; `of` is the show they were made to. A relay can still give the copy from before it: `of` stays then.
  useEffect(() => {
    const of = keptOf(key, "of")
    if (found && of && isNewer(of, found.show)) { out.current = of; return }
    if (!found?.show || of?.id === found.show.id) return
    out.current = null
    setForm(of ? rebasedForm(form, of, found.show) : showFormFrom(found.show))
    if (of) { keep(key, "form", rebasedForm(form, of, found.show)); keep(key, "of", found.show) }
  }, [found])
  // Discard keeps a show that went out without its list: the next Publish still finishes it.
  const base = showFormFrom(out.current ?? found?.show)
  const discard = () => { const of = out.current; forgetForm(key); if (of) { keep(key, "form", showFormFrom(of)); keep(key, "of", of) } }
  const leave = useLeaveForm({ what: editing ? "your show's changes" : "this show", key, uploading: art === "sending", dirty: !!found && !busy && !done && (formChanged(form, base) || art === "sending"), onDiscard: discard })
  if (!ctx) return null
  const readOnly = !ctx.signer || ctx.signer.readOnly
  const set = (k, v) => setForm(f => { const next = { ...f, [k]: v }; keep(key, "form", next); keep(key, "of", out.current ?? found?.show); return next })
  const problem = showProblem(form, art)
  const blocked = found && asMeBlocked(found.slot)
  // Only the list is left to send. The form now stands on the show that went out, with what was typed meanwhile.
  const wentOut = show => {
    out.current = show
    setForm(f => { const next = showFormFrom(show); for (const k in next) if (f[k] !== form[k]) next[k] = f[k]; keep(key, "form", next); keep(key, "of", show); return next })
  }
  const publish = async () => {
    setBusy(true); setErr("")
    try { await send(ctx, form, out.current ? { ...found, show: out.current } : found); setDone(true); forgetForm(key) } catch (e) { if (e?.show) wentOut(e.show); setErr(String(e?.message ?? e)) } finally { setBusy(false) }
  }

  return (
    <main class="screen song-publish podcast-publish">
      <header class="screen-head"><button type="button" class="small" onClick={leave.back}>‹ Back</button><h2>{editing ? "Your show" : "Start your show"}</h2><span /></header>
      {readOnly ? <p class="card muted">Watch-only accounts can't publish. Sign in with your key or a signer to start a show.</p>
        : own.state === "checking" ? <p class="card muted" role="status">Checking your relays for your show…</p>
        : blocked ? <p class="card" role="alert">{blocked} <button type="button" class="link" onClick={again}>Check again</button></p>
        : done ? (
          <section class="card song-done" role="status">
            <h3>{editing ? "Your show is saved." : "Your show is out."}</h3>
            <p class="muted small">It's your account, so your episodes are signed by you and zaps reach your lightning address.</p>
            <div class="song-row"><a class="button primary" href="#/episode">Publish an episode</a><a class="button" href="#/feed">Done</a></div>
          </section>
        ) : (
          <form class="card song-form" onSubmit={e => { e.preventDefault(); if (!problem && !busy) publish() }}>
            <p class="muted small">{editing ? "This show is your account. Changes replace what listeners see." : "Published as you: the show is your account, its episodes are signed by you and zaps go to your lightning address. One show per account."}</p>
            <label class="song-field"><span>Title</span><input name="title" value={form.title} onInput={e => set("title", e.currentTarget.value)} autocomplete="off" /></label>
            <label class="song-field"><span>Description (optional)</span><textarea name="description" rows={3} value={form.description} onInput={e => set("description", e.currentTarget.value)} /></label>
            <PictureField ctx={ctx} label="Cover art" value={form.image} onChange={v => set("image", v)} onState={setArt} />
            <label class="song-field"><span>Website (optional)</span><input name="website" type="url" inputmode="url" value={form.website} onInput={e => set("website", e.currentTarget.value)} autocomplete="off" /></label>
            <div class="song-row">
              <label class="song-field grow"><span>Category (optional)</span><input name="category" value={form.category} onInput={e => set("category", e.currentTarget.value)} autocomplete="off" /></label>
              <label class="song-field track"><span>Language</span><input name="language" placeholder="en" value={form.language} onInput={e => set("language", e.currentTarget.value)} autocomplete="off" /></label>
            </div>
            <button type="submit" class="primary song-publish-btn" disabled={!!problem || busy} aria-busy={busy || undefined}>{busy ? "Publishing…" : editing ? "Save show" : "Publish show"}</button>
            {problem && form.title !== "" && <p class="muted small">{problem}</p>}
            {err && <p class="small song-err" role="alert">{err}</p>}
          </form>
        )}
      {leave.dialog}
    </main>
  )
}
