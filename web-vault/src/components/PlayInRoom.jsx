// "Play in room" (room music step 2, Tod a04a8bbd; Android #3820 PlayInRoomButton.kt): beside every song in the Audio
// tab and in Now Playing, shown only while this page is live in a voice room where you may talk and nobody else's song
// is on. A press mixes the song into your microphone (net/groups-voice.js playMusic) and tells the room
// (nv.nowplaying); on the song you are already playing it reads "In room" and a press stops it. A normal press on the
// song is untouched: it still loads paused while the room is live (readers/player-guard.js).
import { useEffect, useState } from "preact/hooks"
import { currentRoom, onVoiceRoom, voiceRoomState } from "../net/groups-voice.js"
import { isPlayingChoice, trackChoice } from "../net/room-music-pick.js"

/** The live room you may play into, or null. */
export function useRoomForMusic() {
  const [room, setRoom] = useState(voiceRoomState)
  useEffect(() => onVoiceRoom(setRoom), [])
  return room && room.phase === "live" && room.canPublish ? room : null
}

/** `track`: a Music player item. `label`: the long words ("Play in room"), else the short pill ("▶ Room"). */
export function PlayInRoom({ track, label = false }) {
  const room = useRoomForMusic()
  const [busy, setBusy] = useState(false)
  const [why, setWhy] = useState("")
  if (!room) return null
  const choice = trackChoice(track)
  if (!choice) return null
  const playing = isPlayingChoice(room.music, choice)
  if (!playing && (room.nowPlaying ?? []).length) return null
  const press = async e => {
    e.stopPropagation()
    if (busy) return
    if (playing) { await currentRoom()?.stopMusic(); return }
    setBusy(true); setWhy("")
    const r = await currentRoom()?.playMusic(choice)
    setBusy(false)
    if (r) setWhy(r)
  }
  const text = busy ? "Starting…" : playing ? (label ? "Stop in room" : "♪ In room") : label ? "Play in room" : "▶ Room"
  return (
    <span class="play-in-room-wrap">
      <button type="button" class={`small play-in-room${playing ? " on" : ""}`} disabled={busy} onClick={press}
        aria-pressed={playing} aria-label={playing ? `Stop playing ${choice.title} in the voice room` : `Play ${choice.title} in the voice room`}>{text}</button>
      {why && <span class="status-line error small" role="alert">{why}</span>}
    </span>
  )
}
