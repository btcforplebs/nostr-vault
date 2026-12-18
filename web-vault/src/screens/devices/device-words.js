// The words of a box's Your devices page (screens/devices/box/BoxDevicesPage.jsx), and where the old addresses go.
// Off a box this browser links to no device (the browser mesh is gone), so there is no Your devices page there.

export const DEVICES_HASH = "#/devices"

/** A pairing role (GET devices on a box) -> the kind people read. */
export const KIND = { mac: "Computer", phone: "Phone or tablet", homeVault: "Spare phone", browser: "Browser", box: "Home box" }
const UNKNOWN_KIND = "Device"

/** The Vault Dashboard, where these addresses go off a box. */
export const DASHBOARD_HASH = "#/vault?sheet=dashboard"

/** Old addresses for this page: #/relay (Who Can Reach You, Mesh settings) -> #/devices on a box. Off a box this
 *  browser links to no device (the browser mesh is gone), so #/relay and #/devices go to the Vault Dashboard. null for
 *  any other address. */
export function devicesRedirect(hash = "", { box = false } = {}) {
  const route = hash.replace(/^#\/?/, "").split(/[/?]/)[0]
  if (box) return route === "relay" ? DEVICES_HASH : null
  return route === "relay" || route === "devices" ? DASHBOARD_HASH : null
}

/** A device's short ID, as the apps show it: "npub1abc…wxyz". */
export const shortId = npub => (typeof npub === "string" && npub.length > 16 ? `${npub.slice(0, 9)}…${npub.slice(-4)}` : npub || "")

/** A box's GET devices entry -> { title, kind, sub }: the kind is the pairing role's, and the second line says when the
 *  box last heard from it. `ago`: format.js ago. */
export function boxDeviceWords(d, ago) {
  const kind = KIND[d?.role] ?? UNKNOWN_KIND
  const name = d?.name?.trim()
  const seen = Number.isFinite(d?.lastSeen) ? `Last seen ${ago(d.lastSeen)}` : ""
  return { title: name || kind, kind, sub: [name && kind, seen, !d?.approved && "Waiting to be added"].filter(Boolean).join(" · ") }
}

/** hex -> a device's name from a box's GET devices, where the box knows one. */
export const deviceNames = state => new Map((state?.value?.devices ?? []).filter(d => d.name?.trim() && d.pubkey).map(d => [d.pubkey, d.name.trim()]))
