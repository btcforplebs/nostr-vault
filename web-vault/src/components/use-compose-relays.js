// The Relays feed's relays while it is on screen (net/relays-feed.js setComposeRelays), for the Post buttons: they then
// open Compose for those relays only. null when the Relays feed isn't shown.
import { useEffect, useState } from "preact/hooks"
import { composeRelaysNow, onComposeRelays } from "../net/relays-feed.js"

export function useComposeRelays() {
  const [urls, setUrls] = useState(composeRelaysNow)
  useEffect(() => { setUrls(composeRelaysNow()); return onComposeRelays(setUrls) }, [])
  return urls
}
