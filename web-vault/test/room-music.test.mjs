// Room music (RESEARCH/NV_ROOM_MUSIC_2026_12_16.md "Narrowed scope"): the nv.nowplaying wire (plain text, song naddr
// or https URL, empty = stopped), the room sending it to everyone and to each newcomer, the song mixed into the one
// microphone track (no second track), Mute while music plays, Stop putting the plain mic back, and the Music player
// held paused while a room is live.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { naddrEncode } from "nostr-tools/nip19"
import { NOWPLAYING_TOPIC, cleanLink, decodeNowPlaying, encodeNowPlaying, keepPresent, linkTarget, withNowPlaying } from "../src/net/room-nowplaying.js"
import { isPlayingChoice, trackChoice, urlItem, wavlakeTrackId } from "../src/net/room-music-pick.js"
import { joinVoiceRoom } from "../src/net/groups-voice.js"
import { ROOM_MUSIC_GAIN, roomMusic } from "../src/net/room-music.js"
import { ROOM_HOLD_TEXT, holdPlayerForRoom, roomHoldsPlayer } from "../src/readers/player-guard.js"
import { element, playList, playerState, play, toggle, resetPlayer } from "../src/readers/player.js"

const me = getPublicKey(generateSecretKey()), stranger = getPublicKey(generateSecretKey())
const naddr = naddrEncode({ kind: 36787, pubkey: stranger, identifier: "song-1", relays: ["wss://relay.example"] })
const enc = s => new TextEncoder().encode(s)

// ---- The wire ----

test("wire: a song naddr or an https URL, plain text; empty = stopped; anything else is dropped", () => {
  assert.deepEqual(decodeNowPlaying(enc(`nostr:${naddr}`), NOWPLAYING_TOPIC), { link: `nostr:${naddr}` })
  assert.deepEqual(decodeNowPlaying(enc("https://blossom.example/abc.mp3"), NOWPLAYING_TOPIC), { link: "https://blossom.example/abc.mp3" })
  assert.deepEqual(decodeNowPlaying(new Uint8Array(0), NOWPLAYING_TOPIC), { link: "" })
  assert.equal(decodeNowPlaying(enc(`nostr:${naddr}`), "nostr.reaction"), null, "another topic")
  assert.equal(decodeNowPlaying(enc(JSON.stringify({ link: naddr })), NOWPLAYING_TOPIC), null, "no JSON")
  assert.equal(decodeNowPlaying(enc("http://plain.example/a.mp3"), NOWPLAYING_TOPIC), null, "https only")
  assert.equal(decodeNowPlaying(enc("https://a.example/x y.mp3"), NOWPLAYING_TOPIC), null)
  const note = naddrEncode({ kind: 30023, pubkey: stranger, identifier: "article" })
  assert.equal(decodeNowPlaying(enc(`nostr:${note}`), NOWPLAYING_TOPIC), null, "an naddr that isn't a song")
  assert.equal(decodeNowPlaying(enc("https://a.example/" + "x".repeat(1100)), NOWPLAYING_TOPIC), null, "over 1024")
  assert.equal(decodeNowPlaying(new Uint8Array([0xff, 0xfe]), NOWPLAYING_TOPIC), null, "not UTF-8")
  assert.deepEqual([...encodeNowPlaying("")], [])
  assert.equal(new TextDecoder().decode(encodeNowPlaying(`nostr:${naddr}`)), `nostr:${naddr}`)
  assert.equal(encodeNowPlaying("ftp://x"), null)
  assert.equal(cleanLink(naddr), "", "a bare naddr without nostr: is not the wire")
})

test("wire: link targets, newest first, a leaver's entry goes", () => {
  assert.equal(linkTarget(`nostr:${naddr}`).kind, "song")
  assert.equal(linkTarget(`nostr:${naddr}`).ref.d, "song-1")
  assert.deepEqual(linkTarget("https://x.example/My%20Song.mp3"), { kind: "url", url: "https://x.example/My%20Song.mp3", name: "My Song" })
  assert.equal(linkTarget(`https://x.example/${"a".repeat(64)}.mp3`).name, "Audio file")
  let l = withNowPlaying([], "a", "https://x.example/1.mp3", 1)
  l = withNowPlaying(l, "b", "https://x.example/2.mp3", 2)
  assert.deepEqual(l.map(p => p.from), ["b", "a"])
  l = withNowPlaying(l, "b", "", 3)
  assert.deepEqual(l.map(p => p.from), ["a"])
  assert.deepEqual(keepPresent(l, ["c"]), [])
})

