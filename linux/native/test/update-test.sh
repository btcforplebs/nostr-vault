#!/bin/sh
# Updates from the last release whose vault opened its port itself (3.5.3), back to it, and on again: nothing is lost,
# the vault comes back, systemd holds the port, and another user who tries all the while never gets it. As root on a
# throwaway systemd machine (never a box in use: it installs, breaks and reinstalls the vault):
#   update-test.sh <3.5.3 package> <new package> <keytool>     .deb, .rpm or .pkg.tar.zst
set -u
HERE=$(cd "$(dirname "$0")" && pwd); OLD=${1:-}; NEW=${2:-}; KT=${3:-}
[ -s "$OLD" ] && [ -s "$NEW" ] && [ -x "$KT" ] || { echo "usage: $0 <old package> <new package> <keytool>" >&2; exit 2; }
for c in python3 curl ss setpriv unshare; do command -v $c >/dev/null || { echo "this test needs $c" >&2; exit 2; }; done
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: '$2', not '$3'"; fi; }
T=$(mktemp -d /var/tmp/nv-update.XXXXXX); chmod 755 "$T"; trap 'rm -rf "$T"' EXIT
ext=${NEW##*.}; [ "$ext" = zst ] && ext=pkg.tar.zst
cp "$OLD" "$T/old.$ext"; cp "$NEW" "$T/new.$ext"; install -m 644 "$HERE/port-thief.py" "$T/"; chmod 644 "$T"/*
export DEBIAN_FRONTEND=noninteractive
case "$ext" in # first: with what it needs. put: over whatever version is there
  deb) first() { apt-get install -y -q --no-install-recommends "$1"; }; put() { dpkg -i "$1"; }; gone() { apt-get remove -y -q nostr-vault; } ;;
  rpm) first() { dnf install -y -q --setopt=install_weak_deps=False "$1"; }; put() { rpm -U --define '_pkgverify_level none' --oldpackage --replacepkgs "$1"; }; gone() { dnf remove -y -q nostr-vault; } ;;
  pkg.tar.zst) first() { pacman -U --noconfirm "$1"; }; put() { pacman -U --noconfirm "$1"; }; gone() { pacman -R --noconfirm nostr-vault; } ;;
  *) echo "not a package this knows: $NEW" >&2; exit 2 ;;
esac
id nvthief >/dev/null 2>&1 || useradd -m nvthief
LOW=/proc/sys/net/ipv4/ip_unprivileged_port_start; low=$(cat $LOW)
answers() { curl -fsS -m 3 "http://$2:$1/" 2>/dev/null | grep -qi '<html'; }
up() { for i in $(seq 1 40); do answers "$1" 127.0.0.1 && return 0; sleep 1; done; return 1; }
kept() { sha256sum /etc/nostr-vault/vault.env /var/lib/nostr-vault/mesh/key/nsec | cut -c1-16 | tr '\n' ' '; stat -c '%U %a' /var/lib/nostr-vault /var/lib/nostr-vault/mesh/key/nsec | tr '\n' ' '; }
listeners() { ss -Hltne "sport = :$1" | grep -o 'uid:[0-9]*' || echo root; } # ss names every user but root
owner=$("$KT" gen | cut -d' ' -f2)
setup() { nostr-vault-setup --owner "$owner" --sd-ok "$@"; }
thief() { (exec setpriv --reuid nvthief --regid nvthief --clear-groups python3 -I "$T/port-thief.py" "$1" "$2") >"$T/thief" 2>&1 & THIEF=$!; sleep 1; }
caught() { wait "$THIEF"; r=$(cat "$T/thief"); case "$r" in "TRIES "*" GOT none") ok "$1: another user never got the port ($r)" ;; *) no "$1: another user: '$r'" ;; esac; }
update() { # update <port> <words>
  thief "$1" 14; put "$T/new.$ext" >"$T/log" 2>&1 || { no "$2: the package didn't install"; tail -5 "$T/log"; }
  caught "$2"; up "$1" && ok "$2: the vault is back" || { no "$2: the vault is down"; journalctl -u nostr-vault -u nostr-vault-port.socket --no-pager -n 6; }
  is "$2: systemd holds the port" "$(systemctl is-active nostr-vault-port.socket) $(listeners "$1")" "active root"
  is "$2: settings, mesh key and folders are the same" "$(kept)" "$was"
  is "$2: the port limit is back" "$(cat $LOW)" "$low"; }

gone >/dev/null 2>&1; rm -rf /etc/systemd/system/nostr-vault-port.socket.d
first "$T/old.$ext" >"$T/log" 2>&1 || { no "3.5.3 didn't install"; tail -5 "$T/log"; exit 1; }
setup --port 8080 >"$T/log" 2>&1 && ok "3.5.3 set up" || { no "3.5.3 setup"; cat "$T/log"; }
for i in $(seq 1 30); do [ -s /var/lib/nostr-vault/mesh/key/nsec ] && break; sleep 1; done
was=$(kept)
is "control: 3.5.3's vault holds its port itself" "$(listeners 8080)" "uid:$(id -u nvvault)"
update 8080 "3.5.3 to new"
is "a vault from before has its drive noted" "$(sed -n 's/^DIR=//p' /etc/nostr-vault/data-drive) $(sed -n 's/^STARTED=//p' /etc/nostr-vault/data-drive)" "/var/lib/nostr-vault 1"
put "$T/old.$ext" >"$T/log" 2>&1; up 8080; ok "back on 3.5.3 (vault $(systemctl is-active nostr-vault), socket '$(systemctl is-active nostr-vault-port.socket)')"
update 8080 "to new, back, and to new again"
update 8080 "the same version again"

# A port of its own: the first update moves the socket there.
put "$T/old.$ext" >"$T/log" 2>&1; systemctl stop nostr-vault nostr-vault-port.socket 2>/dev/null
setup --port 8090 >"$T/log" 2>&1 || { no "3.5.3 on 8090"; tail -3 "$T/log"; }
rm -rf /etc/systemd/system/nostr-vault-port.socket.d; was=$(kept)
update 8090 "on port 8090"

# A port someone else has: nothing changes, and the vault goes on.
(exec setpriv --reuid nvthief --regid nvthief --clear-groups python3 -I -m http.server --bind 127.0.0.1 9100) >/dev/null 2>&1 & P=$!
for i in $(seq 1 50); do listeners 9100 | grep -q uid && break; sleep 0.2; done; pid=$(systemctl show -p MainPID --value nostr-vault)
setup --port 9100 >"$T/log" 2>&1 && no "setup took a port in use" || ok "setup refuses a port in use: $(tail -1 "$T/log")"
is "and the vault ran on, untouched" "$(systemctl show -p MainPID --value nostr-vault) $(kept)" "$pid $was"
answers 8090 127.0.0.1 && ok "and answers" || no "and it doesn't answer"
kill "$P"; wait "$P" 2>/dev/null
# Taken just after setup looked: it has stopped the vault by then, and must put it back.
mkdir -p "$T/late"; printf '#!/bin/sh\n[ "$1 $2" = "start nostr-vault-port.socket" ] && [ ! -e %s/pid ] && { python3 -I -m http.server --bind 127.0.0.1 9200 >/dev/null 2>&1 & echo $! >%s/pid; sleep 2; }\nexec /usr/bin/systemctl "$@"\n' "$T" "$T" >"$T/late/systemctl"; chmod 755 "$T/late/systemctl"
PATH="$T/late:$PATH" nostr-vault-setup --owner "$owner" --sd-ok --port 9200 >"$T/log" 2>&1 && no "setup took a port just taken" || ok "a port taken at the last moment: $(tail -1 "$T/log")"
kill "$(cat "$T/pid")"
up 8090 && is "and the vault is back as it was" "$(kept) $(listeners 8090) $(ls -A /etc/nostr-vault | grep -c '^.vault.env')" "$was root 0" || no "and the vault is down"
setup --port 8091 >"$T/log" 2>&1 && up 8091 && ok "its own door's port is no obstacle" || { no "moving to 8091"; tail -3 "$T/log"; }
setup --port 8080 >"$T/log" 2>&1 && up 8080 && ok "and back to 8080" || { no "moving back to 8080"; tail -3 "$T/log"; }

# IPv6 addresses only for IPv6, set for the whole computer.
six=$(cat /proc/sys/net/ipv6/bindv6only 2>/dev/null || true)
if [ -n "$six" ]; then
  echo 1 >/proc/sys/net/ipv6/bindv6only
  systemctl stop nostr-vault nostr-vault-port.socket nostr-vault-port.service; systemctl start nostr-vault-port.socket nostr-vault; up 8080 && ok "net.ipv6.bindv6only=1: 127.0.0.1 answers" || no "net.ipv6.bindv6only=1: 127.0.0.1 doesn't answer"
  echo "$six" >/proc/sys/net/ipv6/bindv6only
else echo "NOTE: no IPv6 here"; fi

# Setup cut off halfway leaves no copy of its settings, and clears away what a killed one left.
mkdir -p "$T/cut"; printf '#!/bin/sh\nls -A /etc/nostr-vault | grep "^.vault.env" >%s/during && sleep 2\nexec /usr/bin/systemctl "$@"\n' "$T" >"$T/cut/systemctl"; chmod 755 "$T/cut/systemctl"
was=$(kept); chmod 600 /etc/nostr-vault/vault.env /etc/nostr-vault/data-drive
for sig in INT TERM HUP KILL; do
  rm -f "$T/during"
  PATH="$T/cut:$PATH" python3 -I -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv("/bin/sh", ["sh", *sys.argv[1:]])' "$(command -v nostr-vault-setup)" --owner "$owner" --sd-ok --port 8080 >/dev/null 2>&1 & P=$!
  for i in $(seq 1 50); do [ -s "$T/during" ] && break; sleep 0.1; done; kill -$sig $P; wait $P; rc=$?
  left=0; [ $sig = KILL ] && left=3 # the new settings, the old ones, and the old note of the vault's drive: nothing can tidy up after that one
  is "setup stopped by $sig: three copies then, $left after, same settings" "$(grep -c '^.vault.env' "$T/during") $([ $rc -gt 128 ] && echo stopped) $(ls -A /etc/nostr-vault | grep -c '^.vault.env') $(kept)" "3 stopped $left $was"
done
is "the copies of the old ones are as closed as they were" "$(find /etc/nostr-vault -name '.vault.env.*' -perm 600 -user root | wc -l)" 2
chmod 644 /etc/nostr-vault/vault.env /etc/nostr-vault/data-drive
setup --port 8080 >"$T/log" 2>&1 && up 8080 && is "and the next setup clears them" "$(ls -A /etc/nostr-vault | grep -c '^.vault.env')" 0 || { no "setup after being cut off"; tail -3 "$T/log"; }

# hold-port cut off halfway puts the limit back; and where the limit can't be set, the vault starts all the same.
H=/usr/lib/nostr-vault/hold-port
mkdir -p "$T/bin"; printf '#!/bin/sh\n[ "$1 $2" = "start nostr-vault-port.socket" ] && { cat %s >%s/during; sleep 3; }\nexec /usr/bin/systemctl "$@"\n' "$LOW" "$T" >"$T/bin/systemctl"; chmod 755 "$T/bin/systemctl"
for sig in INT TERM HUP; do
  systemctl stop nostr-vault nostr-vault-port.socket; rm -f "$T/during"
  # (setsid and python: a shell's background job ignores INT)
  PATH="$T/bin:$PATH" python3 -I -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv("/bin/sh", ["sh", sys.argv[1]])' $H >/dev/null 2>&1 & P=$!
  for i in $(seq 1 50); do [ -s "$T/during" ] && break; sleep 0.1; done; kill -$sig $P; wait $P; rc=$?
  is "hold-port stopped by $sig: the limit was up, and is back" "$(cat "$T/during") $([ $rc -gt 128 ] && echo stopped) $(cat $LOW)" "8081 stopped $low"
done
systemctl stop nostr-vault nostr-vault-port.socket
unshare -m sh -c "mount --bind $LOW $LOW && mount -o remount,ro,bind $LOW && ! (echo 9 >$LOW) 2>/dev/null && $H" >"$T/log" 2>&1; is "hold-port where the limit can't be set" "$? $(cat "$T/log")" "0 "
systemctl start nostr-vault; up 8080 && ok "and the vault starts" || no "the vault doesn't start"
is "the port limit at the end" "$(cat $LOW)" "$low"
echo "RESULT update $ext pass=$pass fail=$fail"; [ "$fail" = 0 ]
