// The Your devices page's words and rows (RESEARCH NV_V35_DEVICES_DASHBOARD_FLOW_2026_12_11.md §2 and §4): one list, one
// way of saying "connected", plain kinds, no mesh words. Pure, so test/devices-page.test.mjs can read every case. The
// rows come from my-devices.js (your devices in your media server list, then the devices linked to this browser) and
// pair-devices.js (the name and kind pairing gave each).
import { agoText } from "../../desktop/space/my-devices.js"

/** Logen's 3 questions (plan §6) are still open: Tidy's defaults, in one place, until he answers.
 *  helperAppName: what the FIPS Node app is called in Nostr Vault (Q1).
 *  autoConnect: the link turns itself on with the first device; "Connect to my devices" sits in More options (Q2).
 *  helperCard: the "Get <app>" card stays hidden (Q3); the web has none either way. */
export const DEVICE_DEFAULTS = Object.freeze({ helperAppName: "Vault Link", autoConnect: true, helperCard: false })

export const DEVICES_HASH = "#/devices"
/** One device's page. */
export const deviceHash = hex => `${DEVICES_HASH}/${hex}`

/** A pairing role (mesh-pairing.js, GET devices on a box) -> the kind people read. */
export const KIND = { mac: "Computer", phone: "Phone or tablet", homeVault: "Spare phone", browser: "Browser", box: "Home box" }
/** A device in your media server list that this browser didn't pair: it keeps your posts, but which kind it is isn't known. */
export const LISTED_KIND = "Keeps your posts"
const UNKNOWN_KIND = "Device"

/** Old addresses for this page: #/relay (Who Can Reach You, Mesh settings) -> #/devices. null for any other address. */
export function devicesRedirect(hash = "") {
  const route = hash.replace(/^#\/?/, "").split(/[/?]/)[0]
  return route === "relay" ? DEVICES_HASH : null
}

/** "#/devices" -> null, "#/devices/<hex>" -> "<hex>" (one device's page); anything else under it -> null. */
export function deviceOf(arg = "") {
  return /^[0-9a-f]{64}$/.test(arg) ? arg : null
}

/** A device's short ID, as the apps show it: "npub1abc…wxyz". */
export const shortId = npub => (typeof npub === "string" && npub.length > 16 ? `${npub.slice(0, 9)}…${npub.slice(-4)}` : npub || "")

/** The page's rows: `devices` from loadMyDevices (each { hex, npub, role }), `paired` from pairedDevices. Each row:
 *  { hex, npub, kind, title, paired, role }. A device with no name is called by its kind and the end of its ID, so two
 *  of the same kind can be told apart. */
export function pageRows(devices, paired) {
  const byHex = new Map((paired ?? []).map(p => [p.hex, p]))
  return (devices ?? []).map(d => {
    const p = byHex.get(d.hex)
    const kind = p ? KIND[p.role] ?? UNKNOWN_KIND : LISTED_KIND
    const name = p?.name?.trim()
    return { hex: d.hex, npub: d.npub, role: p?.role ?? null, paired: !!p, kind, title: name || `${p ? kind : "Device"} ${d.npub.slice(-4)}` }
  })
}

/** One device's status, from my-devices.js deviceStatus: { dot: "on" | "off", text }. Only ever "Connected",
 *  "Last seen …", or why we can't say. */
export function statusWords(status, now) {
  switch (status?.state) {
    case "connected":
    case "online": return { dot: "on", text: "Connected" }
    case "offline": return { dot: "off", text: status.lastSeen != null ? `Last seen ${agoText(status.lastSeen, now)}` : "Not connected" }
    case "unknown": return { dot: "off", text: "Not seen lately" }
    default: return { dot: "off", text: "Couldn't check" }
  }
}

/** The line beside the page's title and on the dashboard's link: "2 of 3 connected". "" with no devices. */
export function connectedCount(statuses) {
  const list = statuses ?? []
  if (!list.length) return ""
  const on = list.filter(s => s?.state === "connected" || s?.state === "online").length
  return `${on} of ${list.length} connected`
}

/** The dashboard's link to the page: "2 of 3 connected", "Add a device" with none, null while it looks. */
export const devicesLinkValue = statuses => (!statuses ? null : statuses.length ? connectedCount(statuses) : "Add a device")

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
