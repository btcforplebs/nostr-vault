# Nostr Vault for Linux

Your vault on a Linux machine: a Raspberry Pi 4/5, a mini PC, a home server or a desktop, arm64 or x86-64.
It runs natively, like the Mac app: system services that start on boot and, on a desktop, a window and a tray icon
(`native/README.md`). You reach it on your local network (and over the mesh). Nothing opens a
port on your router, and the box never holds your secret key.

## Install

Download the package for your system and machine from the
[releases](https://github.com/btcforplebs/nostr-vault/releases) (the Linux beta is a pre-release), check it against
the release's `SHA256SUMS` (`sha256sum -c --ignore-missing SHA256SUMS`), then install it and set the owner:

```sh
sudo apt install ./nostr-vault_<version>_arm64.deb            # Debian, Ubuntu, Raspberry Pi OS (or _amd64)
sudo dnf install ./nostr-vault-<version>-1.x86_64.rpm         # Fedora (or .aarch64)
sudo pacman -U ./nostr-vault-<version>-1-x86_64.pkg.tar.zst   # Arch (or -aarch64)
apk add --allow-untrusted ./nostr-vault-<version>-r0.x86_64.apk   # Alpine, as root (packaging/alpine)
sudo nostr-vault-setup --owner npub1… --data /mnt/ssd/nostr-vault
```

`nostr-vault-setup` takes your **npub** (only that account can manage the vault; nobody can claim it by visiting
first), `--data` for where the vault lives (a USB SSD lasts much longer than an SD card) and `--port` (8080). It
starts the vault and prints its address, e.g. `http://192.168.1.20:8080/`. On a machine with no screen, add
`--no-install-recommends` to apt so it skips the window's libraries. The Flatpak (`flatpak/README.md`) is for
desktops and has no mesh.

On a desktop you can also skip the terminal: install the package and open **Nostr Vault** from your apps; it
asks the same two questions.

On a computer on the same network, open that address, sign in with a Nostr browser extension, and approve the box in
**My Devices** (as with the Mac app). On a phone, use the Nostr Vault app: run `sudo nostr-vault-setup --pair` on the
box and scan its code. A phone's browser can only look around there: signer apps and bunker links need `https`, and the
page is plain `http`. The box makes its own device key on first start; it never sees your nsec.

To update, install the newer package the same way: your vault's data, owner and port stay. A different `--data`
folder starts an empty vault there; to move a vault, use **Storage › Move vault** in the app.

## Day to day (native)

| | |
|---|---|
| Logs | `journalctl -fu nostr-vault -u nostr-vault-mesh` |
| Stop / start | `sudo systemctl stop nostr-vault` / `start` (the mesh goes with it) |
| Settings | `sudo nostr-vault-setup --show`; change them with `sudo nostr-vault-setup --owner … --data … --port …` |
| Add a phone | `sudo nostr-vault-setup --pair`: scan the code with the phone (Vault Mesh › Add a device), check the four words on both |
| Devices | `sudo nostr-vault-setup --devices`; remove one with `sudo nostr-vault-setup --unpair npub1…` |
| Update | install the newer package (data, owner and port stay) |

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

## The Archy package

`archy/manifest.yml` and the `archy` stage of `Dockerfile` are Nostr Vault as an Archy (Archipelago OS) app: only
havend and its engine (`NV_MODE=archy`), as uid 10002 from the start, with a read-only root and no capabilities. There
is no nv-mesh, host network or web app: devices arrive through Archy's own FIPS node. `archy/start.sh` replaces
`supervise.sh` there. `archy/check.py --image <ref>` runs an image the way the manifest says and checks all of this.
CI does that for amd64 and arm64 on pull requests that touch the image, and keeps the test image as the run's
`nostr-vault-archy` artifact (an OCI archive: `skopeo copy oci-archive:… containers-storage:localhost/…`). Nothing
publishes it yet.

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
