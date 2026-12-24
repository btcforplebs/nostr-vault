// Box › My Devices › Add a device: what the pairing screen shows for each state the box reports (api-devices.js
// GET pair), as plain data. Pure, so test/box-pair-device.test.mjs can read every state; PairDeviceSection.jsx draws
// it. The words and the refusal lines come from the shared pairing code (net/mesh-pairing.js, mesh-pairing-words.js),
// so the box reads as the phone does (docs/MESH_PAIRING_CONTRACT.md §5, §7).
import { refusalText, shortAddress } from "../net/mesh-pairing.js"
import { WORDS } from "../net/mesh-pairing-words.js"

/** Shown while the box can't save its device list (`unsaved` in GET devices). The terminal's `unsavedLine` too. */
export const UNSAVED = "Nostr Vault couldn't save the last change to this list, and keeps trying. Until it's saved, a device you removed can still reach your vault, and one you added can't. Check that the disk isn't full or read-only."

const ROLE = { mac: "computer", phone: "phone or tablet", homeVault: "spare phone", browser: "browser" }

/** The 4 check words for the box's word indexes, or null when they are not 4 indexes into the list. */
export function wordsOf(indexes) {
  if (!Array.isArray(indexes) || indexes.length !== 4 || indexes.some(i => !Number.isInteger(i) || i < 0 || i >= WORDS.length)) return null
  return indexes.map(i => WORDS[i])
}

/** Whole seconds left until `expiresAt` (unix s), never below 0. */
export const secondsLeft = (expiresAt, nowMs = Date.now()) => Math.max(0, Math.floor(expiresAt - nowMs / 1000))

/** What a refusal word the box reports means to the person: the shared line, or nothing for none. */
export function refusalLine(refusal, { otherRole = "" } = {}) {
  if (!refusal) return null
  if (refusal === "switchTo") return "That device belongs to another of your accounts. Sign in to the box as that account first."
  return refusalText(refusal, { role: otherRole }) ?? null
}

/** Whether `now` is another pairing, or another device, than the `shown` status. An older box names no run. */
export function pairingChanged(shown, now) {
  if (!["waiting", "hello"].includes(shown?.state) || !now || now.state === "idle") return false
  if (now.state === "busy") return true
  if (shown.run && now.run) { if (shown.run !== now.run) return true }
  else if (shown.state === "hello" && now.state === "waiting") return true
  return Boolean(shown.device?.npub && now.device?.npub && shown.device.npub !== now.device.npub)
}

/** What to say when the pairing on screen was swapped for another; `step`: the new one's (pairView). */
export const changedLine = step => step === "hello"
  ? "A newer request took the place of the one you were looking at. Check the four words again."
  : "A newer code took the place of the one you were looking at."

/**
 * The screen for a pairing status: `{ step, title, text, code?, words?, device?, confirmText?, role?, secondsLeft?,
 * canCancel, canStart, canConfirm?, error? }`. `unsaved`: the box can't save its device list now. `step`: idle | waiting | hello | linked | failed | busy.
 */
export function pairView(status, nowMs = Date.now(), { unsaved = false } = {}) {
  const s = status ?? { state: "idle" }
  const refusal = refusalLine(s.refusal)
  const base = { canCancel: false, canStart: false, error: s.error || null }
  switch (s.state) {
    case "waiting":
      return { ...base, step: "waiting", title: "Scan this code with your phone",
        text: "On your phone: Vault Mesh › Add a device, then scan. Only show it to your own device.",
        code: s.code, secondsLeft: secondsLeft(s.expiresAt, nowMs), canCancel: true, refusal }
    case "hello": {
      const d = s.device ?? {}
      return { ...base, step: "hello", title: `${d.name?.trim() || "A device"} wants to be added`,
        text: `Check that your phone shows the same four words and ${shortAddress(s.box?.npub ?? "")}. Then tap They match on both.`,
        words: wordsOf(s.words), device: d, role: d.role, roleWord: ROLE[d.role] ?? "device",
        // No confirm without the words: there is nothing to check them against (Tron #2505).
        canConfirm: wordsOf(s.words) !== null,
        confirmText: s.confirmText, secondsLeft: secondsLeft(s.expiresAt, nowMs), canCancel: true, refusal }
    }
    case "linked": {
      const d = s.device ?? {}
      if (s.error || !(s.acked > 0)) return { ...base, step: "failed", title: "The phone did not get the answer",
        text: s.error || "No relay took the answer, so the phone will not link. Remove the device above and add it again.", device: d, canStart: true }
      return { ...base, step: "linked", title: `Linked ${d.name?.trim() || "the device"}`,
        text: `Tap They match on the phone too, then Add. ${unsaved ? "It can't reach the box until the box has saved its list." : "The box keeps a copy of your vault from it."}`, device: d, canStart: true }
    }
    case "expired":
      return { ...base, step: "failed", title: "This code has expired. Show a new one.", text: s.error || "Nothing was added.", canStart: true }
    case "aborted":
      return { ...base, step: "failed", title: "Another device tried to use this code.", text: "Start again, and only show your code to your own device.", canStart: true }
    case "busy":
      return { ...base, step: "busy", title: "A device is already being added", text: "That was started from another account, or in the box's own terminal. Try again when it's done." }
    default:
      return { ...base, step: "idle", title: "A phone, computer or browser", text: "The box shows a code, and the other device scans it. The box then keeps a copy of your posts from it.", canStart: true }
  }
}
