# Nostr Vault for Linux

Your vault on a Linux machine: a Raspberry Pi 4/5, a mini PC, a home server or a desktop, arm64 or x86-64.
It runs natively, like the Mac app: system services that start on boot and, on a desktop, a window and a tray icon
(`native/README.md`). You reach it on your local network (and over the mesh). Nothing opens a
port on your router, and the vault never gets your secret key. A key you make or bring in stays in the app's window on
that computer, locked with your password; with a signer app it stays in that app.

## Install

Download the package for your system and machine from the
[releases](https://github.com/btcforplebs/nostr-vault/releases) (the Linux ones end in `-linux`), check it against
the release's `SHA256SUMS` (`sha256sum -c --ignore-missing SHA256SUMS`), then install it and set the owner:

```sh
sudo apt install ./nostr-vault_<version>_arm64.deb            # Debian, Ubuntu, Raspberry Pi OS (or _amd64)
sudo dnf install ./nostr-vault-<version>-1.x86_64.rpm         # Fedora (or .aarch64)
sudo pacman -U ./nostr-vault-<version>-1-x86_64.pkg.tar.zst   # Arch (or -aarch64)
apk add --allow-untrusted ./nostr-vault-<version>-r0.x86_64.apk   # Alpine, as root (packaging/alpine)
sudo nostr-vault-setup --owner npub1… --data /mnt/ssd/nostr-vault
```

`nostr-vault-setup` takes your **npub** (only that account can manage the vault; nobody can claim it by visiting
first), `--data` for where the vault lives (a USB SSD lasts much longer than an SD card) and `--port`
(23355, or the next free one when you leave it out). It starts the vault and prints its address to open, e.g.
`http://192.168.1.20:23355/`. On a machine with no screen, add
`--no-install-recommends` to apt so it skips the window's libraries. The Flatpak (`flatpak/README.md`) is for
desktops and has no mesh.

On a desktop you can also skip the terminal: install the package and open **Nostr Vault** from your apps; it
asks the same questions.

On a computer on the same network, open that address, sign in with a Nostr browser extension, and approve the box in
**My Devices** (as with the Mac app). On a phone, use the Nostr Vault app: run `sudo nostr-vault-setup --pair` on the
box and scan its code. A phone's browser can only look around there: signer apps and bunker links need `https`, and the
page is plain `http`. The box makes its own device key on first start; that one isn't your account's key.

To update, install the newer package the same way: your vault's data, owner and port stay (a vault from before new ones
started on 23355 keeps 8080). A different `--data`
folder starts an empty vault there; to move a vault, use **Storage › Move vault** in the app (below).

### Other devices can't open it: the firewall

If the page opens on the box but not from another computer or a phone, the box's firewall is closed. Open the vault's
port (`sudo nostr-vault-setup --show` names it, here 23355):

```sh
sudo ufw allow 23355/tcp                                                         # Ubuntu, Debian, when ufw is on
sudo firewall-cmd --permanent --add-port=23355/tcp && sudo firewall-cmd --reload   # Fedora, when firewalld is on
```

This lets in your own network. Don't forward the port on your router.

### Move the vault to another drive

**Storage › Move vault to…** copies the vault to a drive mounted in `/mnt`, checks the copy, and starts from there. A
drive your desktop opened by itself (in `/media` or `/run/media`) opens only for you, so mount it in `/mnt` first. It
has to be formatted as ext4 or another Linux format, not exFAT, FAT or NTFS.

```sh
lsblk -f                                   # find the drive, here /dev/sda1, and its UUID
sudo mkdir -p /mnt/ssd
echo 'UUID=<its UUID> /mnt/ssd ext4 defaults,nofail 0 2' | sudo tee -a /etc/fstab   # there again after a restart
sudo mount /mnt/ssd
sudo mkdir /mnt/ssd/nostr-vault
sudo chown nvvault: /mnt/ssd/nostr-vault   # the vault runs as this user
```

Then type `/mnt/ssd/nostr-vault` in the app. If a move fails, the page says why, and your vault goes on where it was.

## Day to day (native)

| | |
|---|---|
| Logs | `journalctl -fu nostr-vault -u nostr-vault-mesh` |
| Stop / start | `sudo systemctl stop nostr-vault` / `start` (the mesh goes with it) |
| Settings | `sudo nostr-vault-setup --show`; change them with `sudo nostr-vault-setup --owner … --data … --port …` |
| Add a phone | `sudo nostr-vault-setup --pair`: scan the code with the phone (Vault Mesh › Add a device), check the four words on both |
| Devices | `sudo nostr-vault-setup --devices`; remove one with `sudo nostr-vault-setup --unpair npub1…` |
| Update | install the newer package (data, owner and port stay) |

## Uninstall

```sh
sudo apt remove nostr-vault      # Debian, Ubuntu, Raspberry Pi OS (apt purge also removes its settings)
sudo dnf remove nostr-vault      # Fedora
sudo pacman -R nostr-vault       # Arch
apk del nostr-vault              # Alpine, as root
flatpak uninstall app.nostrvault.Desktop   # adding --delete-data deletes the vault too
```

None of them deletes your vault, except the Flatpak's `--delete-data`. The package lists what stays as it goes, and
`sudo nostr-vault-setup --stays` shows it before:

