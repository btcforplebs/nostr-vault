// Voice rooms from the Linux window (linux/native/desktop/nostr-vault-desktop). No packaged WebKitGTK can join a LiveKit
// room: Debian, Ubuntu, Fedora and the GNOME Flatpak runtime have no WebRTC, and Arch's (since 2026-12-14) has
// RTCPeerConnection but fails to create a call, or creates one and never connects to the room. So what WebKit claims
// isn't asked: Join always hands the room to the default browser. The window's decide-policy sends any address off the
// vault's own origin to the system's handler.
import { LINUX_CLIENT_NAME, clientName } from "./client-tag.js"
import { GROUP_SITE, groupPageHash } from "./group-link.js"

/** True when this page should hand voice rooms to the browser: the Linux window, whatever its WebKit has. */
export function voiceNeedsBrowser(g = globalThis) {
  return clientName(g?.navigator?.userAgent ?? "") === LINUX_CLIENT_NAME
}

/** The group's page in the web app at nostrvault.app, where its voice room has Join. */
export const voiceHandoffUrl = ref => `${GROUP_SITE}/vault/${groupPageHash(ref)}`

/** Opens the group's page in the default browser. Call it from the Join tap itself (a user gesture). */
export function openVoiceInBrowser(ref, g = globalThis) {
  try { g.open?.(voiceHandoffUrl(ref), "_blank", "noopener") } catch { /* the room's Copy link is still there */ }
}