test("Play in room choices: any song in Audio or the player; a Nostr song tells its naddr, Wavlake its page, a file its URL", () => {
  const nostr = trackChoice({ id: `36787:${me}:theirs`, title: "Theirs", artist: "Them", mediaUrl: "https://cdn.example/t.mp3", source: { kind: "nostrTrack", id: `36787:${me}:theirs` } })
  assert.match(nostr.link, /^nostr:naddr1/); assert.equal(nostr.url, "https://cdn.example/t.mp3"); assert.equal(nostr.title, "Theirs")
  const id = "47373ed5-c701-4f82-89c5-950f76e17b30"
  const wl = trackChoice({ id, title: "W", artist: "A", mediaUrl: "https://op3.dev/e/https://cdn.example/w.mp3" })
  assert.equal(wl.link, `https://wavlake.com/track/${id}`)
  assert.equal(trackChoice(urlItem("https://x.example/a.mp3", "a")).link, "https://x.example/a.mp3")
  assert.equal(trackChoice(urlItem("http://192.168.1.5/a.mp3", "a")).link, "") // plays, nobody else can open it
  // Not into a room: live streams, videos, podcast episodes, web pages, nothing to play.
  assert.equal(trackChoice({ id: "l", live: true, mediaUrl: "https://x/l.m3u8" }), null)
  assert.equal(trackChoice({ id: "v", video: true, mediaUrl: "https://x/v.mp4" }), null)
  assert.equal(trackChoice({ id: "e", mediaUrl: "https://x/e.mp3", source: { kind: "episode", id: "g" } }), null)
  assert.equal(trackChoice({ id: "w", mediaUrl: "https://x/w", source: { kind: "web", id: "w" } }), null)
  assert.equal(trackChoice({ id: "n", mediaUrl: "blob:x" }), null)
  assert.equal(isPlayingChoice({ url: wl.url }, wl), true)
  assert.equal(isPlayingChoice(null, wl), false)
  assert.equal(urlItem("https://x/a.mp3", "a").mediaUrl, "https://x/a.mp3")
})

test("a Wavlake page link from another app names its track", () => {
  const id = "47373ed5-c701-4f82-89c5-950f76e17b30"
  assert.equal(wavlakeTrackId(`https://wavlake.com/track/${id}`), id)
  assert.equal(wavlakeTrackId(`https://embed.wavlake.com/track/${id.toUpperCase()}`), id)
  assert.equal(wavlakeTrackId(`https://wavlake.com/album/${id}`), null)
  assert.equal(wavlakeTrackId(`https://evilwavlake.com/track/${id}`), null)
  assert.equal(wavlakeTrackId("https://wavlake.com/track/nope"), null)
})

// ---- WebAudio and LiveKit, in memory ----

function fakeWebAudio() {
  const log = [], gains = []
  const node = name => ({ name, gain: { value: 1 }, to: [], connect(n) { this.to.push(n.name ?? n); log.push(`${name}->${n.name ?? n}`) }, disconnect() { log.push(`${name}-x`) } })
  const mixed = { kind: "audio", readyState: "live", stop() { this.readyState = "ended" } }
  class AudioContext {
    constructor() { this.destination = { name: "speakers" }; this.closed = false }
    createMediaElementSource() { return node("song") }
    createMediaStreamDestination() { const n = node("dest"); n.stream = { getAudioTracks: () => [mixed] }; return n }
    createGain() { const n = node(`gain${this.gains?.length ?? 0}`); (this.gains ??= []).push(n); gains.push(n); return n }
    createMediaStreamSource() { return node("mic") }
    async resume() {}
    close() { this.closed = true; log.push("closed") }
  }
  let failPlay = false
  class Audio {
    constructor() { this.on = {} }
    addEventListener(k, f) { this.on[k] = f }
    async play() { if (failPlay) throw new Error("CORS"); this.playing = true }
    pause() { this.playing = false }
    removeAttribute() {}
  }
  let gum = 0
  const getUserMedia = async () => { gum++; return { getAudioTracks: () => [{ kind: "audio", readyState: "live", stop() { this.readyState = "ended" } }] } }
  globalThis.MediaStream = class { constructor(t) { this.tracks = t } }
  Object.defineProperty(globalThis, "navigator", { value: { ...(globalThis.navigator ?? {}), mediaDevices: { getUserMedia } }, configurable: true, writable: true })
  return { deps: { AudioContext, Audio, getUserMedia }, log, gains, mixed, gum: () => gum, failNext: v => { failPlay = v } }
}

