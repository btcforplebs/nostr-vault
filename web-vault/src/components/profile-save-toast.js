// After a profile save, once every relay has answered: "Saved to N relays, including purplepag.es and Primal", or a
// warning when fewer than two took it (net/profile-reach.js saveSummary). Edit Profile and Wallet's lightning address.
import { showToast } from "./Toast.jsx"
import { saveSummary } from "../net/profile-reach.js"

export function toastSaveResult(settled, { show = showToast } = {}) {
  return Promise.resolve(settled).then(results => {
    const { message, warn } = saveSummary(results)
    show({ key: "profile-saved", message, tone: warn ? "error" : "accent", icon: warn ? "warn" : "send", seconds: warn ? 8 : 4 })
  }, () => {})
}
