#!/bin/sh
# The account key in the real window (nv_bridge.py), with the package installed and the vault set up. As root on a
# throwaway systemd machine:  key-window-test.sh <probe|stopped|crash> <out dir>
#   probe    key-window-probe.py: who can ask, and what each request does
#   stopped  a vault stopped on purpose stays stopped with the window open, and comes back to it when started
#   crash    the window crashes with a password typed: neither it nor a key is left anywhere
set -u
HERE=$(cd "$(dirname "$0")" && pwd); WHAT=${1:-}; OUT=${2:-}
[ -n "$OUT" ] || { echo "usage: $0 <probe|stopped|crash> <out dir>" >&2; exit 2; }
BIN=/usr/bin/nostr-vault-desktop WEB=/usr/share/nostr-vault/web W=nvkw-$WHAT
id $W >/dev/null 2>&1 || useradd -m $W
rm -rf "/home/$W/.local" "/home/$W/.cache" "/home/$W/.config" # the throwaway user's own, from an earlier run
mkdir -p "$OUT"; chmod 777 "$OUT"
T=$(mktemp -d); trap 'rm -rf "$T"; [ "$WHAT" != probe ] || rm -f "$WEB/nv-probe-sw.js"' EXIT; chmod 755 "$T"
cp "$HERE"/key-window-*.py "$T/"; chmod 644 "$T"/*
RUN=$T/run; install -d -m 700 -o $W "$RUN"
as() { runuser -u $W -- env -i HOME=/home/$W PATH=/usr/bin:/bin LANG=C.UTF-8 XDG_RUNTIME_DIR="$RUN" NV_STILLS="$OUT" "$@"; }
# A session bus that can start nothing: no keyring, so the password is typed (key-test.sh has the keyrings).
echo '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd"><busconfig><type>session</type><listen>unix:tmpdir=/tmp</listen><policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>' >"$T/bus.conf"
x() { as xvfb-run -a -s "-screen 0 1280x900x24 -nolisten tcp" dbus-run-session --config-file="$T/bus.conf" -- "$@"; }
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }
end() { echo "RESULT key-window $WHAT pass=$pass fail=$fail"; [ "$fail" = 0 ]; exit; }

case "$WHAT" in
  probe)
    echo 'self.addEventListener("message", e => { let sent = false
      try { self.dispatchEvent(new CustomEvent("nv-signer-ask", { detail: JSON.stringify({ v: 1, id: "5e5e".repeat(8), op: "hello" }) })); sent = true } catch {}
      e.source.postMessage({ probe: { handler: String(self.webkit?.messageHandlers?.nvSigner), sent } }) })' >"$WEB/nv-probe-sw.js"
    chmod 644 "$WEB/nv-probe-sw.js"
    x env NV_PROBE_SW=nv-probe-sw.js python3 -I "$T/key-window-probe.py" $BIN >"$OUT/probe.txt" 2>"$OUT/probe.log"; rc=$?
    cat "$OUT/probe.txt"; [ $rc = 0 ] || tail -25 "$OUT/probe.log"
    exit $rc ;;

  stopped)
    # The installed window, open on the vault. Then the vault is stopped, as someone who wants it off would.
    port=$(sed -n 's/^NV_PORT=//p' /etc/nostr-vault/vault.env); port=${port:-8080}
    log="/home/$W/.cache/nostr-vault-desktop/window.log"
    x python3 -I "$T/key-window-watch.py" $BIN >"$OUT/stopped.txt" 2>"$OUT/stopped.log" & P=$!
    shows() { for i in $(seq 1 "$2"); do [ "$(tail -1 "$OUT/stopped.txt")" = "$1" ] && return 0; sleep 1; done; return 1; }
    shows "PAGE vault" 60 && ok "the window shows the vault" || no "the window shows '$(tail -1 "$OUT/stopped.txt")'"
    systemctl stop nostr-vault.service 2>/dev/null
    sleep 12; s=$(systemctl is-active nostr-vault.service)
    [ "$s" = inactive ] && ok "stopped with the page open: still $s after 12 s" || no "stopped with the page open, and now it is $s"
    echo close-and-open >"$RUN/do"; chown $W "$RUN/do"
    shows "PAGE waiting" 30 && ok "opened again: the window waits" || no "opened again, the window shows '$(tail -1 "$OUT/stopped.txt")'"
    sleep 20; s=$(systemctl is-active nostr-vault.service)
    [ "$s" = inactive ] && ok "20 s on the waiting page, which looks every 5 s: still $s" || no "the waiting page started it: $s"
    n=$(ss -Hltn "sport = :$port" | awk '{print $2}'); [ "$n" -le 40 ] && ok "and the window left no pile of connections ($n waiting, all from the open page)" || no "$n connections wait at the port"
    systemctl start nostr-vault.service
    shows "PAGE vault" 40 && ok "started again: the window goes back to it by itself" || no "started again, the window shows '$(tail -1 "$OUT/stopped.txt")'"
    echo quit >"$RUN/do"; wait "$P"; [ "$fail" = 0 ] || tail -20 "$OUT/stopped.log" ;;

  crash)
    # A key made and a password typed, then the window dies as a crash does. The limits are off, as for a developer who
    # collects crash files: the control shows that a crash here does leave one.
    ls -l /proc/self/exe >/dev/null; core=$(cat /proc/sys/kernel/core_pattern)
    case "$core" in "|"*) echo "NOTE: crashes go to a program here: $core" ;; esac
    install -d -m 700 -o $W "$RUN/crash"
    as sh -c 'ulimit -c unlimited; cd "$XDG_RUNTIME_DIR/crash"; python3 -I -c "import os; os.kill(os.getpid(), 11)"; ls -A' >"$OUT/crash-control.txt" 2>/dev/null
    case "$core" in "|"*|/*) echo "NOTE: no control here (core_pattern $core)" ;;
      *) [ -s "$OUT/crash-control.txt" ] && ok "control: a crash here leaves a crash file ($(tr '\n' ' ' <"$OUT/crash-control.txt"))" || no "control: no crash file, so this shows nothing" ;; esac
    rm -rf "$RUN/crash"; install -d -m 700 -o $W "$RUN/crash"
    x sh -c 'ulimit -c unlimited; cd "$XDG_RUNTIME_DIR/crash"; exec python3 -I "$@"' sh "$T/key-window-crash.py" $BIN "$RUN/secret" >"$OUT/crash.txt" 2>"$OUT/crash.log"
    cat "$OUT/crash.txt"; grep -q '^FAIL' "$OUT/crash.txt" && fail=1
    grep -q '^READY' "$OUT/crash.txt" && ok "the window crashed with a password typed" || no "the window never got that far: $(tail -5 "$OUT/crash.log")"
    [ -z "$(ls -A "$RUN/crash")" ] && ok "it left no crash file" || no "it left $(ls "$RUN/crash")"
    for i in $(seq 1 25); do [ -z "$(pgrep -u $W nv-signer)" ] && break; sleep 0.2; done # it ends as it reads the end of its input
    [ -z "$(pgrep -u $W nv-signer)" ] && ok "nv-signer ended with it" || no "nv-signer still runs"
    [ -s "$RUN/secret" ] || no "no password and key to look for"
    # Everything that user wrote anywhere, and every log: the page's storage, window.log, the caches, the journal.
    journalctl --no-pager >"$T/journal" 2>/dev/null
    found=""; while read -r what value; do
      f=$(grep -rlaF -- "$value" "/home/$W" /tmp /var/log /var/crash /var/lib/systemd/coredump "$OUT" "$T/journal" 2>/dev/null | grep -v "^$RUN/secret$"); [ -z "$f" ] || found="$found $what in $f"
    done <"$RUN/secret"
    [ -z "$found" ] && ok "neither the password nor the key is in any file or log" || no "found:$found"
    grep -rlaF ncryptsec1 "/home/$W/.local/share/nostr-vault-desktop/keys" >/dev/null && ok "control: the locked key is there, and this search finds it" || no "control: the search doesn't find the locked key" ;;
  *) echo "unknown: $WHAT" >&2; exit 2 ;;
esac
end
