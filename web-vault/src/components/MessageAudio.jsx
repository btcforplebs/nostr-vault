// Audio in a message (net/message-audio.js), as a row of one height with a play button. Nothing is loaded for it, not even
// its length, until play is tapped (play-audio.js); then the player bar has it, as it has a song.
import { useEffect, useRef, useState } from "preact/hooks"
import { playAudio } from "./play-audio.js"
import { sizeText } from "./DmPhoto.jsx"
import { current, onPlayer, playerState } from "../readers/player.js"
if (import.meta.env) import("../styles/message-card.css")

/** How the player stands with the item `id`: { on: it has it, playing, error }. */
export function usePlaying(id) {
  const [, setTick] = useState("")
  const read = () => { const s = playerState(), on = !!id && current(s)?.id === id; return { on, playing: on && s.playing, error: on ? s.error : "" } }
  useEffect(() => { const f = () => setTick(JSON.stringify(read())); f(); return onPlayer(f) }, [id])
  return read()
}

export const PlayGlyph = ({ playing }) => (
  <span class="msg-play" aria-hidden="true"><svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor"><path d={playing ? "M7 5h4v14H7zM13 5h4v14h-4z" : "M8 5v14l11-7z"} /></svg></span>
)

export function MessageAudio({ audio: a }) {
  const { playing, error } = usePlaying(a.id)
  const [step, setStep] = useState("") // "" | "failed" | how much of a locked file has arrived
  const loading = useRef(null)
  useEffect(() => () => loading.current?.abort(), []) // leaving the chat stops a download, not what plays
  const tap = async e => {
    e.stopPropagation()
    if (loading.current) return
    const stop = loading.current = new AbortController()
    if (a.locked && !playing) setStep("Loading…")
    try {
      await playAudio(a, { signal: stop.signal, onProgress: (n, all) => setStep(`Loading… ${sizeText(n)}${all > 0 ? ` of ${sizeText(all)}` : ""}`) })
      setStep("")
    } catch { setStep(stop.signal.aborted ? "" : "failed") } finally { loading.current = null }
  }
  const words = step === "failed" ? "This audio couldn't load. Tap to try again" : step || error || [a.host, a.size && sizeText(a.size)].filter(Boolean).join(" · ")
  return (
    <span class="msg-card msg-audio">
      <button type="button" class="msg-card-main" onClick={tap} aria-pressed={playing} aria-label={`${playing ? "Pause" : "Play"} audio from ${a.host}`}>
        <PlayGlyph playing={playing} />
        <span class="msg-card-label">Audio</span>
        <span class="msg-audio-text" role="status">{words}</span>
      </button>
    </span>
  )
}
