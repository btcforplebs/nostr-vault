#!/bin/sh
# The Linux app's account key (nv_keys.py, nv_key_ui.py) with a system keyring, without one, and with one that is locked
# and waits on its own prompt. Run it on a throwaway machine or container, as a normal user, with nv-signer built:
#   NV_SIGNER=<nv-signer> key-test.sh <files|screens|copy> <yes|no|locked> [out dir for the screens' pictures]
#     files    key-file-test.py. NV_SMALL_DISK=<an empty tiny file system> adds the runs on a full disk; NV_ONLY="TheKeyring TheKeyringLocks"
#              runs only the keyring's own tests (the others don't depend on it and take a minute or two)
#     screens  key-screen-test.py on a headless X11 display
#     copy     key-copy-wayland-test.py in a sway on a headless X11 display: use it with "no"
#     yes      GNOME Keyring, unlocked. no: a session bus with no keyring on it. locked: GNOME Keyring, locked again after
#              it was set up
# Needs python3-gi, GTK 3, gir1.2-secret-1, gnome-keyring, dbus-run-session, Xvfb (xvfb-run) and xclip; copy: sway, wl-clipboard and xdotool.
set -u
WHAT=${1:-}; RING=${2:-}; HERE=$(cd "$(dirname "$0")" && pwd)
case "$WHAT.$RING" in files.yes|files.no|files.locked|screens.yes|screens.no|screens.locked|copy.no) ;;
  *) echo "usage: $0 <files|screens|copy> <yes|no|locked> [out dir]" >&2; exit 2 ;; esac
[ -x "${NV_SIGNER:-}" ] || { echo "set NV_SIGNER to the built nv-signer" >&2; exit 2; }

if [ -z "${NV_KEY_INNER:-}" ]; then
  # A home of its own: a keyring already here is not touched.
  HOME=$(mktemp -d); trap 'rm -rf "$HOME"' EXIT
  export HOME NV_KEY_INNER=1 NV_KEYRING="$RING" NV_STILLS="${3:-}"
  unset XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME WAYLAND_DISPLAY
  export XDG_RUNTIME_DIR="$HOME/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"
  set -- dbus-run-session
  if [ "$RING" = no ]; then # a bus that can start nothing
    printf '%s' '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd"><busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen><policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>' > "$HOME/bus.conf"
    set -- dbus-run-session --config-file="$HOME/bus.conf"
  fi
  xvfb-run -a -s "-screen 0 1280x900x24" "$@" -- "$HERE/key-test.sh" "$WHAT" "$RING"
  exit $?
fi

if [ "$RING" != no ]; then
  dbus-update-activation-environment DISPLAY >/dev/null 2>&1
  printf 'keyring' | gnome-keyring-daemon --unlock --components=secrets >/dev/null 2>&1
  python3 -I - "$RING" <<'P' || exit 1
import sys, gi
gi.require_version("Secret", "1")
from gi.repository import Secret
service = Secret.Service.get_sync(Secret.ServiceFlags.LOAD_COLLECTIONS, None)
collection = Secret.Collection.for_alias_sync(service, "default", 0, None)
if collection is None or collection.get_locked():
    sys.exit("the test's keyring didn't start")
if sys.argv[1] == "locked" and service.lock_sync([collection], None)[0] != 1:
    sys.exit("the test's keyring didn't lock")
P
fi
if [ "$WHAT" = files ]; then
  exec python3 -I "$HERE/key-file-test.py" ${NV_ONLY:-}
fi
if [ "$WHAT" = copy ]; then
  export NV_OUTER="$DISPLAY"
  cat > "$HOME/in-sway" <<S
GDK_BACKEND=wayland python3 -I "$HERE/key-copy-wayland-test.py" > "$HOME/copy.log" 2>&1
swaymsg exit
S
  printf 'xwayland disable\nfor_window [title=".*"] floating enable\nexec sh %s\n' "$HOME/in-sway" > "$HOME/sway"
  WLR_BACKENDS=x11 WLR_RENDERER=pixman timeout 60 sway -c "$HOME/sway" >"$HOME/sway.log" 2>&1
  cat "$HOME/copy.log" || cat "$HOME/sway.log"
  grep -q '^key-copy-wayland-test rc=0$' "$HOME/copy.log"; exit $?
fi
exec python3 -I "$HERE/key-screen-test.py"
