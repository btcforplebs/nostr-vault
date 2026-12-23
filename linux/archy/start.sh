#!/bin/sh
# Starts the Archy (Archipelago OS) package's one program: havend, which runs the vault engine. There is no nv-mesh
# (Archy's own FIPS node is the only node) and no web app. Unlike linux/supervise.sh it never runs as root and never
# changes a file's owner: Archy gives /data to uid 10002 (manifest.yml data_uid) and restarts the container itself.
# The owner is havend's business alone (box/owner, claimed with NV_SETUP_CODE), so it isn't read here.
set -eu
umask 077
: "${NV_DATA_DIR:=/data}"
export NV_DATA_DIR

refuse() { echo "nostr-vault: $1" >&2; exit 64; }
[ "${NV_MODE:-}" = archy ] || refuse "this image is the Archy package and needs NV_MODE=archy (the Linux box is nostr-vault-linux)"
[ "$(id -u)" != 0 ] || refuse "must not run as root (manifest.yml sets user 10002)"
[ -d "$NV_DATA_DIR" ] && [ -w "$NV_DATA_DIR" ] || refuse "$NV_DATA_DIR isn't there or uid $(id -u) can't write to it"

exec nice -n 10 "${NV_BIN:-/app/bin}/havend"
