// Under Compose's kinds when the post came from the Relays feed (net/relays-feed.js composeRelays): where it will go,
// and only there. Read only: the relays are picked on the feed. The whole list is in the details.
import { hostOf, relaysLabel } from "../../net/relays-feed.js"

export function RelaysOnlyLine({ relays }) {
  return (
    <details class="compose-relays-only">
      <summary>Posting only to {relaysLabel(relays)}</summary>
      <ul>{relays.map(u => <li key={u}>{hostOf(u)}</li>)}</ul>
      <p>Not to your other relays, your vault or anyone's inbox.</p>
    </details>
  )
}
