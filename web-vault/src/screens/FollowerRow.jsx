// One row of Vault › Followers, as the phone's (VaultFollowers.swift FollowerRow, FollowersContent.kt). Styled by
// styles/vault-rows.css, which VaultScreen loads.
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { useProfile } from "../components/useProfile.js"
import { ago } from "../components/time.js"

/** A follower (VaultFollowers FollowerRow): name, their NIP-05 in mono, and a New or Returning tag on a follow this
 *  browser watched happen (vault-lists.js mergeLists); "followed you … ago" stands in when they have no NIP-05. */
export function FollowerRow({ follower: f, load }) {
  const nip05 = useProfile(f.pubkey)?.nip05?.replace(/^_@/, "")
  return (
    <a class="person-row follower-row" data-row-id={f.pubkey} href={`#/profile/${f.pubkey}`}>
      <Avatar pubkey={f.pubkey} size={40} load={load} />
      <span class="person-names"><AuthorName pubkey={f.pubkey} /><span class={`person-sub${nip05 ? " follower-nip05" : ""}`}>{nip05 || `followed you ${ago(f.at)} ago`}</span></span>
      {f.news && <span class="follower-news"><span class={`follower-tag${f.back ? " back" : ""}`}>{f.back ? "Returning" : "New"}</span>{nip05 && <time datetime={new Date(f.at * 1000).toISOString()}>{ago(f.at)}</time>}</span>}
    </a>
  )
}
