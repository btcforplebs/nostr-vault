// Music into a group voice room (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md "Narrowed scope"): the song is mixed into the
// player's own microphone track with WebAudio, so there is still one audio track, its source is still `microphone`
// (the face lights up while it plays) and nothing changes on the server. The player hears the song through the page;
// everyone else hears it as the player's voice, with the player talking over it.
//
//   song <audio> ─► music gain ─┬─► MediaStreamDestination ─► the published microphone track
//                               └─► speakers (the player hears it)
//   raw microphone ─► mic gain ─┘   (echo cancel, noise suppression and auto gain run on the mic before the mix)
//
// Mute while music plays stops the raw microphone (the browser's mic light goes off) and leaves the published track
// unmuted, so the music carries on (stopMicTrackOnMute would stop the music too). Stop puts the raw microphone back on
// the publication when it is on, else takes the track down, as a muted mic is.
// `deps` is for tests: { AudioContext, Audio, getUserMedia }.

/** The song's level going into the mix (and the player's speakers): 0.35, about -9 dB, so voices stay on top.
 *  Apple (Tidy) and Android (Tao) use the same value. The microphone's level is not changed. */
export const ROOM_MUSIC_GAIN = 0.35

/** The microphone's processing while music plays: the room's own audioCaptureDefaults. */
export const MIC_CAPTURE = Object.freeze({ echoCancellation: true, noiseSuppression: true, autoGainControl: true })

const browserDeps = () => ({
  AudioContext: globalThis.AudioContext ?? globalThis.webkitAudioContext,
  Audio: globalThis.Audio,
  getUserMedia: c => globalThis.navigator.mediaDevices.getUserMedia(c),
})

/**
 * One song playing into `room` (a livekit-client Room, connected). `Track`: livekit-client's Track (for its Source).
 * `onEnd()`: the song finished by itself. -> { start(url, { micOn }), setMicOn(on), stop(), dispose() }
 */
export function roomMusic({ room, Track, onEnd = () => {}, deps = browserDeps() }) {
  let ctx = null, el = null, dest = null, micGain = null, micSource = null, rawMic = null, done = false
  const lp = room.localParticipant
  const micPub = () => lp.getTrackPublication?.(Track.Source.Microphone)

  const unplugMic = () => {
    try { micSource?.disconnect() } catch {}
    micSource = null
  }
  const plugMic = track => {
    unplugMic()
    rawMic = track
    if (!track || !ctx) return
    micSource = ctx.createMediaStreamSource(new MediaStream([track]))
    micSource.connect(micGain)
  }
  const teardown = () => {
    unplugMic()
    if (el) { try { el.pause() } catch {} try { el.removeAttribute("src"); el.load?.() } catch {} }
    try { ctx?.close() } catch {}
    ctx = el = dest = micGain = null
  }

  return {
    /** Starts `url` (https, CORS open: Blossom sends `*`) into the room. `micOn`: the room's mic is unmuted now.
     *  Throws when the song can't load; nothing in the room changed then. */
    async start(url, { micOn = false } = {}) {
      ctx = new deps.AudioContext()
      el = new deps.Audio()
      el.crossOrigin = "anonymous" // without CORS the mix would be silence: the load fails instead
      el.preload = "auto"
      el.src = url
      el.addEventListener("ended", () => { if (!done) onEnd() })
      const song = ctx.createMediaElementSource(el)
      dest = ctx.createMediaStreamDestination()
      micGain = ctx.createGain()
      const musicGain = ctx.createGain()
      musicGain.gain.value = ROOM_MUSIC_GAIN
      song.connect(musicGain)
      musicGain.connect(dest)
      musicGain.connect(ctx.destination)
      micGain.connect(dest)
      try {
        await ctx.resume?.()
        await el.play()
      } catch (e) { teardown(); throw e }
      const mixed = dest.stream.getAudioTracks()[0]
      const pub = micPub()
      if (pub?.track) {
        // The room's microphone, when it is on, goes into the mix; the publication carries the mix from now on.
        const live = micOn && !pub.isMuted && pub.track.mediaStreamTrack?.readyState === "live" ? pub.track.mediaStreamTrack : null
        await pub.track.replaceTrack(mixed, { userProvidedTrack: true })
        if (live) plugMic(live)
        if (pub.isMuted) await pub.track.unmute()
      } else {
        await lp.publishTrack(mixed, { source: Track.Source.Microphone })
      }
    },
    /** Mute (false) or unmute (true) the player's voice while the music keeps going. Throws when the browser refuses. */
    async setMicOn(on) {
      if (!on) { unplugMic(); rawMic?.stop(); rawMic = null; return }
      if (rawMic?.readyState === "live") return
      const stream = await deps.getUserMedia({ audio: { ...MIC_CAPTURE } })
      plugMic(stream.getAudioTracks()[0])
    },
    /** Stops the song and gives the room its plain microphone back (on if it was on, else none). */
    async stop() {
      if (done) return
      done = true
      const mic = rawMic?.readyState === "live" ? rawMic : null
      unplugMic()
      const pub = micPub()
      try {
        if (pub?.track && mic) await pub.track.replaceTrack(mic, { userProvidedTrack: false })
        else if (pub?.track) await lp.unpublishTrack(pub.track)
      } catch {}
      rawMic = null
      teardown()
    },
    /** The room is going: stop everything, put nothing back. */
    dispose() {
      done = true
      unplugMic()
      rawMic?.stop(); rawMic = null
      teardown()
    },
    get micOn() { return rawMic?.readyState === "live" },
  }
}
