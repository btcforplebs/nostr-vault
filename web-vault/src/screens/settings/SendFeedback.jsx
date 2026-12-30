// Settings › About › Send feedback (Apple SendFeedbackView): five optional questions that go to the Nostr Vault
// account as one ordinary private message (net/dms.js sendMessage), only when Send is pressed. A send that fails says
// why and keeps the answers; its "Not sent" bubble is taken out of Messages, as the form is where it's tried again.
import { useState } from "preact/hooks"
import { dropFailed, sendFailure, sendMessage, sendRefusal } from "../../net/dms.js"
import { APP_VERSION } from "../../net/settings.js"
import { BOX } from "../../box/mode.js"
import { FEEDBACK_INTRO, FEEDBACK_QUESTIONS, FEEDBACK_RECIPIENT, feedbackAnswered, feedbackDeviceLine, feedbackMessage } from "../../net/feedback-form.js"

/** The button under About's "contact the developer" text. */
export const SendFeedbackButton = () => <a class="button small send-feedback-open" href="#/settings/feedback">Send feedback</a>

/** `send`, `to` and `device` are for tests. */
export function SendFeedbackPage({ ctx, send = sendMessage, to = FEEDBACK_RECIPIENT, device = feedbackDeviceLine(APP_VERSION, { linux: BOX }) }) {
  const [answers, setAnswers] = useState({})
  const [addsDevice, setAddsDevice] = useState(true)
  const [progress, setProgress] = useState({ state: "idle" }) // idle | sending | sent | failed (with `why`)
  const busy = progress.state === "sending"
  const submit = async e => {
    e.preventDefault()
    const text = feedbackMessage(answers, { device, addsDevice })
    if (!text || busy) return
    const refused = sendRefusal(ctx, to, text)
    if (refused) return setProgress({ state: "failed", why: sendFailure(refused) })
    setProgress({ state: "sending" })
    try {
      await send(ctx, to, text)
      setProgress({ state: "sent" })
    } catch (err) {
      if (err?.failedId) dropFailed(err.failedId)
      setProgress({ state: "failed", why: sendFailure(err) })
    }
  }
  return (
    <main class="screen settings send-feedback">
      <header class="screen-head"><a class="button small" href="#/settings">‹ Settings</a><h2>Send feedback</h2><span style="width: 92px" /></header>
      {progress.state === "sent" ? (
        <div class="send-feedback-sent" role="status">
          <svg viewBox="0 0 24 24" width="44" height="44" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="12" cy="12" r="10" /><path d="M7.5 12.5l3 3 6-6.5" /></svg>
          <h3>Sent. Thank you!</h3>
          <p class="muted small">If Nostr Vault answers, you'll see it in Messages.</p>
          <a class="button" href="#/settings">Done</a>
        </div>
      ) : (
        <form onSubmit={submit}>
          <p class="settings-note muted small">{FEEDBACK_INTRO}</p>
          {FEEDBACK_QUESTIONS.map(q => (
            <label key={q.id} class="send-feedback-question">
              <span>{q.text}</span>
              <textarea rows="3" placeholder="Optional" value={answers[q.id] ?? ""} disabled={busy}
                onInput={e => { const v = e.currentTarget.value; setAnswers(a => ({ ...a, [q.id]: v })) }} />
            </label>
          ))}
          <label class="send-feedback-device">
            <input type="checkbox" role="switch" checked={addsDevice} disabled={busy} onChange={e => setAddsDevice(e.currentTarget.checked)} />
            <span><span>Add app version and device</span><span class="muted small">{device}</span></span>
          </label>
          <p class="settings-note muted small">Nothing else is added.</p>
          {progress.state === "failed" && <p class="settings-note error small send-feedback-failed" role="alert">Not sent. Your answers are still here. {progress.why}</p>}
          {busy && <p class="settings-note muted small" role="status">Sending…</p>}
          <div class="send-feedback-actions">
            <button type="submit" class="primary" disabled={!feedbackAnswered(answers) || busy}>Send</button>
          </div>
        </form>
      )}
    </main>
  )
}