function fakeLivekit() {
  const made = []
  const RoomEvent = { TrackSubscribed: "ts", TrackUnsubscribed: "tu", ParticipantConnected: "pc", ParticipantDisconnected: "pd", ActiveSpeakersChanged: "as", Disconnected: "d", TrackPublished: "tp", TrackUnpublished: "tup", TrackMuted: "tm", TrackUnmuted: "tun", DataReceived: "dr" }
  class Room {
    constructor() {
      this.handlers = {}; this.remoteParticipants = new Map(); this.sent = []; this.published = []; this.unpublished = []; made.push(this)
      const room = this
      this.micTrack = null
      this.localParticipant = {
        setMicrophoneEnabled: async on => {
          if (!room.micTrack) room.micTrack = { pub: { isMuted: false }, replaced: [], mediaStreamTrack: { readyState: "live", stop() { this.readyState = "ended" } },
            async replaceTrack(t, o) { this.replaced.push([t, o]); this.mediaStreamTrack = t }, async unmute() { this.pub.isMuted = false } }
          room.micTrack.pub.isMuted = !on
          if (!on) room.micTrack.mediaStreamTrack.stop()
        },
        getTrackPublication: () => room.micTrack ? { track: room.micTrack, get isMuted() { return room.micTrack.pub.isMuted } } : undefined,
        publishTrack: async (t, o) => { room.published.push([t, o]); room.micTrack = { pub: { isMuted: false }, mediaStreamTrack: t, replaced: [], async replaceTrack(n, x) { this.replaced.push([n, x]); this.mediaStreamTrack = n }, async unmute() {} } },
        unpublishTrack: async t => { room.unpublished.push(t); room.micTrack = null },
        publishData: async (bytes, o) => { room.sent.push({ text: new TextDecoder().decode(bytes), ...o }) },
      }
    }
    on(name, fn) { this.handlers[name] = fn; return this }
    fire(name, ...a) { this.handlers[name]?.(...a) }
    async connect() {}
    async disconnect() {}
  }
  return { made, mod: { Room, RoomEvent, Track: { Kind: { Audio: "audio", Video: "video" }, Source: { Microphone: "microphone" } } } }
}
const ref = { relay: "wss://groups.example", id: "runners" }
const creds = () => ({ serverUrl: "wss://lk.example", token: "t", identity: me + ":ab", canPublish: true })

test("room: Play music muted publishes the mix as the microphone, tells the room, then each newcomer alone; Stop takes it down", async () => {
  const wa = fakeWebAudio(); Object.assign(globalThis, wa.deps)
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref })
  const room = lk.made[0]
  assert.equal(roomHoldsPlayer(), true, "a live room holds the Music player")
  assert.equal(await h.playMusic({ url: "https://cdn.example/m.mp3", link: `nostr:${naddr}`, title: "Song" }), null)
  assert.equal(room.published.length, 1, "one track")
  assert.equal(room.published[0][1].source, "microphone")
  assert.equal(room.published[0][0], wa.mixed)
  assert.deepEqual(h.state.music, { link: `nostr:${naddr}`, title: "Song", url: "https://cdn.example/m.mp3" })
  assert.equal(h.state.muted, true, "the mic stays muted")
  assert.equal(wa.gum(), 0, "and isn't asked for")
  assert.ok(wa.log.includes("gain1->speakers") || wa.log.some(x => x.endsWith("->speakers")), "the player hears it")
  assert.deepEqual(room.sent.at(-1), { text: `nostr:${naddr}`, reliable: true, topic: NOWPLAYING_TOPIC })
  room.remoteParticipants.set("x", { identity: stranger + ":zz" })
  room.fire("pc", { identity: stranger + ":zz" })
  assert.deepEqual(room.sent.at(-1), { text: `nostr:${naddr}`, reliable: true, topic: NOWPLAYING_TOPIC, destinationIdentities: [stranger + ":zz"] })
  await h.stopMusic()
  assert.equal(h.state.music, null)
  assert.equal(room.unpublished.length, 1, "muted: the track goes, as a muted mic's does")
  assert.deepEqual(room.sent.at(-1), { text: "", reliable: true, topic: NOWPLAYING_TOPIC })
  assert.ok(wa.log.includes("closed"))
  await h.leave()
  assert.equal(roomHoldsPlayer(), false)
})

test("room: music with the mic on mixes it in; Mute stops only the voice; Stop puts the plain mic back", async () => {
  const wa = fakeWebAudio(); Object.assign(globalThis, wa.deps)
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref })
  const room = lk.made[0]
  await h.setMuted(false)
  const rawMic = room.micTrack.mediaStreamTrack
  await h.playMusic({ url: "https://cdn.example/m.mp3", link: "https://cdn.example/m.mp3", title: "m" })
  assert.equal(room.published.length, 0, "no second track: the mic publication carries the mix")
  assert.deepEqual(room.micTrack.replaced[0], [wa.mixed, { userProvidedTrack: true }])
  assert.ok(wa.log.includes("mic->gain0") || wa.log.some(x => x.startsWith("mic->")), "the voice is in the mix")
  await h.setMuted(true)
  assert.equal(h.state.muted, true)
  assert.equal(rawMic.readyState, "ended", "the browser's mic light goes off")
  assert.equal(room.micTrack.pub.isMuted, false, "the published track stays on: it carries the music")
  await h.setMuted(false)
  assert.equal(wa.gum(), 1, "unmute asks for the mic again")
  const songGain = wa.gains.find(g => wa.log.includes(`song->${g.name}`)), micGain = wa.gains.find(g => wa.log.includes(`mic->${g.name}`))
  assert.equal(ROOM_MUSIC_GAIN, 0.35)
  assert.equal(songGain.gain.value, ROOM_MUSIC_GAIN, "the song goes in at 0.35 (about -9 dB)")
  assert.ok(songGain.to.includes("dest"), "before it mixes into the mic")
  assert.equal(micGain.gain.value, 1, "the voice level is unchanged")
  await h.stopMusic()
  const [back, opts] = room.micTrack.replaced.at(-1)
  assert.equal(back.readyState, "live"); assert.deepEqual(opts, { userProvidedTrack: false })
  await h.leave()
})

