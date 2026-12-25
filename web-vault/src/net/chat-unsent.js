// Which accounts have a private or group message that hasn't gone out: still sending, or "Not sent" with its Try again.
import { getMessages } from "./dms.js"
import { getGroups } from "./groups.js"
import { sendingFrom } from "./chat-drafts.js"
import { watchUnsent } from "./unsent.js"

export function unsentOwners(dms = getMessages(), groups = getGroups()) {
  const out = sendingFrom()
  for (const m of dms.messages?.values?.() ?? []) if (m.pending || m.failed) out.push(m.from)
  if (groups.outgoing.length) out.push(groups.me)
  return out
}
watchUnsent(() => unsentOwners())
