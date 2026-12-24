// A new person's name and photo, both optional. Nothing is uploaded until the last step (StartStep.jsx).
import { useState } from "preact/hooks"
import { nameInput } from "../../net/new-account.js"
import { SECRET_KEY_BLOCKED, holdsSecretKey } from "../../net/secret-key-leak.js"

export function ProfileStep({ name, photo, onName, onPhoto, onContinue, onSkip }) {
  const [err, setErr] = useState("")
  // A secret key pasted as the name: said here, Continue held, the text left to take out.
  const keyInName = holdsSecretKey(name)
  const pick = async e => {
    const file = e.currentTarget.files?.[0]
    e.currentTarget.value = ""
    if (!file) return
    try { onPhoto(await profileJPEG(file)); setErr("") } catch { setErr("Couldn't read that photo. Try another.") }
  }
  return (
    <>
      <h1 class="onboard-title">Your Profile</h1>
      <p class="onboard-sub">This is how people will see you. You can change it later.</p>
      <label class="onboard-photo">
        <input type="file" accept="image/*" class="sr-only" onChange={pick} />
        <span class="onboard-photo-disc">{photo ? <img src={photo} alt="" /> : <CameraIcon />}</span>
        <span>{photo ? "Change Photo" : "Add Photo"}</span>
      </label>
      {err && <p class="error small" role="alert">{err}</p>}
      <label class="field">
        <span>Name</span>
        <input value={name} onInput={e => onName(nameInput(e.currentTarget.value))} placeholder="Your name" autocomplete="nickname" />
      </label>
      {keyInName && <p class="error small" role="alert">{SECRET_KEY_BLOCKED}</p>}
      <button type="button" class="primary onboard-main" disabled={keyInName} onClick={() => { if (!keyInName) onContinue() }}>Continue</button>
      <button type="button" class="onboard-skip" onClick={onSkip}>Skip for Now</button>
    </>
  )
}

const CameraIcon = () => <svg viewBox="0 0 24 24" width="30" height="30" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 8h3l2-3h6l2 3h3a1 1 0 0 1 1 1v10a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V9a1 1 0 0 1 1-1z" /><circle cx="12" cy="13.5" r="3.5" /></svg>

/** A JPEG no larger than 512px on its longest side, as a data: link, so it can be kept while the app is closed. Drawing
 *  it on a canvas leaves the original's metadata, location included, behind. */
export async function profileJPEG(file, maxPixel = 512) {
  const bitmap = await createImageBitmap(file)
  const scale = Math.min(1, maxPixel / Math.max(bitmap.width, bitmap.height))
  const canvas = document.createElement("canvas")
  canvas.width = Math.max(1, Math.round(bitmap.width * scale))
  canvas.height = Math.max(1, Math.round(bitmap.height * scale))
  canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height)
  bitmap.close?.()
  const url = canvas.toDataURL("image/jpeg", 0.85)
  if (!url.startsWith("data:image/jpeg")) throw new Error("no image")
  return url
}
