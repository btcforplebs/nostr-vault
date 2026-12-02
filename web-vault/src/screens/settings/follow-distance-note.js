// The line under Settings › Who Can Reach You › Follow Distance (RelayAccessPage.jsx).

/** Under Follow Distance: what the number means, and when 3 to 5 can't reach further than 2. */
export function followDistanceNote(hops, hasCopy) {
  const what = hops === 1 ? "Messages from anyone you don't follow wait under Requests."
    : `Messages from anyone more than ${hops} hops out wait under Requests.`
  return hops > 2 && !hasCopy ? `${what} Hops 3 to 5 need the ranking from your desktop Vault, so for now this reaches 2 hops.` : what
}

