// The last of a new person's first steps: what happens next, and Start Exploring, which uploads the photo, signs the
// first events and starts sending them. What was skipped isn't signed at all.
import { useState } from "preact/hooks"
import { NEW_ACCOUNT_RELAYS, newAccountTemplates, signAll } from "../../net/new-account.js"
import { keepSending } from "../../net/first-publish.js"
import { endNewPerson } from "../../net/new-person.js"
import { oweTour } from "../../net/first-run.js"
import { DEFAULT_MEDIA_SERVERS, uploadPhoto } from "../../net/upload.js"

const NO_PHOTO = "Your photo couldn't be uploaded, so it was left out. Start without it and add one later in your profile, or go back and pick it again."

/** The photo kept as a data: link, as a file again. */
export function photoFile(dataUrl) {
  const bytes = Uint8Array.from(atob(dataUrl.split(",")[1]), c => c.charCodeAt(0))
  return new File([bytes], "profile.jpg", { type: "image/jpeg" })
}

/** `choices`: { name, photo, picture, follows, relays }, relays [] when that step was skipped. `picture`: the photo's link once a server has it. */
export function StartStep({ session, signer, person, choices, set, onDone, upload = uploadPhoto, send = keepSending }) {
  const [busy, setBusy] = useState("")
  const [err, setErr] = useState("")
  const { photo, follows, relays } = choices, name = choices.name.trim()
  const start = async () => {
    setErr("")
    try {
      setBusy("Getting ready…")
      if (await person.existing) { endNewPerson(session.pubkey); return onDone(null) }
      let { picture } = choices
      if (photo && !picture) {
        setBusy("Uploading your photo…")
        try { picture = (await upload(photoFile(photo), { ctx: { signer, session }, servers: DEFAULT_MEDIA_SERVERS })).url } catch (e) {
          if (e?.appCode) throw e // the key was locked, or they said no: not the photo's fault
          set({ photo: null }); setErr(NO_PHOTO); setBusy(""); return
        }
        set({ picture })
      }
      setBusy("Saving your choices…")
      // Dated at least a day before the key was made, and older the later this is finished, so a list saved anywhere else
      // always wins, even if this computer's clock was up to a day ahead (net/new-person.js).
      const at = 2 * person.at - Math.floor(Date.now() / 1000) - 86400
      const events = await signAll(signer, session.pubkey, newAccountTemplates({ name, picture, follows, relays, at }))
      // Kept here and sent until a relay takes each one, also after the app was closed (net/first-publish.js).
      if (events.length) send(session.pubkey, events, { relays: relays.length ? relays : NEW_ACCOUNT_RELAYS })
      oweTour(session.pubkey) // before the steps end: a reload from here on still shows the tour (net/first-run.js)
      endNewPerson(session.pubkey)
      onDone(events)
    } catch (e) { setErr(String(e?.message ?? e)); setBusy("") }
  }
  return (
    <>
      <img src="./icon.svg" alt="" class="onboard-logo" width="56" height="56" />
      <h1 class="onboard-title">Welcome to Nostr!</h1>
      <p class="onboard-sub">Here's what happens when you start:</p>
      <ul class="onboard-summary">
        <li>{name || photo ? `Your profile${name ? `, ${name},` : ""} is published, so people can find you.` : "You have no name or photo yet. Add them any time in your profile."}</li>
        <li>You follow {follows.length} people, so your feed has posts right away.</li>
        <li>{relays.length ? `Your posts are shared through ${relays.length} ${relays.length === 1 ? "server" : "servers"}.` : "You haven't picked servers, so Nostr Vault uses its usual ones. Pick yours any time in Settings › Relays."}</li>
        <li>Your secret key stays on this computer, locked with your password.</li>
      </ul>
      {err && <p class="error small" role="alert">{err}</p>}
      <button type="button" class="primary onboard-main" disabled={!!busy} aria-busy={!!busy || undefined} onClick={start}>{busy || "Start Exploring"}</button>
    </>
  )
}
