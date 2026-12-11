# Relay loading: shared vectors

`vectors.json` is the contract for how Nostr Vault picks, connects to and loads from public relays. The engine (`haven-go`, used by the iPhone, iPad, Mac and Android apps) and the web twin (`web-vault/src/net/`) both test against it. If an implementation and this file disagree, fix the implementation, or change this file in its own PR and say why.

Plan: `RESEARCH/NV_RELAY_LOADING_HOLISTIC_PLAN_2026_12_11.md` (lane R0, §5). Policy (which relays, which lists) stays in the lean v2 decisions table of `NV_RELAY_WHOLE_APP_PLAN_2026_12_11.md` §0.

## Decisions baked in (Logen, 2026-12-11)

1. **The engine is the one fetcher** on Apple and Android. The apps read the Vault and ask the engine for more (`loadOlder`, `loadThread`, `loadProfile`, `relayListsFor`). Web keeps a JS twin of the same rules, because haven.wasm has no sockets.
2. **Everyone's relay lists live in the Vault** (`/lists`: kinds 10002 and 10050 only), kept 24 h after last use.
3. **At most 30 open public sockets.**

## How to read the file

- Times are milliseconds (`now`, `t_ms`, `fetched_at`, `last_used`), except `until`, `oldest` and `created_at`, which are Nostr seconds.
- Pubkeys, ids and hosts are opaque test strings. Don't validate them as hex.
- `{"generate": {...}}` stands for a list too long to write out: `prefix` + the zero-padded index (`pad` digits), `count` items, from 0. `{n}` in a `url` or `relay` template is the same padded index. In `pool`, the first `pinned_first` sockets are pinned, the first `busy_first` are busy, and `last_used = last_used_from + n * last_used_step`.
- Every relay URL in an output is in normalised form (see `normalize`). Every relay list is ordered and has no duplicates. Author lists are sorted.

## The rules each section encodes

**`constants`.** The numbers in one place. `indexers` are the two relays asked for relay lists. `index_only` relays keep profiles and lists, not notes, so they never count for notes. `dead` relays are never dialled. Both lists match `haven-go/feedsync_outbox.go`.

**`normalize`.** Same as the engine's `outboxRelayKey`. Only public `wss://` hosts are allowed: lower-case, no trailing dot, no trailing `/`, port and path kept. `null` means the relay is unusable: `ws://`, IP literals (also `127.1` and `0x7f.1`), dotless names, and `.local`, `.onion`, `.fips`, `.lan` and other private-use names. A usable relay is one that normalises, isn't index-only (for notes), isn't dead, and isn't banned or in backoff.

**`directory`.** One RelayDirectory per runtime.
- `parse`: the newest event per (pubkey, kind) wins. On equal `created_at` the lowest id wins. In 10002, an unmarked `r` tag means read and write. 10050 `relay` tags are the DM inbox. `null` = no event of that kind. `[]` = a list exists but nothing in it is usable, and that still counts as a list.
- `freshness`: check `evict` first (`now - last_used > keep_after_use`). Then a list is `fresh` for 24 h, and "no list" for 1 h. A `stale` entry is still served while it's fetched again in the background.
- `batching`: a window opens on the first ask and fires `batch_window_ms` later. Pubkeys that are fresh or already in flight are left out. One REQ goes out per ≤ 500 sorted authors, for kinds `[10002, 10050]`, to your read relays plus the indexers.

**`router`.** Intent → relays.
- `posts` (Following, a profile, By person): each author is asked on `coverage` (2) of their usable write relays. A relay already in `own_read` counts as one. Extra relays are picked greedily: most still-needed authors first, ties go to the smaller key. At most `max_extra` (20) extra relays. The output has four parts:
  - `extra` (relay → sorted authors);
  - `own_only`: has a list, needs nothing extra;
  - `no_list`: no 10002;
  - `fallback`: only when `public_fallback.enabled`; each no-list author goes to every usable fallback relay.
  
  `unavailable` relays (closed, refused, 429, in backoff) are treated like dead relays for this plan.
- `replies`: your read relays, then the `e` hint, then the first 3 usable read relays of the author.
- `note` (a missing note): tiers asked one after another. First the hint, then the first 3 usable write relays of the author that aren't already in a tier, then the indexers. Empty tiers are left out.
- `mentions`: your read relays.
- `dm_send`: the recipient's 10050 only. With no 10050, nothing is sent, the error is `no_dm_relays`, and there's no fallback to read or public relays (lean §0, decision 6).
- `dm_read`: your 10050, with NIP-42.
- `publish`: your write relays, plus `publish_read_relays_per_tagged` (2) usable read relays per tagged person. A relay already in the set counts as one of their two. A tagged person with no list adds nothing.

Every router output is ordered and deduplicated in the order listed above.

**`planner`.**
- `merge`: a window opens on the first ask and closes `merge_window_ms` later. Within a window, asks to the same relay whose filters match on every field except `authors` are merged. Authors are sorted and cut into chunks of 100. Each relay gets one REQ per window, and its filters keep the order of first appearance.
- `cursor`: one CursorBook, keyed by `(relay, filter chunk)`.
  - A page shorter than `limit`, or an empty page, means that key is done.
  - A full page (a cap hit) moves `until` to that page's own oldest `created_at`. This is inclusive, so duplicate ids are dropped.
  - When the whole page is from one second, step to `oldest - 1`, or it loops forever.
  - One key's page never moves another key.
- `replan`: a CLOSED, refused or 429 on a relay marks it in the status book. The Router re-plans the authors that relay carried. Authors with no other usable relay are left `unreached` for this pass.

**`pool`.**
- Up to 30 public sockets. Pinned sockets (your own relays) count toward the 30 but are never closed by the pool.
- A dial to an open URL reuses that socket (compare normalised URLs).
- At the cap, the pool closes the least recently used socket that is idle and not pinned. If every socket is pinned or busy, the dial is queued.
- A pinned dial (`dial_pinned: true`: your own relay or Vault) never queues. At the cap it closes an idle stranger if it can, else it opens over the cap.
- A sweep closes sockets that aren't pinned and have been idle more than 60 s.
- Every dial checks the status book first: banned, or in backoff until a later time, means `skip`.
- Local Vault sockets (`local: true`) are outside the cap.

## Who uses it

- **E1 Directory** (engine): `directory`, `normalize`.
- **E2 Pool and status** (engine): `pool`.
- **E3 Router, Planner and CursorBook** (engine): `router`, `planner`.
- **W-L** (web): all of it.

Load the file from this path in the tests (`../docs/relay-loading/vectors.json` from `haven-go`). Don't copy it.

The `normalize`, `router.posts` and `planner.replan` cases were checked against the engine's current `outboxRelayKey` and `feedOutboxPlan` (coverage 2, cap 20) at `18eb1fe25`. Outputs use normalised keys, while `feedOutboxPlan` today returns the first spelling it saw. E3 normalises.
