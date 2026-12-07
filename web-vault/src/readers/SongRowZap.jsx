// A Nostr song row's Zap (RESEARCH/NV_MUSIC_TAB_CHECK_2026_12_07.md fix 9; Apple NostrTrackList, Android twin): the
// same zap as Now Playing's (AudioZap: pays the song's author, names the song with ["a", address]), beside the play
// button. When the artist's profile has loaded and names no lightning address, the row says so instead of hiding it.
import { AudioZap, NoZapNote } from "./AudioZap.jsx"
import { trackTarget } from "./audio-comments.js"
import { useProfile } from "../components/useProfile.js"

/** `checked`: the artists' profiles were asked for (NostrMusicSection), so a missing lightning address is real. */
export function SongRowZap({ track, checked }) {
  const pk = track?.author
  const profile = useProfile(pk)
  if (!pk || track.source?.kind !== "nostrTrack") return null
  if (profile?.lud16) return <span class="song-row-zap"><AudioZap pubkey={pk} target={trackTarget(track.source.id)} /></span>
  if (!checked) return null
  return <NoZapNote name={profile?.name || track.artist} />
}

