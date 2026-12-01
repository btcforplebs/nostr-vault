// Calls: the ring (incoming) and the ringback (outgoing), drawn with Web Audio so no sound file is fetched. A browser
// that hasn't been touched yet may keep audio off until the user taps; the incoming call screen and the system
// notification still show.
let ctx = null, timer = null, playing = null

function beep(freqs, ms) {
  const a = ctx
  if (!a) return
  const g = a.createGain()
  g.gain.setValueAtTime(0.0001, a.currentTime)
  g.gain.exponentialRampToValueAtTime(0.12, a.currentTime + 0.02)
  g.gain.exponentialRampToValueAtTime(0.0001, a.currentTime + ms / 1000)
  g.connect(a.destination)
  for (const f of freqs) {
    const o = a.createOscillator()
    o.frequency.value = f
    o.connect(g)
    o.start()
    o.stop(a.currentTime + ms / 1000 + 0.05)
  }
}

const PATTERNS = {
  // Incoming: two quick rings, then a pause.
  ring: { every: 3000, play: () => { beep([660, 880], 400); setTimeout(() => beep([660, 880], 400), 550) } },
  // Outgoing (what the caller hears while it rings): the long low tone of a phone line.
  ringback: { every: 4000, play: () => beep([440, 480], 1600) },
}

/** Start `kind` ("ring" or "ringback"); a different one replaces it. */
export function startRing(kind) {
  if (playing === kind) return
  stopRing()
  const p = PATTERNS[kind]
  const AC = globalThis.AudioContext ?? globalThis.webkitAudioContext
  if (!p || !AC) return
  try { ctx = ctx ?? new AC(); ctx.resume?.().catch?.(() => {}) } catch { return }
  playing = kind
  p.play()
  timer = setInterval(p.play, p.every)
  try { if (kind === "ring") globalThis.navigator?.vibrate?.([400, 200, 400]) } catch {}
}

export function stopRing() {
  clearInterval(timer); timer = null; playing = null
  try { globalThis.navigator?.vibrate?.(0) } catch {}
}
