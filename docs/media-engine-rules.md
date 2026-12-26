# Media engine rules (NV 3.5)

One table for every app, so a photo or video loads the same way on Apple, Android and web.
Decided by Logen (84f52f3e, 677c419b). Code: Apple `HavenApp/HavenApp/Models/MediaPolicy.swift`,
web `web-vault/src/net/media-policy.js`, Android `NostrVault/app/src/main/java/com/nostrvault/data/model/MediaPolicy.kt`.
Each app's tests use the vectors below; Android's `MediaPolicyTest` reads them straight from this file, so a row
added here is tested on Android with no other change.

## Low data

Settings › Low Data: **Auto**, **On** or **Off**. Auto follows the system: iOS/macOS Low Data Mode (a
constrained network), Android's metered/Data Saver state, the browser's Save-Data or a cellular link.

## Rules

| What | Low data off | Low data on |
|---|---|---|
| Photo in a grid tile | host's small copy (imeta `thumb`, else `image`) when there is one, else the original | small copy, else the original; over 5 MB: tap |
| Photo in the feed or a chat | the original, as today | small copy, else the original; over 5 MB: tap |
| Photo after a tap / full-size view | the original | the original |
| Photo of unknown size, no small copy | the original | the original, but it stops reading at 5 MB and turns into a tap |
| Video | never autoplays. Up to 10 MB: loads ahead, plays on a tap. Over 10 MB or unknown: the still (byte range), nothing more until a tap | the still only (poster, or a frame already on the device); nothing read until a tap |
| Avatar | as today | as today |
| Banner, link-card picture | loads | none |
| Background sync | as today | slower |

Never a resize service (wsrv.nl or any other) for photos, in any mode. Avatars keep what they do today.

A tap always reads the whole original, with no 5 MB cap. Any download stops at 50 MB.

Any note can name any link in its imeta. So a link's `thumb`, `image`, `x` and `size` count only while
one author's notes name that link (in imeta or as a bare link in the text) and agree on them. When a second
author names it, or two notes disagree, all four are dropped for that link for good, and the original loads
by its link. A copy is kept under its `x` only when the bytes hash to it.

## Vectors

`photo(purpose, bytes, hasSmall, lowData) -> source`

| purpose | bytes | small | lowData | source |
|---|---|---|---|---|
| grid | 9 MB | no | no | original |
| grid | ? | yes | no | small |
| chat | 30 MB | no | no | original |
| feed | 2 MB | yes | no | original |
| grid | ? | yes | yes | small |
| feed | 9 MB | yes | yes | small |
| grid | 4 MB | no | yes | original (cap 5 MB) |
| grid | 5 MB | no | yes | original (cap 5 MB) |
| grid | 6 MB | no | yes | tap |
| chat | ? | no | yes | original (cap 5 MB) |
| full | 9 MB | yes | yes | original |
| feed, tapped | 9 MB | no | yes | original (no cap) |

`video(bytes, lowData) -> plan`

| bytes | lowData | plan |
|---|---|---|
| 5 MB | no | preload, play on tap |
| 10 MB | no | preload, play on tap |
| 10 MB + 1 | no | still, then tap |
| ? | no | still, then tap |
| 1 MB | yes | still only |

(MB here is 1,000,000 bytes.)
