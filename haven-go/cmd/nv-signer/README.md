# nv-signer

The part of the Linux app that holds the account key. The window starts it and is the only one that talks to it. The web page never does: it asks the window, and the window passes on only `sign`, `encrypt` and `decrypt`.

```
nv-signer --state ~/.local/share/nostr-vault-desktop/keys
```

- Nothing else goes in the arguments, and nothing in the environment. Keys and passwords come over stdin.
- It opens no socket, uses no network and writes no log.
- It ends when stdin closes, within 2 seconds. Close stdin and wait for it before restarting the app.
- One account is open at a time. Every request that uses the key names the account.

The files in `--state` are the signer's own copies of the account's lists (`<pubkey>.lists`, keyed hashes, 0600). The locked keys and the keyring are the window's.

## Requests

One JSON object per line in, one per line out, in order. `id` is anything; it comes back as it was.

| `op` | Fields | Answer |
|---|---|---|
| `status` | | `pubkey` if an account is open |
| `make` | `password` | `pubkey`, `ncryptsec`, `nsec` (to show once) |
| `import` | `password`, and `nsec` or `ncryptsec` | `pubkey`, `ncryptsec` |
| `open` | `ncryptsec`, `password`; `pubkey` to check it is the expected account; `boxNpub`, this box's mesh npub | `pubkey` |
| `close` | | `ok` |
| `sign` | `pubkey`, `event` (`kind`, `created_at`, `tags`, `content`) | `event`, signed |
| `encrypt`, `decrypt` | `pubkey`, `scheme` (`nip44` or `nip04`), `peer`, `text` | `text` |
| `export` | `pubkey`, `password` as typed now, `as` (`ncryptsec` or `nsec`) | the key in that form |
| `delete` | `pubkey` | a question, then `ok` |
| `answer` | `token`, `yes` | what the question was about |

`make` and `import` don't open the account. Save the locked key, read it back, and `open` what was read.

`delete` removes the signer's own files. Delete the key file and the keyring entry after its `ok`.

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
| `list_first` | First save of this list here, so nothing to compare with | `kind`, `now` entries |
| `list_emptied` | The list would be empty | `kind`, `was` |
| `list_shrank` | Over half of 10 or more entries would be gone, counting what was taken out in the last 30 days | `kind`, `was`, `now` still there |
| `profile_unclear` | The profile isn't valid, or names a field twice | |
| `lightning_changed` | The profile's lightning address isn't the one last signed here, or is gone | `detail` |
| `device_added` | A mesh device would be let in (10063) | `detail` |
| `delete_list` | Deletes a list or the profile | `kind` |
| `delete_unclear` | A deletion that can't be read | `detail` |
| `many_deletions` | More than 10 deletions in 10 minutes | `now` |
| `delete_media` | Deletes a file from a media server | |
| `media_action` | Another action on a media server | `detail` |
| `vault_admin` | Changes this vault: pairing, accounts, devices, restore, move, first copy and anything else not known to be harmless | `detail` |
| `app_data`, `delete_backup` | App data other than the wallet backup, or clearing that backup | `detail` |

`detail` comes from the event. Show it as plain text.

## Always refused

`secret_key` (this account's key in any form, or anyone's nsec), `mesh` (pairing messages, and logins to mesh addresses), `no_server` (a media login that doesn't name its server), `unclear_login` (an address that can be read two ways).

## What it doesn't stop

Code that gets into the page can post, and can read messages and private app data, while the window is open. It can't get the account key. A deletion that names a list only by event id is noticed only if this signer made that version.
