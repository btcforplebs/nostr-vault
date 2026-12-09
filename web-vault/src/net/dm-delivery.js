// Why a one-to-one DM wasn't delivered, in Apple's words (Models/DM/DMDelivery.swift; Android DMDelivery.kt has the
// same three cases): no relays to try, every relay timed out, or none took it.
export const RELAY_TIMEOUT = "relay didn't answer"

export const DM_NOT_DELIVERED = {
  noRelays: "Not delivered: no relays found for them.",
  timedOut: "Not delivered: their relays didn't answer.",
  noneTookIt: n => `Not delivered: none of their ${n} relay${n === 1 ? "" : "s"} took it.`,
}

/** `results`: send()'s per-relay answers ({ ok, message }), none ok. -> the bubble's line. Pure, for tests. */
export function notDeliveredText(results) {
  if (!results.length) return DM_NOT_DELIVERED.noRelays
  if (results.every(r => !r.ok && r.message === RELAY_TIMEOUT)) return DM_NOT_DELIVERED.timedOut
  return DM_NOT_DELIVERED.noneTookIt(results.length)
}
