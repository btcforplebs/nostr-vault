# Mesh vault copy v2 contract (first copy = the backup zip over the mesh)

Device **B** (new) copies device **A**'s vault over the mesh. The first copy is the same zip Settings › Back up
writes, served in hash-checked chunks. After that, an automatic catch-up runs on every reconnect. The plan and its
reasoning are in `RESEARCH/NV_MESH_VAULT_COPY_CONTRACT_V2_ZIP_2026_11_05.md` (Tim). This file is the wire contract.
When the prose and the fixtures disagree, **the fixtures win**.

| Side | Code | Tests |
|---|---|---|
| Engine (A and B) | `haven-go/copyv2_*.go` | `haven-go/copyv2_*_test.go`, which read every fixture below |
| iPhone / iPad / Mac | start, progress, settings mapping (Apple lane) | MediaLogicTests read the same fixtures |
| Android | the same (Android lane) | JVM tests read the same fixtures |

Fixtures: `docs/fixtures/mesh-copy/`. No real key, account or device is in them; every hex value is made up.

Logen's picks (2026-11-05), binding:
1. Settings **stay synced** after the first copy: the allowlisted file, newest change wins, carried by the catch-up.
2. The **same zip copy** is used when B is a Mac or a home vault.
3. Old backup zips still import, unchanged.
4. A refused (unsafe) settings file is skipped and the copy finishes without it.
5. A deletes the copy zip after B is done.
6. Media means **the owner's own files**: everything under a record by the vault's own keys, including what he saved
   or mirrored (Logen, 2026-11-05). Photos other people only sent him never land in B's vault (§4).
7. DMs stay encrypted in transit and are decrypted only on B.
8. **Accounts are offered, never added by themselves** (Logen, 2026-11-06): a copy or an own-account zip keeps every
   event it carries, for every account in its list, and hands the list (npub + name only) to the app, which **asks
   the person** at setup and adds only the ticked ones (§3.4). Saved credentials, nsec, ncryptsec and bunker/signer
   URIs never travel.

## 1. Where it is served

- `/copy/v2/*` is served on the relay handler that **the owner's own devices reach over the mesh**.
  - iPhone: the own port, `HAVEN_MESH_OWN_PORT`.
  - Mac, Android and the box: their relay port, which the mesh hands only to My Devices.
- The **door** (`mesh_door.go`, what strangers reach) never serves it. Any `/copy/` path there is 404.
- Only requests from **loopback** are answered, which is how the mesh hands the own devices this port. Mac, Android
  and the box also listen on the LAN (`RELAY_BIND_ADDRESS` defaults to `0.0.0.0`), so a request from any other
  address is 404. The box's havend forwards to the engine over loopback and names the real client in
  `X-Forwarded-For`. Every hop named there (and in `X-Real-Ip`) must be loopback too, and any `Forwarded` header
  is 404.
- Requests a public tunnel forwarded (Cloudflare headers) are 404.
- Being on that port is not proof of ownership. Every request is authenticated as in §2.

## 2. Authentication

**The mesh never uses the account key** (Logen, 2026-11-06). The copy start and Blossom over the mesh are signed by the
device's **own mesh key**, and a vault accepts one only when that key is in its **paired-device set**. No owner NIP-98,
no nsec anywhere on the mesh.

**The paired-device set.** Both sides already store each other's mesh npub at pairing (iOS My Devices, Android
`fipsPeers` + labels with `linkedBy`). The app hands the set to the engine at start and on every change, the same way
it passes `own_devices` to FIPS: the owner's devices only (`linkedBy` is the owner or empty), roles kept. Old
link-paired devices are in it too. No re-pair is needed.

```
SetMeshDevicesC({"self": "<this vault's mesh npub>", "devices": [{"npub": "<mesh npub>", "role": "phone"}, …]})
```
- 0 set; 1 bad input, and the old set is kept.
- The vault's own key is never a paired device.
- An **empty or missing set accepts no device**. There is no fallback to "anyone".
- **Unpair:** a device that leaves the set loses its copy tokens at once (as `RevokeCopyTokensC`). Once the set is
  given, a token is also refused on every use unless its device is in the set, so a device removed while the engine
  was down has no live token after the restart.

**Start.** `POST /copy/v2/start` with `Authorization: Nostr <base64 kind 27235>` (NIP-98), signed by **B's mesh key**:
- `["u", <any scheme://host:port>/copy/v2/start]`. The path is checked. The host is not, because A and B name the
  same mesh link by different loopback addresses.
- `["method","POST"]`.
- `["p", <A's own mesh npub>]` (npub or 64 hex). A proof naming another vault is 401, so it cannot be replayed
  against another of the owner's vaults.
- `created_at` within 60 s of A's clock.
- The event id is used once. A replay is 401.
- The signer is in A's paired set and is not A. Anyone else is 403.
- The token is **bound to the signer**. A `device` tag is not needed; if present it must equal the signer (401).

**The account key never starts a copy** (Logen, 2026-11-19: fail closed). The old owner-signed form (with
`["device", <B's mesh npub>]`) is gone: a proof signed by the owner's account key is 403.

If the check fails: 401 for a missing, bad, stale, replayed or misaddressed proof; 403 for a valid proof from a key
that is not a paired device (the account key included).

### 2.1 Blossom over the mesh (upload, get / check, delete)

A paired device's Blossom request carries a kind 24242 signed by **its mesh key**. It counts **only over the mesh**:
the door, the iPhone's own-device port, or the relay port from loopback with no tunnel or LAN hop (the §1 rule). On
the box the relay handler is also the public URL, so from there, a tunnel or the LAN a device key is 403:

> **Known gap (same as /copy/v2):** anything that forwards to the relay port's loopback **without adding headers**
> (a Tor onion service, `ssh -R`, frp) looks like the mesh. Abusing it still needs a paired device's mesh nsec. Don't
> point such a forwarder at the relay port.

