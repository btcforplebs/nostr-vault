import { meshHost } from "../net/mesh-host.js"
import { useState } from "preact/hooks"
import { useProfile } from "./useProfile.js"
import { useSmallSrc } from "./small-image.js"
import { constellationUrl } from "./constellation.js"
import { hostSmall } from "./grid-thumb.js"
import { useLiveRing, openLiveOnClick } from "./useLiveRing.js"
import { lowDataOn } from "../net/low-data.js"
import { avatarPlan } from "../net/media-policy.js"

/** Round avatar; `ring` draws the accent ring (profile header, active Profile tab). `load` false: the blank disc
 *  only, so a stranger's picture host (any server they name in their kind 0) learns nothing when it draws. Someone
 *  whose profile has no picture (or whose picture fails) gets their constellation (constellation.js), drawn here,
 *  nothing fetched; before their profile arrives the plain disc stays. A gated stranger keeps the disc too, unless the
 *  caller passes `stars` (Logen 2026-11-21, notification faces): then their constellation, still never their picture. */
export function Avatar({ pubkey, size = 40, ring = false, load = true, stars = false, liveTap = true }) {
  const p = useProfile(pubkey)
  // On air: the red ring, and a click opens the stream (useLiveRing.js). `liveTap` false inside the player itself.
  const live = useLiveRing(pubkey)
  const tap = live && liveTap ? { onClickCapture: openLiveOnClick(live), title: "Live now: opens their stream", role: "button", "aria-label": "Live now, opens their stream" } : {}
  // Remember which URL failed, not just "failed": a newer kind 0 with a working picture must get its chance.
  const [broken, setBroken] = useState("")
  // The host's own small copy where it makes one (nostr.build /resp/240p/, blossom.band ?w=320: grid-thumb.js), not the
  // original upload (runtime weight round 2: 26 MB of avatars in a 10-minute visit, one a 5.7 MB PNG drawn at 40 px). A
  // copy that fails falls back to the original once, then to the constellation.
  const [copyBroken, setCopyBroken] = useState("")
  const style = { width: size, height: size }
  const cls = (ring ? "avatar ring" : "avatar") + (live ? " live-ring" : "")
  // Low data (media-policy.js avatarPlan): the host's small copy only; with none, the constellation, nothing fetched.
  const want = load && p?.picture && broken !== p.picture && !meshHost(p.picture) ? p.picture : null
  const copy = want && copyBroken !== want ? hostSmall(want) : undefined
  const pic = want && avatarPlan({ small: !!copy, lowData: lowDataOn() }) !== "none" ? want : null
  const fail = () => (copy ? setCopyBroken(pic) : setBroken(pic))
  // Drawn at its own size, not the original's (a GIF as a still that plays on hover): small-image.js. Avatars go
  // first in the media engine's queue.
  const small = useSmallSrc(pic ? copy ?? pic : null, { box: { w: size, h: size }, fit: "cover", pri: 0 })
  if (pic && !small.ready) return <div ref={small.ref} class={cls} style={style} {...tap} />
  if (pic) return <img ref={small.ref} class={cls} style={style} src={small.src} alt="" loading={small.src === (copy ?? pic) ? "lazy" : undefined} decoding="sync" onError={fail} {...small.hover} {...tap} />
  if ((load || stars) && p && /^[0-9a-f]{64}$/.test(pubkey)) return <img class={cls + " avatar-stars"} style={style} src={constellationUrl(pubkey)} alt="" {...tap} />
  return <div class={cls + " avatar-blank"} style={{ ...style, background: `hsl(${parseInt(pubkey.slice(0, 6), 16) % 360} 45% 35%)` }} {...tap} />
}
