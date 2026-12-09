// Who is talking in a voice room, by face and name (Logen 1ec19747): the mini bar and the room's header both show up to
// 3 talkers' faces and "Alice is talking". Rules: net/voice-minimise.js talkersPick (built on speakerPick). In the boot
// bundle (the mini bar uses it), so it keeps to profiles.js and no Avatar. Apple: Views/Groups/VoiceTalkingFaces.swift.
import { useEffect, useRef, useState } from "preact/hooks"
import { getProfile } from "../net/profiles.js"
import { talkerFaces, talkersPick, talkingLine } from "../net/voice-minimise.js"

/** The talkers now, re-read when a hold or a dwell ends (no timer while nothing is changing). `live`: false gives none. */
export function useTalkers(room, me, live = true) {
  const ref = useRef(null)
  const [, wake] = useState(0)
  const t = live ? talkersPick({ speakers: room?.speakers ?? [], here: room?.here ?? [], me, now: Date.now(), last: ref.current }) : null
  ref.current = t
  useEffect(() => {
    if (t?.wakeIn == null) return
    const id = setTimeout(() => wake(n => n + 1), t.wakeIn + 20)
    return () => clearTimeout(id)
  }, [t?.talkers.join(" "), t?.wakeIn != null && Math.round(Date.now() + t.wakeIn)])
  return t
}

/** A talker's name for the line: their profile name, else "Someone" (a name loads nothing from a stranger's host). */
export const talkerName = pk => { const p = getProfile(pk); return p?.display_name || p?.name || "Someone" }

/** The line for these talkers, or null. */
export const lineFor = (t, short = false) => t ? talkingLine(t.talkers.map(talkerName), { short }) : null

/** Up to 3 overlapped faces, lead first; `shows`: voiceFaceShown. Only talkers outside your web: `fallback` (the
 *  group's picture). Nobody: null. */
export function TalkingFaces({ talkers, shows, size = 28, fallback = null }) {
  if (!talkers?.talkers.length) return null
  const faces = talkerFaces(talkers.talkers, shows)
  if (!faces.length) return <span class="voice-talkers" aria-hidden="true">{fallback}</span>
  const face = faces.length === 1 ? size : Math.round(size * 0.8)
  return (
    <span class="voice-talkers" aria-hidden="true" style={{ height: size, "--face": `${face}px` }}>
      {faces.map((pk, i) => <Face key={pk} pk={pk} z={faces.length - i} />)}
    </span>
  )
}

function Face({ pk, z }) {
  const src = getProfile(pk)?.picture || ""
  const [broken, setBroken] = useState(false)
  const name = talkerName(pk)
  return src && !broken
    ? <img class="voice-talker-face" style={{ zIndex: z }} src={src} alt="" onError={() => setBroken(true)} />
    : <span class="voice-talker-face voice-talker-letter" style={{ zIndex: z }}>{(name.trim()[0] ?? "?").toUpperCase()}</span>
}
