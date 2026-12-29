# Nostr Vault for Linux, native

The Mac app, for Linux: the vault runs on the machine itself (no Docker), starts on boot, and on a desktop has a
window and a tray icon. The same programs as the `nostr-vault-linux` container (havend + haven-engine, nv-mesh,
the web app's box build), run by systemd instead of `supervise.sh`. Raspberry Pi OS, Debian 12+, Ubuntu 22.04+;
arm64 and x86-64.

Install the package from a release (`linux/README.md`):

```sh
sudo apt install ./nostr-vault_<version>_arm64.deb    # add --no-install-recommends on a machine with no screen
sudo nostr-vault-setup --owner npub1…              # or open Nostr Vault from the apps: it asks the same
```

## The Mac app, on Linux

| Mac | Linux |
|---|---|
| Setup (whose vault, where) | the window's first page: make my key, I have a key, or use a signer app (`nv_first.py`), then the folder and the port (both can be typed). Or `nostr-vault-setup` with an npub (pkexec from the window) |
| The relay in the app (libhaven) | `nostr-vault.service`: havend, which runs haven-engine on 127.0.0.1:3355 |
| The mesh engine (`macEngineOptions`) | `nostr-vault-mesh.service`: nv-mesh, the same options (linux/mesh/README.md) |
| The window | `nostr-vault-desktop`: the vault's web app in a WebKitGTK window: feed, vault, Vault Mesh (`#/devices`), settings |
| Menu bar item | tray icon: status, Open, New Note, Feed / Messages / Profile / Web of Trust / Vault / Vault Mesh / Settings, Copy box npub |
| Closing the window | the window and its web view end (WebKit's web and network processes with them); the tray starts over on its own, small, and Open makes a new window, still signed in |
| Closing with a filled-in form | closing the window or quitting asks "Discard your changes?" first, when the page has something unsaved or unsent (`nv_close.py`); a page that hangs never keeps it open |
| A window that draws nothing | it checks it draws (its page answers, WebKit put pixels in it); if not, it starts over with DMA-BUF switched, then GPU compositing off, keeps what worked in `~/.config/nostr-vault-desktop/renderer.json`, and last shows a GTK page that opens the vault in the browser (`nv_paint.py`). A page that never answers (a cached copy of the web app that spins) first gets WebKit's cache moved aside to `~/.cache/nostr-vault-desktop.bak-<time>` (kept; sign-ins, localStorage, IndexedDB and cookies stay), at most once a day; WebKit processes of the window that outlived it are ended at the next start (only by the first instance, never a running window's; links and the logs terminal open without the window's variables, so another app's WebKit is never taken for ours; the newest 3 .bak folders are kept); if the page still never answers after that, in a drawing mode that drew before (or once every mode has failed: a GPU hang looks the same), it starts once in safe mode: only the web app's refillable caches (feed, inbox, private, chat, lists, blossom, wotlists, installed napplet pages) move aside to `~/.local/share/nostr-vault-desktop.safe-<time>` (kept); localStorage (sign-ins, keys), cookies and every other database (nv-keyring, wallet, drafts, Un-delete copies, follow backups, napplet storage, any store added later) stay in place, at most once a day; no judging while the frame clock is stopped (screen off) (`nv_heal.py`). A page that spins before it draws (its web process busy, never answering) first starts over with the window's own small font set: WebKitGTK's Skia font list is quadratic in font family names, so a computer with a huge font collection spins every page's first layout; a few known fonts (DejaVu, Noto, Liberation, Cantarell, Ubuntu, Noto Color Emoji, a CJK fallback) are linked into `~/.cache/nostr-vault-desktop/fontconfig` with its own `fonts.conf` and cache (`FONTCONFIG_FILE`, exposed to WebKit's sandbox), kept for that WebKitGTK version once it draws; never when `FONTCONFIG_FILE` was set by hand (`nv_fonts.py`). From its first try the window's fontconfig uses only its own cache (`~/.cache/nostr-vault-desktop/fontconfig/own`: the computer's font folders and rule files, the user's font config when it names no cache folder): a corrupted shared cache in `~/.cache/fontconfig` hung WebKit's page (2026-12-06); the user's and the system's caches are never read, written or deleted. DMA-BUF starts off only on the NVIDIA driver. An update restarts an open window on the new version (postinst sends it SIGUSR2) |
| Alerts, links, unread | alerts stay on when the window is opened again; `nostr:` and `nostrvault:` links from other apps open their page in the window, and never do more than show it; the unread count is in the title and beside the tray icon (`nv_shell.py`) |
| Notifications with the window closed | the tray says "Something new in your vault" when a mention, a reply or a message comes, once per burst; a click opens the window. It follows Settings › Notifications and says nothing when alerts are off there. It holds no key: the vault only leaves it the times in `/run/nv-news/news.json` (a Flatpak: `news.json` in its data folder), which no network address serves; another account on the same computer can read those times (`nv_alerts.py`) |
| Key on this computer | the web app's sign-in offers to keep the account's key here. The key, its password and every question stay in the window's own screens (`nv_key_ui.py`) and in `nv-signer`, a child of the window; the page gets signatures, never the key. Only the vault's own page, on a port held by systemd, can ask, and an answer goes only to the page load that asked (`nv_bridge.py`, `web-vault/src/signer/APP_SIGNER.md`). It needs WebKitGTK 2.40 |
| Saving a file | into Downloads, under a free name, with a notice; the Flatpak asks where first, since it can't reach your folders by itself (`nv_shell.py`) |
| Launch at login | the vault on boot (systemd); the tray at login (`/etc/xdg/autostart`) |
| Update | `apt install` the newer `.deb`: data, owner and port stay |

A machine with no screen is the same minus the window: the vault's page is on `http://<machine>:23355/` for
any phone or computer on the network, as with the container.

## The package

One `nostr-vault` package per arch (arm64, amd64), for every machine:

| | |
|---|---|
| The vault | `/usr/lib/nostr-vault/`: havend, haven-engine, nv-mesh, prepare, drive. `/usr/share/nostr-vault/web`: the web app. `/usr/bin/nostr-vault-setup`. The systemd units. Users `nvvault` (uid 10002) and `nvmesh` (10001): the container's uids, so a Docker box's data dir works as it is. |
| The window and tray | `/usr/bin/nostr-vault-desktop` (Python, GTK 3, WebKitGTK 4.1, AyatanaAppIndicator), its setup page, the menu entry, the tray's autostart and the pkexec policy for `nostr-vault-setup`. Their libraries are `Recommends`: a machine with no screen installs with `--no-install-recommends` and these files sit unused. |

`Depends` names the newest glibc the binaries ask for, read from them by `package.sh`, so apt refuses a system that
is too old instead of nv-mesh failing at start.

## Services

| Unit | Runs | As |
|---|---|---|
| `nostr-vault-prepare.service` | `prepare`: the data dir 0711 (the vault's), `mesh/` 0755 (the mesh's), as `supervise.sh` does | root, once |
| `nostr-vault-drive.service` | only while the drive with the vault on it isn't connected: looks every 5 s and starts the vault once it is back | root |
| `nostr-vault-port.socket` | holds `NV_PORT` from boot and hands it to the vault, so no other user of the computer can take it while the vault is stopped or restarting. `nostr-vault-port.service` is its helper and does nothing | systemd (root) |
| `nostr-vault.service` | havend on `NV_PORT` (all addresses), the engine on 127.0.0.1:3355, the mesh door on 127.0.0.1:`NV_PORT+1` (or the next free ones, below) | `nvvault` |
| `nostr-vault-mesh.service` | nv-mesh; its key `mesh/key/` is readable by it alone | `nvmesh` |

Both programs: no capabilities, no new privileges, a read-only system (`ProtectSystem=strict`) with only their own
folders writable, nice 10, the container's memory caps (1.5 GB vault, 512 MB mesh). `nostr-vault-setup` adds a
drop-in when the data dir isn't `/var/lib/nostr-vault`. Stop or start the vault: `sudo systemctl stop nostr-vault`
(the mesh stops with it). It stays stopped until you start it: the port stays held, and a page or phone that asks for it
waits. Change the port with `sudo nostr-vault-setup --port <port>`, not by hand in `vault.env`: systemd has to hold the
new one. Logs: `journalctl -fu nostr-vault -u nostr-vault-mesh`.

Settings: `/etc/nostr-vault/vault.env` (`NV_OWNER`, `NV_DATA_DIR`, `NV_PORT`, …; no secrets, so 0644: the
window reads the port from it). Anything secret (backup `NV_S3_*`) goes in `/etc/nostr-vault/secrets.env` (0600).

### Ports

A new vault starts on 23355: nothing common uses it (8080 often has something on it), no browser blocks it, it is below
the ports Linux gives programs by itself (32768 and up), and it ends in the engine's 3355. When it, the one after it (the
mesh door) or 3355 is taken, `nostr-vault-setup` picks the next free one and saves it in `vault.env` (`NV_PORT`,
`NV_MESH_DOOR_PORT`, `NV_ENGINE_PORT`). A `--port` that is taken is an error. A vault that is set up keeps its ports, also
through an update: one from before stays on 8080.

### Folders and drives

`nostr-vault-setup --places` lists where the vault can live, most free space first. The window shows the same list, and
`--suggest` takes the first that isn't an SD card. Every place in it is one `nvvault` can write to. Left out, and refused
with the reason when typed: a folder in someone's home, a USB drive that opens only for who is logged in
(`/media/<user>`, `/run/media/<user>`: mount it in `/mnt` instead), a read-only drive, and a drive whose format keeps no
owner (exFAT, NTFS, FAT).

Setup and each start note the vault's drive in `/etc/nostr-vault/data-drive`. A start without that drive makes nothing
in its place: the vault stays stopped, the window and the log say which drive is missing, and it starts by itself once
the drive is back (`lib/drive`). The same goes for a vault moved with Storage › Move vault: its drive is noted when the
vault stops and at each start, so an old empty folder in the drive's place is never opened as the vault. A vault you
copied to another drive yourself: `sudo nostr-vault-setup --new-ok`.

A drive with less than 50 MB left: the window says the drive is full, and where (`/run/nostr-vault-drive-full`).

### When setup fails

The vault has a minute to answer, or three when it runs and is only slow; one that keeps stopping is given up on sooner.
Then setup says why in a sentence
and puts back what was there: the old settings, or, on a first setup, none, with nothing left running. The next try can
use another place. Files in the vault's folders are never touched.

## Pairing and the mesh

As on the Mac and the container: the box makes its own mesh key on first start (never the owner's key; the vault and
the mesh never get the owner's), the owner adds the box's npub on the phone (My Devices › Add a device: scan, or
the tray's **Copy box npub**), and havend lets in the devices the owner's 10063 lists. Strangers reach only the
capped mesh door. Nothing publishes the home IP: only own devices get answers to traversal offers.

## Update

`apt install` a newer `.deb` (or the newer package for dnf, pacman, apk). The app's **Update Nostr Vault** says the same: havend runs no
update itself here (no `NV_UPDATE_HOOK`). An in-app updater needs a release signing key first (the sha256 in the
manifest comes from the same release as the file, so it catches a broken download, not a forged one).

## Build

On Debian 12 (bookworm), from the repo root: `linux/native/build.sh arm64 amd64`. The other arch's nv-mesh is
cross-built (see the script's header for the packages). Out: `linux/native/out/` (one `.deb` per arch and the
manifest). Attach all of `out/` to a GitHub release.