- **Your vault:** `/var/lib/nostr-vault`, or the folder you picked, and the one you moved it to.
- **Its settings:** `/etc/nostr-vault`, and `/etc/systemd/system/nostr-vault*.d`. Installing it again picks up both.
- **Two system users:** `nvvault` and `nvmesh`. On Alpine also the logs in `/var/log/nostr-vault`.
- **The window's own files**, in each person's home folder: `.local/share/nostr-vault-desktop`,
  `.config/nostr-vault-desktop` and `.cache/nostr-vault-desktop`. If you keep your key in the app, it is in the first
  one: save a copy of your key before you delete that folder.

## The Docker box (not for users)

`Dockerfile`, `compose.yml` and `supervise.sh` build and run the same programs as one container,
`nostr-vault-linux`. It is Logen's box for the web app only; nobody else runs it, and users install a package. The
container gets at most 1.5 GB of memory and low CPU priority, restarts by itself (`unless-stopped`), and shares the
machine's network: the vault listens on `NV_PORT` (8080), and on loopback only the engine (3355) and the mesh door
(8081).

## Inside the container (for the four lanes)

| | |
|---|---|
| `/app/bin/supervise` | the one supervisor (under tini). Starts as root only to set up `/data`, then runs each program as its own user with no capabilities and no new privileges (setpriv), at nice 10. Starts either again when it exits (1 s, doubling to 30 s; back to 1 s after a minute up), stops both on `docker stop`. Refuses to start without a valid `NV_OWNER`. |
| `/app/bin/havend` (uid 10002 `vault`) | the vault (haven-go/cmd/havend): the relay websocket at `/` (Upgrade), Blossom, the web app and the owner-only box API under `/api/box/` (NIP-98), all on `NV_PORT`. It runs `/usr/local/bin/haven-engine` (pure Go, Badger) on `127.0.0.1:3355`. |
| `/app/bin/nv-mesh` (uid 10001 `nvmesh`) | the mesh (linux/mesh/README.md). Own devices reach `NV_PORT`; strangers only the mesh door (`NV_MESH_DOOR_PORT`, 8081). |
| `/app/web` | the web app (`NV_WEB_DIR`), built with `NV_BOX=1`: served at the box's root, its vault the box itself. |
| `/data` | `NV_DATA_DIR`: the host path the owner chose. Mode 0711, havend's: `box/` (device key, state), `vault/` (the engine's), `mesh-devices.json`. `mesh/` is nv-mesh's (0755): `key/` (0700, the mesh key, nv-mesh only), `npub`, `status.json`. |

Environment: `NV_OWNER` (npub or hex; required unless a store sets `NV_SETUP_CODE`, below), `NV_DATA_DIR=/data`, `NV_PORT=8080`, `NV_MESH_DOOR_PORT=8081`
(= `HAVEN_MESH_PLAIN_PORT`), `NV_WEB_DIR=/app/web`, `NV_ENGINE_BIN`, `NV_VERSION` (the build's commit). The health
check passes when anything answers HTTP on `NV_PORT`.

For app stores (Start9, Umbrel), three more switches:

- `NV_SETUP_CODE`: claim mode for a store with no install form. With no `NV_OWNER` and no `box/owner`, havend serves
  only a setup page on `NV_PORT` (no vault, relay or box API). The owner opens it and sends their npub with the code
  (Umbrel's app password); the npub is saved to `box/owner` and the box starts as theirs. A visitor without the code
  can't claim it (5 wrong codes a minute from one address, or 100 from all, then a wait), the code must be 12+ characters, and a saved owner is never
  replaced. `supervise.sh` reads `box/owner` on later starts; a broken or linked `box/owner` stops the box rather
  than reopening claim mode.
- `NV_UPDATE_VIA=startos|umbrel`: the store updates the box, so Update answers `managed` and the box screen says to
  update from the StartOS Marketplace or the Umbrel App Store.
- `NV_MOVE_ROOT=` (set, empty): Storage › Move is off, because the store owns the disk.

## Build

From the repo root, on any machine with Docker Buildx. The Go programs and the web app build on the machine's own
arch; nv-mesh (Rust) builds per target, so the foreign arch builds under emulation (slow the first time, then cached):

```sh
docker buildx build --platform linux/arm64,linux/amd64 -f linux/Dockerfile -t nostr-vault-linux .
```

`linux/test/check.sh` checks the scripts and the compose file.

CI (`.github/workflows/linux-image.yml`) builds the image for amd64 and arm64, each on its own runner, and starts it
to check havend answers. On each published Linux release it pushes both as one index,
`ghcr.io/btcforplebs/nostr-vault-linux:<version>` (the tag without the `v`, never `latest`), and writes the index
digest into the release notes. The Start9 and Umbrel packages pin that digest. Pull requests that touch the image
only build and start it.

## Release

The Android release must stay GitHub's **Latest**: Obtainium and `releases/latest` links take the Latest release's
files, and a Linux release's Alpine `.apk` packages look like an Android app (v3.3.3-linux took Latest on
2026-12-07 and broke Obtainium). So a Linux release is always published with `--latest=false`, never `--latest`.
Use `linux/release.sh`, which does that and checks Latest afterwards:

```sh
linux/release.sh draft v3.3.4-linux <full commit sha> <files dir> notes.md   # add --prerelease for a beta
linux/release.sh publish v3.3.4-linux   # fails if Latest isn't an Android release (vX.Y.Z-bN) afterwards
```

The files dir holds the `nostr-vault-linux-release-files` artifact from `linux-deb.yml`, the Alpine `.apk`s, the
Flatpaks and `SHA256SUMS`. Nothing for Linux reads `releases/latest`: the docs and this README link release tags,
and the web app's APK button picks the Android release by tag (`web-vault/src/components/get-app.js`).
