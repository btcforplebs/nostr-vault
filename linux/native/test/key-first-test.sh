#!/bin/sh
# From the first start to the first feed in the real window (key-first-probe.py): a key made here (at once, and with
# the window closed halfway), and one brought in.
# As root on a throwaway machine, never a box in use: it takes the vault's settings away for the test, and puts them back.
#   key-first-test.sh deb <out dir>       a systemd machine with the package installed and set up
#   key-first-test.sh flatpak <out dir>   the Flatpak installed for everyone
# Nothing here reaches a relay: the Flatpak runs in a network of its own, and the machine has no way out meanwhile.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); WHAT=${1:-}; OUT=${2:-}
case "$WHAT" in deb|flatpak) ;; *) OUT="" ;; esac
[ -n "$OUT" ] || { echo "usage: $0 <deb|flatpak> <out dir>" >&2; exit 2; }
if [ "$WHAT" = flatpak ]; then
  [ "${NVF_OWN_NET:-}" = 1 ] || NVF_OWN_NET=1 exec unshare -n sh "$0" "$@"
  ip link set lo up
fi
APP=app.nostrvault.Desktop ENV=/etc/nostr-vault/vault.env bad=0
mkdir -p "$OUT"; chmod 777 "$OUT"
T=$(mktemp -d /tmp/nv-first.XXXXXX) || exit 1
chmod 755 "$T"; cp "$HERE/key-first-probe.py" "$T/"; chmod 644 "$T/key-first-probe.py"
# A session bus that can start nothing: no keyring, whose own prompt nobody here would answer (key-test.sh has those).
echo '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd"><busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen><policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>' >"$T/bus.conf"
way4="" way6=""
# Up again for whatever comes next, as another device sees it: the page answers about half a second before the relay
# behind it does (a WebSocket gets a 503 until then). curl keeps a WebSocket open until -m ends it.
relay_up() {
  at=$(ip -4 -o addr show scope global | awk '{ sub("/.*", "", $4); print $4; exit }'):$(sed -n 's/^NV_PORT=//p' "$ENV")
  for i in $(seq 1 60); do
    [ "$(curl -s -m 1 -o /dev/null -w '%{http_code}' --http1.1 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
      -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' "http://$at/")" = 101 ] && return 0
    sleep 1
  done
  return 1
}
back() {
  if [ -e "$T/vault.env" ]; then
    mv -f "$T/vault.env" "$ENV"
    nostr-vault-setup --sd-ok >/dev/null 2>&1 || echo "NOTE: the vault from before the test didn't come back"
  fi
  [ -z "$way4" ] || ip route add $way4
  [ -z "$way6" ] || ip -6 route add $way6
  [ "$WHAT" = flatpak ] || relay_up || { echo "FAIL: the vault put back takes no WebSocket on this machine's network address"; exit 1; }
}
trap back EXIT; trap 'exit 130' INT TERM HUP
if [ "$WHAT" = deb ]; then
  mv "$ENV" "$T/vault.env" || exit 1
  way4=$(ip route show default | head -1); [ -z "$way4" ] || ip route del default
  way6=$(ip -6 route show default 2>/dev/null | head -1 | sed 's/ expires [^ ]*//'); [ -z "$way6" ] || ip -6 route del default
fi

# What pkexec does after a yes: this one program, as root. Always the usual folder, whatever drives this machine has.
root_side() { # root_side <folder>, until it has a file "over"
  while [ ! -e "$1/over" ]; do
    if [ -s "$1/ask" ]; then
      args=$(cat "$1/ask"); mv "$1/ask" "$1/asked"
      owner=$(printf '%s' "$args" | grep -oE -- '--owner npub1[02-9ac-hj-np-z]{58}' | cut -d' ' -f2)
      out=$(nostr-vault-setup --owner "$owner" --sd-ok 2>&1); code=$?
      printf '%s\n%s\n' $code "$out" >"$1/answer.new"; chmod 644 "$1/answer.new"; mv "$1/answer.new" "$1/answer"
    fi
    sleep 0.2
  done
}

for mode in new later again; do
  # A person of its own each time, so nothing is left from the run before.
  W=nvf$mode$$; useradd -m $W
  RUN=/run/user/$(id -u $W); mkdir -p /run/user; install -d -m 700 -o $W "$RUN"
  if [ "$WHAT" = flatpak ]; then
    runuser -u $W -- env -i HOME=/home/$W PATH=/usr/bin:/bin LANG=C.UTF-8 XDG_RUNTIME_DIR="$RUN" T="$T" OUT="$OUT" APP=$APP MODE=$mode \
      xvfb-run -a -s "-screen 0 1280x900x24 -nolisten tcp" dbus-run-session -- sh -c 'flatpak run --filesystem="$OUT" --env=NV_STILLS="$OUT" \
      --command=python3 $APP -I - /app/bin/nostr-vault-desktop $MODE <"$T/key-first-probe.py"' >"$OUT/first-$mode.txt" 2>"$OUT/first-$mode.log"; rc=$?
  else
    systemctl stop nostr-vault nostr-vault-mesh; rm -f /etc/nostr-vault/vault.env
    ASK=$T/ask-$mode; install -d -m 700 -o $W "$ASK"
    root_side "$ASK" & ROOT=$!
    runuser -u $W -- env -i HOME=/home/$W PATH=/usr/bin:/bin LANG=C.UTF-8 XDG_RUNTIME_DIR="$RUN" NV_STILLS="$OUT" NV_ROOT_ASK="$ASK/ask" NV_ROOT_ANSWER="$ASK/answer" \
      xvfb-run -a -s "-screen 0 1280x900x24 -nolisten tcp" dbus-run-session --config-file="$T/bus.conf" -- python3 -I "$T/key-first-probe.py" /usr/bin/nostr-vault-desktop $mode \
      >"$OUT/first-$mode.txt" 2>"$OUT/first-$mode.log"; rc=$?
    touch "$ASK/over"; wait $ROOT
    grep -qE "^/usr/bin/nostr-vault-setup --owner npub1[a-z0-9]{58} --data /" "$ASK/asked" || { echo "FAIL: setup was asked for as: $(cat "$ASK/asked" 2>/dev/null)"; rc=1; }
  fi
  cat "$OUT/first-$mode.txt"; [ $rc = 0 ] || { bad=1; tail -25 "$OUT/first-$mode.log"; }
done
echo "RESULT key-first $WHAT fail=$bad"; [ "$bad" = 0 ]
