// Share group (one-tap join, Logen's call 12-04: every member, not only admins): the group's https link
// (nostrvault.app/g/…), the app link and host'id, as one text (net/group-link.js). No code: an admin's Share invite adds
// one. The phone's share sheet when there is one, else the clipboard.
import { useState } from "preact/hooks"
import { groupShareText } from "../net/group-link.js"

export function GroupShareButton({ name, groupRef: ref, relayKey }) {
  const [copied, setCopied] = useState(false)
  const text = groupShareText(name, ref, relayKey)
  const share = async () => {
    try { if (navigator.share) { await navigator.share({ text }); return } } catch (e) { if (e?.name === "AbortError") return }
    try { await navigator.clipboard.writeText(text); setCopied(true) } catch { setCopied(false) }
  }
  return (
    <div class="group-share">
      <button type="button" onClick={share}>{copied ? "Copied" : "Share group"}</button>
      {copied && <span class="muted small" role="status">The link is on your clipboard.</span>}
    </div>
  )
}
