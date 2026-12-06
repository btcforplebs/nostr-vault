// Voice rooms from the Linux window (linux/native/desktop/nostr-vault-desktop): no packaged WebKitGTK has WebRTC
// (RTCPeerConnection is undefined in Ubuntu, Debian, Fedora, Arch and the GNOME Flatpak runtime, even with
// enable-webrtc on; RESEARCH/NV_LINUX_WINDOW_VOICE_WEBRTC_2026_12_06.md), so LiveKit can't connect there. Join hands
// the room to the default browser instead (Logen 12-06, option 1): the window's decide-policy sends any address off
// the vault's own origin to the system's handler. A window whose WebKit does have WebRTC joins in place as before.
import { LINUX_CLIENT_NAME, clientName } from "./client-tag.js"
import { GROUP_SITE, groupPageHash } from "./group-link.js"

export const VOICE_HANDOFF_NOTE = "This Linux window can't carry voice calls yet (its WebKit has no WebRTC), so the voice room opens in your browser."

/** True when this page should hand voice rooms to the browser: the Linux window, with no RTCPeerConnection. */
export function voiceNeedsBrowser(g = globalThis) {
  return clientName(g?.navigator?.userAgent ?? "") === LINUX_CLIENT_NAME && typeof g?.RTCPeerConnection !== "function"
}

/** The group's page in the web app at nostrvault.app, where its voice room has Join. */
export const voiceHandoffUrl = ref => `${GROUP_SITE}/vault/${groupPageHash(ref)}`

/** Opens the group's page in the default browser. Call it from the Join tap itself (a user gesture). */
export function openVoiceInBrowser(ref, g = globalThis) {
  try { g.open?.(voiceHandoffUrl(ref), "_blank", "noopener") } catch { /* the note's link is still there */ }
}
