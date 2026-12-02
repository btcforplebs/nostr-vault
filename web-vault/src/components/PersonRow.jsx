// A person as one row: picture, name, NIP-05 (or a short npub). Search's results, sign-in and onboarding all use it.
import { npubEncode } from "nostr-tools/nip19"
import { Avatar } from "./Avatar.jsx"
import { useProfile } from "./useProfile.js"

export function PersonRow({ pubkey, onClick }) {
  const p = useProfile(pubkey)
  const npub = npubEncode(pubkey)
  const Row = onClick ? "button" : "div" // a button that does nothing is worse than none
  return (
    <Row type={onClick && "button"} class="person-row" onClick={onClick}>
      <Avatar pubkey={pubkey} />
      <span class="person-names">
        <span class="author-name">{p?.name || npub.slice(0, 16) + "…"}</span>
        <span class="person-sub">{p?.nip05?.replace(/^_@/, "") || npub.slice(0, 12) + "…" + npub.slice(-6)}</span>
      </span>
    </Row>
  )
}
