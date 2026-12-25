# The page and the Linux app: signing with a key on this computer

What the page (`app-channel.js`, `app.js`, `app-key-removal.js`) says to the desktop app's window, and what the window answers. The key, its password and every question stay in the window. The tests' stand-in, `test/support/app-signer.mjs`, answers as written here.

## How they talk

Two events on `window`. `detail` is always a JSON **string**, so it crosses from the page's script world to the app's.

| Event | From | `detail` |
|---|---|---|
| `nv-signer-ask` | page | `{"v":1,"id":"…","op":"…","tapped":true, …}` |
| `nv-signer-answer` | app | `{"v":1,"id":"…","ok":true, …}` or `{"v":1,"id":"…","error":{"code":"…"}}` |

- `id` is 32 hex characters, new for each request. Answer each one once, with the same `id`. Answers can come in any order.
- `tapped`: the person has just clicked or typed. It is a hint, not proof.
- `error` carries a code only. The page has its own words for each and shows nothing the app writes.

**The page looks for the app** only in a build for a box, when the user agent has `NostrVaultLinux/`. It sends `hello` and waits 3 seconds. No answer means nothing new is shown. So the app's script has to be listening before the page's own scripts run (document start).

**What the window has to check, on every request:** the top frame only, the exact address it opened (`http://127.0.0.1:<port>`, path `/`), and that the vault still holds that port. Otherwise answer `wrong_place`. Ignore a `detail` that isn't a string: it can arrive as an object. Listen from a script world of its own, so page code can't reach the app's handler directly.

"Top frame only" keeps out mini apps and other addresses, but not a frame from the vault's own address: it can send the event on `parent`, and the window hears it as the page. Such a frame can already do anything the page can, so don't count on this check for it.

**A request belongs to the page load that asked.** Without this, an answer sent after the page changed is heard by the next page.

- Check the place and the port again right before every good answer. If either is wrong by then, answer `wrong_place`.
- When the page goes (a reload, another address, a crash, the window closing), drop its requests without an answer, close their boxes and questions as a no, and end its sign-out tokens. One screen stays: "Your password is still in the keyring", after a `delete`. The key is already gone and only the person can finish that, so it closes when they close it, and an update waits for it. The page that asked still gets no answer.

## Requests

| `op` | Fields | Answer | What the window does |
|---|---|---|---|
| `hello` | | `keys`: the pubkeys with a key file here. `made`: `[{ "pubkey", "at" }]`, those a new person's first steps are for (below) | Never opens a key or asks anything |
| `sign` | `pubkey`, `event` (`kind`, `created_at`, `tags`, `content`); for kind 5 also `deleted` | `event`, signed | Passes them to `nv-signer`, draws its question if there is one |
| `encrypt`, `decrypt` | `pubkey`, `scheme` (`nip44`, `nip04`), `peer`, `text` | `text` | Same |
| `add` | | `pubkey` | "Keep a key on this computer": make one or bring one in. Answers once it is saved, read back and open |
| `move` | `pubkey`, `ncryptsec` | `pubkey` | Asks for that key's password. Answers only when the key is this account's and is saved, read back and open. The page deletes its copy on this answer |
| `backup` | `pubkey` | | "Back up your key", which always asks for the password. Answers when closed |
| `signout` | `pubkeys` | `token` | "Have you saved your key?", once for all of them. Deletes nothing |
| `delete` | `pubkey`, `token` | | Deletes that key: `nv-signer`'s files, the key file, the keyring entry |
| `stop` | `stop`: an earlier `id` | none | The page stopped waiting. Close that request's question as a no |

`deleted` holds the whole events a deletion names by id (`kind`, `created_at`, `tags`, `content`). The page leaves out one it doesn't have, and `nv-signer` then asks.

**`made`** lists only keys the app made, never one brought in, and `at` is when, in seconds. It comes from `nv-signer`'s own record, so there is nothing to keep in step:

- A key is left out once it has signed a kind 0, 3 or 10002. That is saved before the page gets the signature; if it can't be, the answer is `not_saved` and there is no signature.
- Bringing in a key takes it out, also when that key is already here.
- A record that is missing or damaged means the key isn't in `made`.

**`token`** is at least 128 random bits. It stands until the page that asked goes, and only for the pubkeys in its `signout`. A `delete` with any other token or pubkey answers `declined` and deletes nothing. Deleting a key that is already gone answers `ok`, because the page tries again after a failure.

**A locked key.** `sign`, `encrypt` and `decrypt` never answer `not_open`: the window unlocks and does the request again. It shows one password box however many requests wait. If the person closes it, everything waiting gets `locked`, and so do later requests with `tapped` false, without a new box. The page asks for things on its own (relay logins, new messages), and a box that keeps coming back can't be dismissed.

## Error codes

| `code` | When |
|---|---|
| `cancelled` | The person closed `add`, `move`, `backup` or `signout`. Nothing changed |
| `declined` | No to one of `nv-signer`'s questions, or it ran out |
| `locked` | The key wasn't unlocked |
| `no_key` | No key file for that pubkey |
| `signer_gone` | `nv-signer` stopped and couldn't be started again |
| `wrong_place` | The checks above failed |
| `secret_key`, `mesh`, `no_server`, `unclear_login`, `wrong_date`, `bad_request` | `nv-signer`'s own, passed on |
| `not_saved` | A new key's first list wasn't signed: `nv-signer` couldn't save its record of it |
| `internal` | Anything else |

After `locked`, `signer_gone` or no answer the page treats the request as unanswered, not refused, and may ask again later.

## How long the page waits

3 seconds for `hello`, 6 minutes for `sign`, `encrypt` and `decrypt` (a question stands for 5), an hour for the rest. After that, or when the account signs out, it sends `stop` and ignores a late answer.

## Signing out

Sign out, Remove Account and Reset Everything all go in this order:

1. `hello`, for the keys here now. An account counts if its key is here, however it signs in on the page.
2. `signout`, with all of them at once. On `cancelled` the page stops here, with nothing changed.
3. The page stops, then `delete` for each key. If one fails, the page deletes nothing more and offers Try again.
4. The page deletes its own data.