test("room: one at a time; someone else's now-playing shows, stops, and leaves with them; a song that won't load changes nothing", async () => {
  const wa = fakeWebAudio(); Object.assign(globalThis, wa.deps)
  const lk = fakeLivekit()
  const h = await joinVoiceRoom({ livekit: lk.mod, creds: creds(), ref })
  const room = lk.made[0]
  const them = { identity: stranger + ":zz" }
  room.remoteParticipants.set("x", them); room.fire("pc", them)
  room.fire("dr", enc(`nostr:${naddr}`), them, 0, NOWPLAYING_TOPIC)
  assert.deepEqual(h.state.nowPlaying.map(p => [p.from, p.link]), [[stranger, `nostr:${naddr}`]])
  assert.match(await h.playMusic({ url: "https://cdn.example/m.mp3", link: "", title: "m" }), /Someone else is playing/)
  room.fire("dr", enc(""), them, 0, NOWPLAYING_TOPIC)
  assert.deepEqual(h.state.nowPlaying, [])
  room.fire("dr", enc("https://x.example/a.mp3"), them, 0, NOWPLAYING_TOPIC)
  room.fire("dr", enc("https://x.example/b.mp3"), undefined, 0, NOWPLAYING_TOPIC)
  assert.equal(h.state.nowPlaying.length, 1, "no participant: dropped")
  room.remoteParticipants.delete("x"); room.fire("pd", them)
  assert.deepEqual(h.state.nowPlaying, [], "gone with them")
  wa.failNext(true)
  assert.match(await h.playMusic({ url: "https://nocors.example/m.mp3", link: "", title: "m" }), /didn't load/)
  assert.equal(room.published.length, 0); assert.equal(h.state.music, null)
  await h.leave()
})

test("room: a song that ends by itself stops and tells the room", async () => {
  const wa = fakeWebAudio(); Object.assign(globalThis, wa.deps)
  let ended
  const m = roomMusic({ room: new (fakeLivekit().mod.Room)(), Track: { Source: { Microphone: "microphone" } }, onEnd: () => { ended = true }, deps: { ...wa.deps, Audio: class extends wa.deps.Audio { constructor() { super(); globalThis.lastSong = this } } } })
  await m.start("https://cdn.example/m.mp3")
  globalThis.lastSong.on.ended()
  assert.equal(ended, true)
  m.dispose()
})

// ---- The Music player held by the room ----

function fakeAudio() {
  const on = {}
  return { paused: true, currentTime: 0, duration: NaN, src: "", plays: 0, addEventListener: (k, f) => { on[k] = f }, removeAttribute(k) { if (k === "src") this.src = "" }, load() {},
    play() { this.paused = false; this.plays++; on.play?.(); return Promise.resolve() }, pause() { if (!this.paused) { this.paused = true; on.pause?.() } }, fire: k => on[k]?.() }
}

test("player guard: in a room a tapped song loads paused and Play says why; going live pauses; leaving lets it play", () => {
  holdPlayerForRoom(false)
  resetPlayer(); const a = element(fakeAudio)
  playList([{ id: "1", title: "1", artist: "A", mediaUrl: "https://c/1.mp3", duration: 10 }], 0)
  assert.equal(a.paused, false)
  holdPlayerForRoom(true)
  assert.equal(a.paused, true, "a room going live pauses the player")
  playList([{ id: "2", title: "2", artist: "A", mediaUrl: "https://c/2.mp3", duration: 10 }], 0)
  assert.equal(a.src, "https://c/2.mp3"); assert.equal(a.paused, true, "loaded, not playing")
  assert.equal(playerState().error, ROOM_HOLD_TEXT)
  play(); toggle()
  assert.equal(a.paused, true)
  a.play() // media keys or anything else: stopped at once
  assert.equal(a.paused, true)
  holdPlayerForRoom(false)
  assert.equal(playerState().error, "")
  play()
  assert.equal(a.paused, false)
  resetPlayer()
})