- `["t", "upload" | "get" | "delete"]`: exactly one, and it must match the request (PUT/HEAD `/upload` is upload,
  GET/HEAD `/<sha256>` is get, DELETE `/<sha256>` is delete). Nothing else (list, mirror, …) is allowed: 403.
- `["x", <sha256>]` for **each** blob acted on, no wildcard and no `server` tag stand-in. An upload whose body hashes
  to no `x` is refused.
- `["p", <receiver's mesh npub>]`. Delete everywhere is either one token per target or one event with several `p`
  tags; each vault checks it is named.
- `["expiration", <unix>]`, in the future and **at most 5 minutes** ahead.
- `created_at` no further ahead than the usual 10-minute future skew.

The vault checks: the signer is in its paired set and is not itself; it is named in `p`; the token is unexpired and
short-lived; and the id has **not been seen before it expires** (no replay: 409, sign a new one). HEAD requests
(the upload pre-flight and the check after a delete) change nothing and do not spend the token.

**Records are filed under the owner.** A device's upload is indexed under the owner's pubkey, never the device key,
so §4 and `copyOwnMediaSet` count it. A device's delete removes only the owner's record: a blob whose records are by
another key stays.

**No account key over the mesh** (Logen, 2026-11-19: fail closed). On the ports only the mesh reaches (the door,
the iPhone's own-devices port), a Blossom request signed by the account key is 403. On the relay port from loopback
(Mac, Android, the box) the vault's own app arrives the same way, so the engine cannot refuse it there; the apps hold
that line and never sign a mesh send with the account key: no mesh key, or a refusal, means the blob waits.

### 2.2 Publish for me (the vault sends the phone's posts)

Sync pick 1 (Logen, 2026-11-12): exactly one device blasts each note, the vault when it confirms within about 10 s,
otherwise the phone. `haven-go/mesh_publish.go`.

- The device opens the outbox websocket (`GET /`, `Upgrade: websocket`) over the mesh with `Authorization: Nostr
  <24242>` signed by **its mesh key**: `["t", "publish"]`, `["p", <vault's mesh npub>]`, `["expiration", <unix>]` at
  most 5 minutes ahead, no `x`. Same checks as §2.1, spent at the upgrade: one token per connection (replay: 409).
- An unpaired key's `t=publish` token is 403 at the upgrade. A publish connection's **first frame** is
  `["NOTICE", "publish-for-me: on"]`; a device that does not see it (an older vault) sends its notes itself.
- On that connection `["OK", <id>, true, ""]` means the vault **stored the note, kept it in its blast queue on disk (`blast_queue.json`) and queued its
  blast**: a crash after the OK cannot lose it. Every other
  answer is OK false and the device sends the note itself: not the owner's (`restricted:`), signed more than
  5 minutes ago or ephemeral (`blocked:`), already held (`duplicate:`), a replaceable the vault keeps a newer copy
  of, or no blast relays configured (`blocked:`). Old notes are never re-blasted, not even for a paired device.
- One exception to `duplicate:`: a note the vault itself blasted as a first-hand owner write in the last 5 minutes
  (the phone's at-once copy to a 10002 list that names this vault's public relay) gets the plain OK true, since the
  vault is already sending it. Exactly one device blasts it. That blast is the ordinary owner-write one, in memory.
- Without the token (a stranger, the device's catch-up, `?pulled=1`) nothing written over the mesh is blasted, as
  before (`mesh_safety.go`).
- **Phones** (`VaultPublishHandoff`, iOS and Android) hand off only regular kinds (not 0, 3, 10000-39999) and only when
  the author's own kind 10002 write relays are known. Those relays get the note from the phone **at once** and decide
  "Posted"; the hold (10 s) decides only who sends the fan-out to the blast relays. Vault sends: the phone's relay
  keeps a `?pulled=1` copy. Otherwise: the phone's relay blasts it as before, plus the fan-out.

**Answer:**
```json
{"id": "<32 hex>", "token": "<64 hex>", "state": "building"}
```
- `token` is a random 32-byte bearer, shown only in this answer. A keeps only its sha256, in
  `copy_tokens.json` (0600).
- Every later `/copy/v2/<id>…` and `/copy/v2/sync/…` request carries `Authorization: Bearer <token>`.
- A token stops working when:
  - the owner removes B from My Devices on A: the app calls `RevokeCopyTokensC(<B's mesh npub or hex>)`
    (0 revoked, 1 none held). That drops B's tokens and the copies they could read, on disk too;
  - B starts again: one token per device, so a new start replaces that device's old token and its copy;
  - it has been unused for 30 days;
  - A's owner changes;
  - B leaves A's paired set (`SetMeshDevicesC`), the same as Remove device.
- Removing B on B's side forgets A: no resume, no catch-up.

## 3. The first copy

1. **B starts.** `POST /copy/v2/start` (§2). A answers at once and builds in the background.
2. **A builds**, into its cache directory as `copy-<id>/`:
   - **`notes.zip`**: the backup writer's zip (`<store>.jsonl` for every store, as stored, so gift wraps and
     private and chat events stay encrypted), with `accounts.json` as its **first** entry (§3.4), and two differences:
     - `blossom.jsonl` carries only the records of the files in `media.zip`;
     - `settings.json` is added when A has one and it passes §5.
   - **`media.zip`**: the owner's own files (§4), each as `media/<sha256>` in the stored form (no compression).
   - `manifest.json`: §3.1.
   - Every part is written as `<name>.partial` and renamed when complete. A part that is visible is a whole part.
   - Before building, A checks free space for roughly the size of the stores plus the media. Short of that, the
     state is `failed` with `no_space`.
3. **B polls** `GET /copy/v2/<id>` until `state` is `ready` (or `failed`).
4. **B fetches** each chunk: `GET /copy/v2/<id>/<part>` with `Range: bytes=<a>-<b>`, one chunk per request.
   - A answers 206 with exactly those bytes.
   - 416 means the range is outside the part, or not a whole chunk.
   - 409 means A is still building.
5. **B checks** each chunk's sha256 against the manifest and writes it at its offset in `copy-<id>/<part>.partial`.
   It records the chunk in the state file (§3.2).
6. **B restores `notes`** first, once that part is whole and its sha256 matches. It uses the normal restore: owner
   check (§3.4: `accounts.json` read **before any store**, so every listed account's notes are kept), author
   filters, deletions, blob records, bad lines counted.
7. **B restores `media`.** Each `media/<sha256>` is hash-checked, then stored. Its record is restored only when the
   file is.
8. **B applies settings.** The engine leaves the checked `settings.json` for the app, at `copy-settings.json` in
   B's relay root (the parent of `DATABASE_PATH`, the folder holding `.env`; Apple: `haven_database/copy-settings.json`),
   and the app applies it (§5).
9. **Relays.** The relay import job then runs as in setup, for anything A lacked.
10. **Done.** Only when B wrote everything it restored (§3.2 partial). B calls `POST /copy/v2/<id>/done`. A
    deletes `copy-<id>/`, now or 24 h after the build, whichever comes first. B deletes its parts once they are
    restored, and records the copy's `created_at` as the last good catch-up, unless a file the manifest counts did
    not come (damaged in the zip, or missing from it) or a store's entry could not be read to the end: then B drops
    any catch-up it had recorded for A, so the first catch-up compares everything and asks A for what is missing.

### 3.1 Manifest (`GET /copy/v2/<id>`)

```json
{"v": 2, "id": "…", "state": "building|ready|failed", "error": "",
 "owner": "<hex>", "created_at": 1767000000,
 "progress": {"stores_done": 3, "stores_total": 9, "files_done": 10, "files_total": 40},
 "counts": {"outbox": 21000, "chat": 300}, "files": {"count": 40, "bytes": 123456789},
 "settings": "included|none|refused",
 "accounts": ["npub1… (A's owner first)", "npub1…"],
 "parts": [{"name": "notes", "size": 9000000, "sha256": "…", "chunk": 4194304, "chunks": ["…", "…", "…"]},
           {"name": "media", "size": 0, "sha256": "…", "chunk": 4194304, "chunks": []}],
 "zip_key": "<sha256 of the parts' sha256 values, joined in order with \"\\n\">"}
```

**B accepts a ready manifest only when** (`manifest-v2-cases.json`):
- `v` is 2;
- `owner` is B's owner, **or** `accounts` holds at least one of B's own keys (§3.4; `manifest-accounts-cases.json`).
  Every `accounts` entry must be an npub (else `bad_manifest`). An older A sends no `accounts`: then only `owner`
  counts;
- the parts are `notes`, then optionally `media`, each once;
- `chunk` is 4194304;
- every sha256 is 64 lower-case hex;
- `len(chunks) == ceil(size / chunk)`;
- `zip_key` matches the parts.

Anything else is refused, with the error the fixture names.

### 3.2 Resume (`chunk-state-cases.json`)

B's state file `copy-<id>.state.json` holds:
```json
{"v": 1, "id": "…", "zip_key": "…", "done": {"notes": [0, 1], "media": []}, "failures": {"notes:2": 1}}
```

- **A rebuilt zip** (A's copy expired): when a new manifest's `zip_key` differs from the state's, B throws away every
  part and starts over (`restart`).
- **Resuming:** otherwise B fetches only the chunks not in `done`.
- **Bad chunks:** a chunk that fails its hash is fetched again. Its 3rd failure stops the copy with `hash_mismatch`.
- **Whole parts:** once a part is whole, B checks its sha256. On a mismatch, B clears that part's chunks and fetches
  it once more. A second mismatch is `hash_mismatch`.
- **Restores re-run safely:** everything dedupes by event id and sha256.
- **Partial:** an event, file or blob record B fails to write (a store error, a full disk) leaves the copy partial,
  not done: the run ends with `partial`, B keeps both parts and the state (which names what failed in `partial`),
  never calls `/done` and records no catch-up. The next attempt resumes with the held token, reuses the whole parts
  B kept, and restores again. A file that arrives damaged inside a part that passed its hash can't come right from
  the same zip, so it does not make the copy partial (step 10).

### 3.3 Progress lines (`progress-v2-lines.json`)

The engine logs one line per step, which every app parses:
```
COPY stage=<building|fetching|restoring|relays|done|failed> part=<notes|media|-> bytes=<n>/<n> items=<n>/<n> source=<mesh|relays> [error=<code>]
```

- Keys are in that order. Unknown keys after them are ignored.
- `error` is present only on `stage=failed`, and on `done` when settings were refused (`error=settings_refused`).
- On `stage=failed ... error=needs_space`, `bytes=<free>/<need>` carries B's free bytes and the need (parts + restored + 1 GB), so the app words "Needs <need> free, this device has <free>" without measuring.

### 3.4 Accounts (`accounts-refuse-cases.json`, `accounts-merge-cases.json`, `manifest-accounts-cases.json`)

The vault's own keys are its owner and every added account (look-only included). They travel as `accounts.json`:
```json
{"v": 1, "updated_at": 1767000000, "accounts": [{"npub": "npub1…", "name": "BTCforPlebs"}, {"npub": "npub1…"}]}
```
- **npubs and names only, never keys.** Refused, with the reason the fixture names: any string (names included,
  at any depth) holding `nsec1`, `ncryptsec1`, `nostr+walletconnect:`, `bunker:` or 64+ hex digits
  (`secret_value`, checked first: a hex pubkey is refused too, so it can never be mistaken for one); `v` not 1
  (`bad_version`); a field other than these (`unknown_key`); an `npub` that does not decode as one (`bad_npub`);
  a name over 80 characters (`bad_name`); 0 or over 64 accounts (`too_many`).
- **Where it is.** The first entry of `notes.zip` and of every Settings › Back up zip; `accounts` in the manifest
  (§3.1); `GET`/`PUT /copy/v2/sync/accounts` in the catch-up (§6).
- **A writes it** from the app's `copy-accounts.json` in the engine's working dir (the same folder as
  `copy-settings.json`), which the app keeps current with its signing accounts and names: the owner first, then
  each key the file lists that is also own (whitelisted), named from the file. A whitelisted key the file does not
  list (a look-only account, often someone else's npub) never travels, nor does one the file lists but A never
  ticked (Tron, #1810). No file, or one refused as below: the owner only (fail closed).
- **The keep list, `keep.json`** (Logen, 2026-11-06, iPad <- Mac on build 10 dropped a look-only account's notes):
  a copy's `notes.zip` carries it right after `accounts.json`, same shape and checks, no names, up to 512 entries:
  the owner first, then every other key whose notes A holds (its whitelist, look-only included, and its own
  brought-over accounts). B keeps every event by (or, for the inbox, tagging) a key on it, records those
  `accounts.json` does not name as brought over **before the first event goes in** (read only, below), and offers
  or adds none of them: the offer stays `accounts.json`, signing accounts only. A refused `keep.json` refuses the
  copy (`bad_manifest`). No `keep.json` (an older A): `accounts.json` alone, as before. Backup zips do not carry it.
- **B takes it only when it shares at least one** of B's own keys. Sharing none: `wrong_owner` (an own-account zip
  sharing none stays refused). Refused list: `bad_manifest`, nothing restored, nothing offered, and logged.
- **Every event it carries is kept, no account is added** (Logen, 2026-11-06). A copy (paired, bearer-authenticated)
  and a Settings › Back up zip restore keep each event whose author (or, for the inbox, a tagged key) is one of B's
  own keys **or** in the list, in every store, lists and blob records included. Nothing becomes B's own: the
  restore's author filters read the list, the whitelist does not change.
- **Offered to the person, by a linked device only.** After a successful copy restore (and on each catch-up, §6) the engine merges the list into
  B's `copy-accounts.json`. B's app shows the accounts it lacks at setup, asks which to bring, and for each ticked
  one calls `AddAccountsC` and writes it to its whitelist file before the next relay start (the engine's live
  additions end there). An unticked account stays out; its notes stay in the vault, so ticking it later finds them
  all at once. A Settings › Back up zip restore never offers or adds an account (Logen, 2026-11-06): it keeps every
  event the zip holds and records the zip's other accounts as brought over (below) before storing anything.
- **Read only on relays** (Logen, 2026-11-06). Every offered account, and every account a backup zip names, that is not B's own at that moment is recorded
  in the engine's `copy-brought.json` (npubs; never sent anywhere; never shrinks). While it is not B's own, nothing
  by such an account is ever uploaded: the owner sync's upload source (`outboxNegStore.QueryEvents`) drops its events,
  lists included, while its new events still come down. Nor is it served on the public outbox (`brought_reads.go`):
  outbox relay reads and counts drop its events unless the reader is NIP-42 authed as one of B's own keys (or the
  browser build's owner stream), and the public page and mesh photo index skip it. The `/inbox` relay does the
  same for events that tag such an account and none of B's other own keys (one tagging the owner too stays
  visible; its count can come out low, never high). A backup zip's blob records for such an account are not
  restored, so `/list/<pubkey>` and HEAD never answer for them; a linked device's copy keeps them for the
  accounts `accounts.json` names, not for keep-list-only accounts (recorded before the restore).
- **Signing in lifts it** (Logen, 2026-11-06, after #1827). Once a key or signer for such an account is on B (it is
  in the whitelist the app hands the engine; a ticked offer is watch-only and does not lift it), it is own and normal: `broughtAccounts()` leaves out
  every key in `whitelist()`, so its events upload (lists through the usual list rule) and are served on the public
  outbox, the public page and the mesh photo index like any own account's. Its entry stays in `copy-brought.json`,
  so an account removed again is read only again. A
  backup zip's skipped blob records are not rebuilt by signing in (a later restore of that zip does).
- **Merging** (`mergeCopyAccounts`): mine first, then theirs that are new; a name I have stays, a missing one is
  filled; **nothing is ever removed**, by a copy, a restore or a catch-up.
- **Live add without a restart.** `int AddAccountsC(char* accountsJSON)`, same JSON: how many were new (0 or more),
  or -1 when refused as above (and logged). The only way an account becomes own without a restart: the app calls it
  for the accounts the person ticked. No shared-account rule (the person chose them); the app also writes them to
  its whitelist file.
- **Old zips** (no `accounts.json`): restored as before, only when their own notes hold one by the owner.

## 4. Media: the owner's own files

**The rule (Logen, 2026-11-05):** anything the owner saved or mirrored counts as his, with no label. A file goes into
`media.zip`, and into catch-up's `sync/files`, when its blob record (kind 24242) is by **one of this vault's own
keys** (the owner and any added accounts). That covers:
- uploads made while posting;
- drafts and other files never posted;
- encrypted DM files the owner sent;
- other people's photos the owner saved or mirrored:
  - iOS: `MediaBackupActions.saveToVault` (`SourceIndicatorView.swift:221`) and the media grid's mirror
    (`MediaGridItem.swift:197`);
  - Android: `BlossomService.mirrorUrlToLocal`, from the feed viewer, Profile › Save to vault and pasted links
    (`FeedMediaMirrorViewModel.kt:103`, `ProfileViewModel.kt:795`, `MediaGalleryViewModel.kt:334`).

Which notes name a file does not matter.

**Left out:** a file whose record is by any other key, even when an own note names it.

**Photos other people only sent the owner are not in A's store.** Every way a file gets into A's Blossom store needs
a record by one of the vault's own keys:
- an upload is refused unless its kind 24242 is signed by a whitelisted key, or by a paired device's mesh key, whose
  upload is then filed under the owner (§2.1; `init.go` `RejectUpload`, `mesh_devices.go` `meshOwnerIndex`; the mesh
  door checks the same, `mesh_door.go` `meshUploadAuthorized`);
- a restore keeps a blob record only from a whitelisted key or the copy's list, never from a brought-over account
  named by a backup zip (`jsonl.go` `importBlobRecord`);
- neither app mirrors received media unprompted: every save or mirror above is an owner action, and the bulk
  `mirrorFromNoteMedia` reads only the owner's own notes;
- a received DM attachment stays on the sender's server until the owner saves it, and once saved it is his.

The record check is therefore the exclusion, and the copy applies it twice: when it reads the blob index
(`copyOwnBlobRecords`) and in the rule itself (`copyOwnMedia`). Fixture: `media-own-uploads-cases.json`.

## 5. Settings (`settings-allowlist.json`, `settings-refuse-cases.json`)

```json
{"v": 1, "updated_at": 1767000000, "keys": {"zaps_only": false, "wot_depth": 2}}
```

- The **app** writes it, mapping its own config to the contract keys in `settings-allowlist.json`. The app writes
  `copy-settings.json` in its data dir whenever a listed setting changes, with `updated_at` = now.
- The **engine** checks it before adding it to a zip or serving it, and again on B before leaving it for the app.

**Refused** (`settings_refused`), with the reason the fixture names:
- `v` is not 1;
- `updated_at` is missing or in the future by more than 10 minutes;
- a key is not in the allowlist;
- a value has the wrong type;
- any string, at any depth, contains (case-insensitive) `nsec1`, `ncryptsec1`, `nostr+walletconnect:` or `bunker:`;
- any string has a run of 64 or more hex digits.

A refused file is never served or applied. The copy goes on without it, and B's last line says
`error=settings_refused`.

**Synced after the first copy (pick 1).** Each catch-up asks `GET /copy/v2/sync/settings` and sends its own with
`PUT /copy/v2/sync/settings`. Newest `updated_at` wins for every key but `desktop_vaults`. A tie keeps the
receiver's. Each side writes the merge as its `copy-settings.json` only when it changes something there, and its app
applies it on change. An app tells a file it did not write by its content, not only by `updated_at`: a merge can
change the Vault list and keep the newer side's date.

**The Desktop Vault list (`desktop_vaults`, Desktop Vaults P10, `settings-vault-merge-cases.json`).** Type
`object[]`, checked field by field:
- a **Vault** is `{id, name?, kind?, meshNpub?, httpsURL?, order, updatedAt}`, with `meshNpub` an `npub1…`,
  `httpsURL` an `https://…`, at least one of the two, `order` a whole number from 0, `updatedAt` from 1;
- a **tombstone** is `{id, deletedAt}`, for a Vault deleted on some device;
- refused as `bad_type`: any other field, an empty or repeated `id`, a Vault with no address, more than 32 Vaults,
  an `updatedAt` or `deletedAt` later than now plus the 10-minute slack (it would win every merge for its id, and
  such a tombstone would never age out). Not bounded by the file's `updated_at`: an app's first file is dated 1.
  A raw hex key, `nsec1…` or `bunker:` anywhere is `secret_value`, as for every key.
- **left out when empty.** An engine from before P10 has no `desktop_vaults` in its allowlist and refuses the whole
  file as `unknown_key`, so neither the apps nor the engine's merge ever write `"desktop_vaults": []`.

It merges **per Vault id**, never whole-file, on every write from another device (first copy and catch-up alike):
the newer stamp (`updatedAt`, or a tombstone's `deletedAt`) wins for each id, and a tie keeps the receiver's. A
tombstone removes a Vault only when it is newer. Tombstones older than 90 days are dropped. The list comes out
Vaults by (`order`, `id`), then tombstones by `id`. Two lists that each pass can merge to more than 32 Vaults;
the merge then keeps the first 32 in that order, the same on every device, so it never makes a file that is
refused. So a Vault added on one device survives another device's newer
edit of a different Vault.

**A copied Vault grants nothing.** The list holds addresses only. Taking it in never adds a device to the engine's
paired set (`mesh_devices.go`) or the app's My Devices. A Vault whose `meshNpub` is not paired here gets no mesh
sync and no copy v2 trust until the user pairs it. A device that is itself one of the Vaults leaves its own entry
out when it applies the list, matched by its own mesh npub, and never deletes it from the file.

**Never in it:**
- nsec, ncryptsec, bunker secrets;
- NWC strings;
- the mesh key;
- My Devices or any pairing, the device name, the home vault choice. The Desktop Vault list (`desktop_vaults`)
  copies addresses only, and pairing still never copies.
- accounts: they travel as their own `accounts.json` (§3.4), never as a settings key, so the settings secret check
  (no 64-hex) stays as strict as it is.

## 6. Catch-up (every reconnect)

The app calls the engine when a linked device comes into reach. The engine then:

1. **Notes.** For each of `outbox`, `private`, `chat` and `inbox`: `GET /copy/v2/sync/ids?store=<s>&since=<t>`
   (Bearer).
   - The answer is `{ids: [[id, created_at], …], more: bool}`, newest first, at most 5000 per answer.
   - B compares it with its own list for the same window, gets what it lacks (`POST /copy/v2/sync/events {store,
     ids}`, JSONL back), and sends what A lacks (`POST /copy/v2/sync/put?store=<s>`, JSONL body).
   - `since` is the last good catch-up minus 7 days (gift wraps backdate up to 2 days). The first catch-up's `since`
     is the copy's `created_at`.
2. **Every event either side stores from the other** passes the same checks as a restore: id hash, signature,
   author filter per store. An event marked deleted on the receiver is not stored. One that the sender's own
   deletions mark is not sent (fixes #14 and #15).
3. **Media.** `GET /copy/v2/sync/files?since=<t>` lists the owner's own files (§4) added since then:
   `{files: […], more: bool}`, newest first (a second's files by sha256), at most 2000 per answer. With `more`, B
   asks again with `&until=<created_at>&after=<sha256>` of the last file it got. Each missing one is fetched with
   `GET /copy/v2/sync/file/<sha256>` and hash-checked: a 404 (not an own file, or gone) or a hash mismatch is
   skipped, any other answer ends the round unrecorded. B records the catch-up only when it read every page: an A
   that ignores the cursor (an older engine) sends the same page again, and B stops there without recording, so
   older files stay in the next round's window.
   - A cut fetch carries on with a `Range` request from what it holds. Once a day B lists every file, not only the
     window's, so a file missed or without a record is put right.
   - An html, js, svg or xml file is listed and recorded as `application/octet-stream`: it counts as here and can be
     passed on, and its own link still only downloads it.
   - **B's own files to A**, last in the round (`haven-go/copyv2_files.go`), only when both sides allow it
     (`SetCopyFilesC(take, give)`, both off until the app calls it):
     `POST /copy/v2/sync/files/want {files: […]}` (at most 500) answers `{take: bool, want: [{sha256, have}, …]}`,
     then `PUT /copy/v2/sync/file/<sha256>?offset&size&pubkey&type&created_at` with at most 1 MB a piece. `409`
     carries the right offset, `403` = not taken, `422` = the bytes don't match the hash, `507` = no space. A checks
     on the list and on every piece: the switch, the token and that its device is still paired, that the file belongs
     to one of its own accounts, and its own delete lists. An older A answers `404` and nothing is sent.
     After `422` or `507` B goes on with its other files.
   - A fetch asks for no file that would leave less than 1 GB free, and drops its part then. It stops when the app
     switches taking files off. Both sides look at their delete lists once more after a file is in place.
   - **A removed file does not come back** (`haven-go/copyv2_maybe_removed.go`). Each device keeps the day from which it
     has noted every removal (`#deletes-noted` in `copy_sync.json`): always, for a vault that began on a version with
     this; else its first run of one. A restored backup or a damaged list of removals (the delete list,
     `removed_here.json`) sets it to now, and it is never later than now. A clock from
     before 28 November 2026 is wrong: no day is written then, and one saved from before that date counts as none. A file missing
     here is left alone when it is older than that day, or when its record is here without it (one set aside as damaged
     is still fetched). This holds for the part of the daily full list from before the usual week, and for each file
     another device offers. The usual week and a first copy work as before.
     - After a damaged list even the usual week is checked this way, up to when the damage was found. A list that is
       there but can't be read just now: no file is taken, and the round is not marked, so it is tried again. An
       unreadable delete list is not written over: `sync/deletes` answers `500`, and the owner's own delete `503`.
     - A paired device whose `copy_sync.json` is damaged or gone does not count as one that never copied: its next
       catch-up brings the usual week, and older files by the rule above. Can't it be read, the round fails.
4. **Settings** (§5).

5. **Trust rank** (`haven-go/copyv2_trust.go`). A device that does not rank for itself (a phone) asks for each of
   its signed-in accounts: `GET /copy/v2/sync/trust?account=<64 hex>&since=<builtAt of the copy it holds, or 0>`
   (Bearer, the same copy token: a paired device's mesh key, never the account key; nothing is signed).
   - `200`: the Haven's `wot_rank_<account>.json` with **only the rows a device can show**: the account's own
     follows (ring 1) and everyone whose score is at or over `floor` (45; `trustrank.HandoffFloor`). The body is
     `{account, builtAt, version: 2, params, maxHop, viewBar, floor, people: [[pubkey, score 0-100, ring], …]}`.
     The whole trimmed file is sent; there is no changed-rows form yet.
   - Optional `globe: [[pubkey, score 0-100, ring, via], …]` (`trustrank.Globe`), for the globe only; the feed never
     reads it. It is not trimmed at `floor`. For each ring 3 to 5 (`GlobeFromHop`..`GlobeHop`, as far as `maxHop`)
     it holds that ring's top 300 (`GlobePerRing`) by score, owner-muted people and score 0 left out, best first.
     `via` is the person's highest-scored follower one ring in. Each `via` that is not already a row is added as a
     row too (ring 2 rows are only these links), so every row walks back to a ring-1 person in `people` with no relay
     call. Within a ring the top rows come first, so a ring's first 300 rows are its top and any later ones are
     links. Older engines and apps ignore the field (version stays 2).
   - Optional `haze: {"3": [[pubkey, score 0-100], …], "4": […]}` (`trustrank.Haze`), for the globe's zoomed-out
     rings only: never tappable, no `via`. For ring 3 and ring 4 only (no ring 5), as far as `maxHop`, it holds the
     people ranked after that ring's `globe` top, best first: ring 3 to 1,000 people in all (at most 700 haze rows,
     `HazePerRing(3)`), ring 4 to 2,000 (at most 1,700, `HazePerRing(4)`). Owner-muted people, score 0, and anyone
     already a `globe` row are left out, so nobody is in both. It comes from the same rank B as `globe`, needs no
     extra reads, and is not trimmed at `floor`. A haze over its cap is left out by the writer, so it can never
     cost the copy its `people` or `globe`. Older engines and apps ignore the field (version stays 2).
   - `globe` comes from its own rank (`globewalk.go`, rank B): after the depth rule ends the feed walk, the Haven
     reads the lists of the last ring's top 300, ring by ring, out to ring 5 (`GlobeHop`), and ranks every list
     that pass asked for out to ring 5. A list only the globe step asked for is marked globe-only for that account
     (each account has its own marks, `wot_deep/globe_only_<account>.bin`) and left out of the rank that makes
     `people` (rank A), which uses only the lists its feed walk asked for (`wot_deep/own_lists_<account>.bin`). The
     list store is shared, but another account's lists never count in either rank. So `people` and every feed score are what
     they would be without the globe step. The marks go when the account signs out.
   - `maxHop` is the furthest ring in `people`, `globe` or `haze` (so no row is ever past it); `params.maxHop` is
     how far the feed's rank (`people`) reached.
   - `204`: the device's copy is as new as the Haven's. `404`: the Haven does not rank that account, has no result
     yet, or is an engine from before this.
   - B keeps a copy only when it is for the account it asked for, `version` 2, newer than the one it holds, and
     every row is a hex pubkey with a score 0-100 in rings 1 to `maxHop` (at most 6); and, when `globe` is there, at
     most 2,700 globe rows (9 × 300: chain links need links of their own), each a hex pubkey with a score 0-100 in rings 2 to 5 (and `maxHop`) and a hex `via`; and, when `haze` is
     there, only rings `"3"` and `"4"` (and `maxHop`), at most 700 and 1,700 rows, each a hex pubkey with a score over
     0 and at most 100, in no other haze ring and not a `globe` row. A haze that breaks these is dropped and the
     rest of the copy is kept (so a later engine's haze never blocks a copy); anything else is dropped and
     the last good copy stays. The Haven writes no haze when it has no `globe`. The file is kept next to the WoT cache and its `builtAt` is its age.
   - A Mac or a box ranks for itself and never asks. Nothing is ever sent the other way: `PUT` is 404.
   - A box (`havend`) serves its result like a Mac (Desktop Vaults P12, Logen 2026-11-24). Its engine ranks the
     accounts havend writes into `copy-accounts.json` (the first account and each signed-in one, never a watch-only
     one) and answers only devices in the paired set havend writes (`HAVEN_MESH_DEVICES_FILE`, P9); a device taken
     out by Remove has a dead token within the engine's 5 s re-read, and after a restart. Known gap (Tron, PR 2520,
     older than P12): while havend cannot read nv-mesh's npub it writes no `self`, and the token check skips the
     paired set then, so any unexpired token is still let in until the npub is readable. A box has no app to send the rank nudge, so a
     phone takes a box's new result at its hourly check or its next catch-up.
   - It never fails or delays the catch-up's mark: a 404 or a refused copy just leaves the device without one.
   - **Rank only, no first copy** (Logen, 2026-11-25, `haven-go/copyv2_rank_only.go`). A phone paired with a Mac or a
     box gets its rank before, or without, any vault copy. `POST /copy/v2/rank-start` takes the start's proof (§2:
     B's mesh key, `p` = A, 60 s, one use, paired set; the account key is 403) with `u` naming
     `/copy/v2/rank-start`, so a rank proof never starts a copy and a start proof never gets a rank token. It builds
     nothing and answers `{"token": <64 hex>, "state": "rank"}`. That token reads `GET /copy/v2/sync/trust` and
     nothing else (any other `/copy/v2/*` with it is 401). A second rank start replaces that device's rank token
     only, never its copy token; Remove device and unpair drop it with the rest. B keeps it apart from the copy
     token (`copy_peers.json` key `<peer>#rank`), so A never becomes a device B "copied from" (`CopyHeldPeersC`).
     `RankPullC(peer, base, startAuth)` runs one pull in the copy runner: the copy token if B holds one, else the
     rank token, else (or when A answers 401) a new rank token on `startAuth`. It ends with
     `RANK_PULLED peer=<npub> got=<accounts with a new copy>[ error=<code>]`. A's rank nudge is answered for a device
     holding only a rank token too. An engine from before this answers the rank start 401 (`auth_refused`).
   - The `204` is answered from the start of the Haven's file (account and builtAt), without reading the rows.
   - When an account signs out, its copy is removed at the next catch-up or engine start; on a Mac or box its own
     result and crawl checkpoint go at the next round. Only when the app's account file (`copy-accounts.json`) is
     readable: without it nothing is removed. The shared list store stays.

6. **Distant posts** (`haven-go/copyv2_distant.go`, after 5). A Haven that ranks fetches, every 30 minutes and
   only while the crawler may run, the feed notes (feed kinds plus kind 5, the last `FEED_SYNC_WINDOW_DAYS`) of
   each account's top 500 **distant connections** (ring 3 and out, highest score first, ties by pubkey, the
   account's public mutes left out: `trustrank.Distant`) from its seed relays into its feed store
   (`haven-go/distant_posts_job.go`). A device that does not rank asks for each signed-in account:
   `GET /copy/v2/sync/distant?account=<64 hex>&round=<tag>` (Bearer, the same copy token; nothing is signed).
   - `round` is the tag of B's last whole answer (left out the first time). The tag changes when a round stores
     new notes for that account, when A's result for it changes, and when A restarts. `204`: the tag is current,
     nothing to send.
   - `200`: the current tag in `X-Distant-Round`, then JSONL of the feed store's notes by that account's distant
     connections in the feed window, kind 5 first, then newest first, at most 2,000 notes and 8 MB (about 250
     notes, 267 KB on Logen's map). An empty body is a Haven with nobody distant. `404`: the Haven does not rank that account, has no result yet, or is an
     engine from before this.
   - B makes the same pick of 500 from its own rank copy (which step 5 just brought up to date) and keeps a
     line only when its author is on that list, its kind is a feed kind or 5, and it passes the restore's checks
     (id, signature, NIP-09). Kept notes go to B's feed store, where the age prune removes them like any other.
   - B asks by A's round, not by time: the job may fetch a note hours after it was written (it waits while the
     window is open or an import runs), so a time mark would skip it. B records the tag only after a whole
     answer; a 404, a cut or over-long body is not recorded. It never fails or delays the catch-up's mark.

7. **Desktop Vault status** (`haven-go/copyv2_status.go`, `haven-go/vault_status.go`). Not part of the
   catch-up: a device asks when it shows "Your desktop Vault" in Your Space. `GET /copy/v2/sync/status` (Bearer,
   the same copy token: a paired device's mesh key, never the account key; nothing is signed). Other methods are
   404.
   - `200`: `{version: 1, at, state, pausedWhy?, accounts: […]}`. `state` is `running`, `paused` (`pausedWhy`:
     `app` = the Mac window is open or Run in background is off; `busy` = an import or copy is running or ran in
     the last minute), `idle`, or `off` (this engine never ranks). Each account (only those this Haven ranks):
     `{account, running, ring?, ringDone?, ringTotal?, listsRead?, refresh?, cut?, finishedAt, fullAt?,
     refreshAt?, capped?, result?: {builtAt, people, maxHop, rings: [n per ring], distantByShown: [101 counts],
     viewBar}, distantAtBar, distantFetchAt?, distantFetchPeople?, distantFetchNew?, handoffs: [{device, role,
     tookAt?, builtAt?, checkedAt}]}`. Times are Unix seconds.
   - `distantByShown[s]` counts ring-3-and-out people whose score rounds down to `s`, so a device can count the
     distant connections at its own slider bar; `distantAtBar` is that count at `viewBar`.
   - `handoffs` lists only devices paired now. `tookAt` is when A last sent that device a rank copy (step 5,
     `200`); `checkedAt` when it last asked at all (written at most hourly for a `204`). A keeps these and the
     last distant fetch in `vault_status_marks.json` next to the WoT cache.
   - It carries no pubkeys of other people, no scores per person and no notes.
   - B asks with `VaultStatusFromC(peer, base)` (`haven-go/copyv2_status_client.go`): `{status}` or `{error}` with
     `not_paired` (no copy token for that peer yet), `auth_refused`, `not_found` (an engine from before this),
     `bad_answer` or `unreachable`. The app keeps the last good answer and when it came, to say how old it is.
   - On a Linux box the same answer also goes to `vault_status.json` in the vault folder every 15 s
     (`haven-go/vault_status_file.go`); havend serves it to signed-in accounts as `GET /api/box/vault-status`
     (`{status, writtenAt}`) for the box dashboard's Trust ranking card. Not over the mesh.
   - The ranking itself goes to the box's own web app as `GET /api/box/trust-rank?since=<builtAt>`
     (`haven-go/internal/box/routes_trust_rank.go`): first account only, for that account only, cut at the same
     floor as a device's copy (`trustrank.HandoffFloor`). Not over the mesh.

Before the notes, **accounts** (§3.4): B `GET /copy/v2/sync/accounts` and takes A's, then `PUT`s its own, which A
takes the same way. Each side **offers** the other's list to its app (copy-accounts.json) only when the lists share an
account; neither adds an account by itself, and neither removes one.

The **trust rank** (step 5) is fetched right after the accounts and the device set, before the notes: a phone that
leaves the app cuts the link, and a cut run still leaves it ranked (LogePhone, 2026-11-23).

A catch-up ends with one §3.3 line, `COPY stage=done part=- … source=mesh` or `COPY stage=failed part=- … source=mesh
error=<code>` (#2480). The apps stamp the catch-up time from it, never at the start, so a cut run stays due. A catch-up
that fails with `unreachable` or `cancelled` stays due; any other failure is stamped, so it waits the usual 15 min. A
catch-up's line never changes another device's pending first copy.

This is an id-list diff, not NIP-77. The engine has no owner key to answer NIP-42 for `/private` and `/chat`, so it
uses the copy token on the own-device port instead.

## 7. Errors (`errors-v2.json`)

Every code, where it comes from, and what B does.

| Code | Means | B does |
|---|---|---|
| `auth_refused` | 401 | stops; shows "Couldn't sign in to <name>" |
| `token_refused` | a resume whose held token A refused (or B lost) | starts over with a new start signed by B's mesh key; a paired device whose first copy stopped this way, with nothing pending, starts it again (`CopyRefusedPeersC`) |
| `not_owner` | 403 | stops |
| `not_found` | 404 (expired or deleted copy) | starts over |
| `building` | 409 | waits |
| `range` | 416 | refetches by the manifest |
| `no_space` | A is short of disk | falls back to relays and says so |
| `needs_space` | B is short (parts + restored + 1 GB) | stops before fetching; "Needs X GB free, this device has Y" |
| `wrong_owner` | the manifest's owner isn't B's and its accounts share none of B's (§3.4) | stops |
| `unsupported_version` | the manifest is `v` > 2 | stops; asks for an update |
| `bad_manifest` | anything else wrong in the manifest, or a refused `accounts.json` (§3.4) | stops |
| `hash_mismatch` | 3 bad tries on one chunk, or a whole part twice | stops; the next reconnect starts over |
| `unreachable` | no link | the pending copy tries again every 15 s (resuming with the held token) for 5 min from the first miss, then shows a failed state with Try again (a fresh 5 min); a reconnect also resumes it. A catch-up is not retried |
| `nothing_restored` | the restore stored nothing | shows the error, never "Done" |
| `partial` | B failed to write some of what it restored (§3.2) | keeps both parts and the state, never "Done"; the next reconnect resumes and restores again |
| `settings_refused` | §5 | finishes without settings, one line saying so |
| `cancelled` | the user stopped it | keeps the state for a later resume |

## 8. Old backups

A v2 `notes.zip` only adds `accounts.json` and `settings.json` (plus the trimmed `blossom.jsonl`), which old
readers skip (`jsonl.go importFromZip` reads `.jsonl` entries only). Settings › Back up zips now carry
`accounts.json` too, and a restore checks ownership with it (§3.4) but neither adds nor offers an account. Old backup zips restore unchanged: no accounts, no settings,
no media part, owner check by their notes.
