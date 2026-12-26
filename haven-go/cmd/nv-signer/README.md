# nv-signer

The part of the Linux app that holds the account key. The window starts it and is the only one that talks to it. The web page never does: it asks the window, and the window passes on only `sign`, `encrypt` and `decrypt`.

```
nv-signer --state ~/.local/share/nostr-vault-desktop/keys
```

- Nothing else goes in the arguments, and nothing in the environment. Keys and passwords come over stdin.
- It opens no socket, uses no network and writes no log.
- It ends when stdin closes, within 2 seconds. Close stdin and wait for it before restarting the app.
- One account is open at a time. Every request that uses the key names the account.

The files in `--state` are the signer's own copies of the account's lists, and the websites and wallet link agreed to (`<pubkey>.lists`, keyed hashes, 0600). The locked keys and the keyring are the window's.

## Requests

One JSON object per line in, one per line out, in order. `id` is anything; it comes back as it was.

| `op` | Fields | Answer |
|---|---|---|
| `status` | | `pubkey` if an account is open |
| `make` | `password` | `pubkey`, `ncryptsec`, `nsec` (to show once) |
| `import` | `password`, and `nsec` or `ncryptsec`; `check` when it is the window opening what it just saved | `pubkey`, `ncryptsec` |
| `open` | `ncryptsec`, `password`; `pubkey` to check it is the expected account; `boxNpub`, this box's mesh npub | `pubkey` |
| `box` | `pubkey`, `boxNpub` | `ok`. For a box that got its mesh npub after the account was opened |
| `close` | | `ok` |
| `sign` | `pubkey`, `event` (`kind`, `created_at`, `tags`, `content`); for a deletion (kind 5) also `deleted`, the events it deletes | `event`, signed |
| `encrypt`, `decrypt` | `pubkey`, `scheme` (`nip44` or `nip04`), `peer`, `text` | `text` |
| `export` | `pubkey`, `password` as typed now, `as` (`ncryptsec` or `nsec`) | the key in that form |
| `delete` | `pubkey` | a question, then `ok` |
| `answer` | `token`, `yes` | what the question was about |

`make` and `import` don't open the account. Save the locked key, read it back, and `open` what was read.

**A key made here.** `make` writes the time in `<pubkey>.lists` (`madeAt`). While there is no kind 0, 3 or 10002 in that file, the window tells the page the key is new (`made`, in `APP_SIGNER.md`), so:

- The first lists of such a key are written there before the signature is given out. If that fails, the answer is `not_saved` and nothing is signed.
- `import` takes the time out, also for a key that is here already: it may have been used elsewhere. `check` leaves it.
- For an hour the first save of a list isn't asked about. After that only one dated before the key was made isn't: it can't replace a list saved since, and the next one is still asked about.

`delete` removes the signer's own files. Delete the key file and the keyring entry after its `ok`.

`deleted` is a list beside `event`, not in it: the whole events named by the deletion's `e` tags, as the relay gave them (`created_at`, `kind`, `tags` and `content` count; other fields are ignored). The signer works out each id from the event and reads its kind there. An id with no matching event of this account is asked about, so without `deleted` every deletion by id asks.

Always pass `boxNpub` when the box has one. Without it, a login to a normal domain with the box's npub in front isn't recognised as the mesh.

An answer with `error` (`code`, `message`) means nothing was done. No error repeats what was sent.

## Questions

When something needs a yes, the answer is `ask` instead: a `token`, and `why`, a list of reasons. Draw it in the window, never in the page, then send `answer`. A token works once, for that exact event, for 5 minutes, while the same account is open.

`make`, `import` and `export` don't ask. Their password has to come from the window's own box, typed for that step.

| `code` | Meaning | Also set |
|---|---|---|
| `kind_not_listed` | A kind of event the app doesn't normally sign | `kind` |
| `erase_account` | Asks relays to erase the account (62) | |
| `delete_account` | Delete this key from the computer | |
| `list_first` | First save of this list here, so nothing to compare with (not for a key just made, above) | `kind`, `now` entries |
| `list_emptied` | The list would be empty | `kind`, `was` |
| `list_shrank` | Over half of 10 or more entries would be gone, counting what was taken out in the last 30 days | `kind`, `was`, `now` still there |
| `profile_unclear` | The profile isn't valid, or names a field twice | |
| `lightning_changed` | The profile's lightning address isn't the one last signed here, or is gone | `detail` |
| `device_added` | A mesh device would be let in (10063) | `detail` |
| `delete_list` | Deletes a list or the profile | `kind` |
| `delete_unclear` | A deletion that can't be read, or names an event id that matches nothing in `deleted`. One for each, 10 at most | `detail` |
| `many_deletions` | More than 10 deletions in 10 minutes | `now` |
| `delete_media` | Deletes a file from a media server | |
| `media_action` | Another action on a media server | `detail` |
| `vault_admin` | Changes this vault: pairing, accounts, devices, restore, move, first copy and anything else not known to be harmless | `detail` |
| `site_login` | A login to another website that can change something there (any method but GET). Asked until there is a yes, then never again for that site: scheme, name and port | `detail`, the site |
| `app_data` | App data other than the wallet backup, or a backup that doesn't open as this account's own wallet link (NIP-44) | `detail` |
| `wallet_changed` | A wallet backup whose link isn't the last one agreed to here, or the first one. The link spends money, so it isn't in the question | |
| `delete_backup` | Clearing that backup | |

`detail` comes from the event. Show it as plain text.

## Always refused

`secret_key` (this account's key in any form, or anyone's nsec), `mesh` (pairing messages, and logins to mesh addresses), `no_server` (a media login that doesn't name its server), `unclear_login` (an address that can be read two ways), `wrong_date`:

- a login dated more than 10 minutes from now, either way
- a media login without exactly one `expiration` in plain digits, or ending more than 1 hour and 10 minutes from now
- a list, the profile, any kind from 30000 to 39999 (articles, listings, videos, songs, app data) or a deletion (5) dated more than 10 minutes ahead. If a relay already holds one dated further ahead, a newer one can't be signed until that date is near.

## What it doesn't stop

Code that gets into the page can post, and can read messages and private app data, while the window is open. It can't get the account key.
