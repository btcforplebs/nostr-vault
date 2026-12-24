#!/bin/sh
# The account key in the Flatpak's real window, with the Flatpak installed for everyone. As root on a throwaway machine:
#   key-window-flatpak.sh <probe|port|crash|backup> <keytool> <out dir>
#   probe   key-window-probe.py, as key-window-test.sh runs it for the packages
#   port    while the app runs, nobody else gets the port, however often havend ends
#   crash   the window crashes with a password typed: neither it nor a key is left anywhere
#   backup  a locked key saved to a file through the desktop's save dialog is there, outside the sandbox, and opens
# backup needs xdg-desktop-portal with its GTK dialogs, xdotool, and fuse.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); WHAT=${1:-}; KT=${2:-}; OUT=${3:-}
[ -n "$OUT" ] && [ -x "$KT" ] || { echo "usage: $0 <probe|port|crash|backup> <keytool> <out dir>" >&2; exit 2; }
# A network of its own, so the app always gets the same port and tests can run side by side.
[ "${NVK_OWN_NET:-}" = 1 ] || NVK_OWN_NET=1 exec unshare -n sh "$0" "$@"
ip link set lo up
APP=app.nostrvault.Desktop BIN=/app/bin/nostr-vault-desktop W=nvkf-$WHAT
id $W >/dev/null 2>&1 || useradd -m $W
id nvthief >/dev/null 2>&1 || useradd -m nvthief
rm -rf "/home/$W/.var" "/home/$W/saved"; mkdir -p "$OUT"; chmod 777 "$OUT"
rm -f "$OUT/flatpak-$WHAT".txt "$OUT/flatpak-$WHAT".log # an earlier run's: not to be read as this one's
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; chmod 755 "$T"; cp "$HERE"/key-window-*.py "$HERE/port-thief.py" "$T/"; chmod 644 "$T"/*
# where the sandbox looks for the folder of files a person picked
RUN=/run/user/$(id -u $W); rm -rf "$RUN"; mkdir -p /run/user; install -d -m 700 -o $W "$RUN"
install -d -o $W "/home/$W/.config" "/home/$W/.config/xdg-desktop-portal"
printf '[preferred]\ndefault=gtk\n' >"/home/$W/.config/xdg-desktop-portal/portals.conf"
NPUB=$("$KT" gen | cut -d' ' -f2)
x() { runuser -u $W -- env -i HOME=/home/$W PATH=/usr/bin:/bin LANG=C.UTF-8 XDG_RUNTIME_DIR="$RUN" T="$T" OUT="$OUT" NPUB="$NPUB" APP=$APP BIN=$BIN \
  XDG_CURRENT_DESKTOP=GNOME xvfb-run -a -s "-screen 0 1280x900x24 -nolisten tcp" dbus-run-session -- "$@"; }
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }

case "$WHAT" in
  probe)
    x sh -c 'flatpak run --filesystem="$OUT" --env=NV_STILLS="$OUT" --env=NV_TEST_NPUB="$NPUB" --command=python3 $APP -I - $BIN <"$T/key-window-probe.py"' \
      >"$OUT/flatpak-probe.txt" 2>"$OUT/flatpak-probe.log"; rc=$?
    cat "$OUT/flatpak-probe.txt"; [ $rc = 0 ] || tail -25 "$OUT/flatpak-probe.log"
    exit $rc ;;

  port)
    # havend is set up, then killed again and again while the thief tries. Inside the sandbox: its pids are its own.
    x sh -c 'flatpak run --env=NV_TEST_NPUB="$NPUB" --command=python3 $APP -I - $BIN <"$T/key-window-port.py"' >"$OUT/flatpak-port.txt" 2>"$OUT/flatpak-port.log" & P=$!
    for i in $(seq 1 60); do grep -q '^PORT ' "$OUT/flatpak-port.txt" && break; sleep 0.5; done
    port=$(sed -n 's/^PORT //p' "$OUT/flatpak-port.txt")
    [ -n "$port" ] || { no "the app never came up"; tail "$OUT/flatpak-port.log"; echo "RESULT flatpak port fail=1"; exit 1; }
    r=$(setpriv --reuid nvthief --regid nvthief --clear-groups python3 -I "$T/port-thief.py" "$port" 15)
    case "$r" in *"GOT none") ok "havend ending again and again: $r" ;; *) no "the thief: $r" ;; esac
    wait "$P"; grep '^PASS\|^FAIL' "$OUT/flatpak-port.txt"; grep -q '^FAIL' "$OUT/flatpak-port.txt" && fail=1
    r=$(setpriv --reuid nvthief --regid nvthief --clear-groups python3 -I "$T/port-thief.py" "$port" 1)
    case "$r" in *"GOT 0.0.0.0"*) ok "control: with the app closed the thief gets it" ;; *) no "control: $r" ;; esac ;;

  crash)
    # As in key-window-test.sh. Crash files go to the folder the program is in: one the sandbox can write.
    D=/home/$W/.var/app/$APP/data; install -d -m 700 -o $W "$T/s" "/home/$W/.var" "/home/$W/.var/app" "/home/$W/.var/app/$APP" "$D"
    core=$(cat /proc/sys/kernel/core_pattern)
    case "$core" in "|"*|/*) echo "NOTE: no control here (core_pattern $core)" ;; *)
      x sh -c 'ulimit -c unlimited; flatpak run --cwd="$HOME/.var/app/$APP/data" --command=python3 $APP -I -c "import os; os.kill(os.getpid(), 11)"' >/dev/null 2>&1
      n=$(ls "$D" | grep core); [ -n "$n" ] && ok "control: a crash in the sandbox leaves a crash file ($n)" || no "control: no crash file, so this shows nothing"
      rm -f "$D"/core* ;; esac
    S=$T/s
    runuser -u $W -- env -i HOME=/home/$W PATH=/usr/bin:/bin LANG=C.UTF-8 XDG_RUNTIME_DIR="$RUN" T="$T" S="$S" NPUB="$NPUB" APP=$APP BIN=$BIN \
      xvfb-run -a -s "-screen 0 1280x900x24 -nolisten tcp" dbus-run-session -- sh -c 'ulimit -c unlimited
      flatpak run --cwd="$HOME/.var/app/$APP/data" --filesystem="$S" --env=NV_TEST_NPUB="$NPUB" --command=python3 $APP -I - $BIN "$S/secret" <"$T/key-window-crash.py"' >"$OUT/flatpak-crash.txt" 2>"$OUT/flatpak-crash.log"
    cat "$OUT/flatpak-crash.txt"; grep -q '^FAIL' "$OUT/flatpak-crash.txt" && fail=1
    grep -q '^READY' "$OUT/flatpak-crash.txt" && ok "the window crashed with a password typed" || no "the window never got that far: $(tail -5 "$OUT/flatpak-crash.log")"
    n=$(find "/home/$W" -name 'core*' -size +100k); [ -z "$n" ] && ok "it left no crash file" || no "it left $n"
    for i in $(seq 1 25); do [ -z "$(pgrep -u $W nv-signer)" ] && break; sleep 0.2; done # it ends as it reads the end of its input
    [ -z "$(pgrep -u $W nv-signer)" ] && ok "nv-signer ended with it" || no "nv-signer still runs"
    # havend goes on after a crash and keeps the port, as before: the next window must find its vault there.
    x sh -c 'timeout 12 flatpak run --command=python3 $APP -I - $BIN <"$T/key-window-watch.py"' >"$OUT/flatpak-again.txt" 2>"$OUT/flatpak-again.log"
    [ "$(grep '^PAGE' "$OUT/flatpak-again.txt" | tail -1)" = "PAGE vault" ] && ok "opened again after the crash, the window shows the vault" || no "opened again, it shows: $(grep '^PAGE' "$OUT/flatpak-again.txt" | tail -1)"
    [ -s "$S/secret" ] || no "no password and key to look for"
    journalctl --no-pager >"$T/journal" 2>/dev/null
    found=""; while read -r what value; do
      f=$(grep -rlaF -- "$value" "/home/$W" /tmp /var/tmp /var/log /var/crash /var/lib/systemd/coredump "$OUT" 2>/dev/null | grep -v "^$S/secret$"); [ -z "$f" ] || found="$found $what in $f"
    done <"$S/secret"
    [ -z "$found" ] && ok "neither the password nor the key is in any file or log" || no "found:$found"
    grep -rlaF ncryptsec1 "$D" >/dev/null && ok "control: the locked key is there, and this search finds it" || no "control: the search doesn't find the locked key" ;;

  backup)
    install -d -o $W "/home/$W/saved"
    x sh -c 'openbox >/dev/null 2>&1 & 
      flatpak run --env=NV_TEST_NPUB="$NPUB" --command=python3 $APP -I - $BIN <"$T/key-window-backup.py" >"$OUT/flatpak-backup.txt" 2>"$OUT/flatpak-backup.log" & P=$!
      for i in $(seq 1 120); do grep -q "^DIALOG\|^FAIL" "$OUT/flatpak-backup.txt" && break; sleep 0.5; done
      w=$(timeout 20 xdotool search --sync --onlyvisible --name "Save your locked key" | tail -1); sleep 1
      import -window root "$OUT/flatpak-save-dialog.png"
      xdotool windowfocus --sync "$w" key ctrl+a type --delay 20 "$HOME/saved/my-key.txt"; sleep 1
      import -window root "$OUT/flatpak-save-typed.png"
      xdotool key Return
      wait $P; import -window root "$OUT/flatpak-end.png"' 2>"$OUT/flatpak-desktop.log"
    cat "$OUT/flatpak-backup.txt"; grep -q '^PASS' "$OUT/flatpak-backup.txt" || { fail=1; tail -15 "$OUT/flatpak-backup.log" "$OUT/flatpak-desktop.log"; }
    f=/home/$W/saved/my-key.txt; ls -la "/home/$W/saved"
    [ -s "$f" ] && ok "the file is outside the sandbox, where the person chose" || no "no file at $f"
    pk=$(sed -n 's/^PUBKEY //p' "$OUT/flatpak-backup.txt")
    got=$(printf '{"op":"import","ncryptsec":"%s","password":"a password for tests"}\n' "$(cat "$f" 2>/dev/null)" \
      | "$(flatpak info -l $APP)/files/lib/nostr-vault/nv-signer" --state "$T/state" | sed -n 's/.*"pubkey":"\([0-9a-f]*\)".*/\1/p')
    [ -n "$pk" ] && [ "$got" = "$pk" ] && ok "it opens with its password, as the same account" || no "it opened as '$got', want '$pk'" ;;
  *) echo "unknown: $WHAT" >&2; exit 2 ;;
esac
echo "RESULT key-window flatpak $WHAT pass=$pass fail=$fail"; [ "$fail" = 0 ]
