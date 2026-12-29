#!/bin/sh
# A vault on a drive of its own: started without the drive it stays stopped, says which drive, makes no folder, and
# starts by itself once the drive is back. As root on a throwaway systemd machine with the package installed and the
# vault set up (install-test.sh runs it; never a box in use). The drive is a memory disk at /mnt/nv-drive, kept mounted
# elsewhere too, so "unplugged" and "back" is the same one. Ends with a vault in the usual folder again.
#   drive-test.sh                        starts, stops and setup, without the drive
#   drive-test.sh <old .deb> <new .deb>  an older version's vault on a drive, updated with the drive away
set -u
OLD=${1:-}; NEW=${2:-}; M=/mnt/nv-drive K=/run/nv-drive-kept E=/etc/nostr-vault; pass=0 fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: '$2', not '$3'"; fi; }
port() { sed -n 's/^NV_PORT=//p' $E/vault.env; }
up() { for i in $(seq 1 40); do curl -fsS -m 3 "http://127.0.0.1:$(port)/" 2>/dev/null | grep -qi '<html' && return 0; sleep 1; done; return 1; }
plug() { mount --bind $K "$M"; }
stop() { systemctl stop "$@" 2>/dev/null; } # (it notes each time that the port stays held)
unplug() { umount "$M"; }
key() { sha256sum "$M/nostr-vault/mesh/key/nsec" 2>/dev/null | cut -c1-16; }
away() { # away <words>: the vault was started without its drive
  sleep 3; is "$1: the vault stays stopped" "$(pgrep -x havend; pgrep -x nv-mesh)" ""
  case "$(cat /run/nostr-vault-drive-missing 2>/dev/null)" in *"$M"*) ok "$1: $(cat /run/nostr-vault-drive-missing)" ;; *) no "$1: no word about the drive" ;; esac
  is "$1: nothing was made in the drive's place" "$(ls -A $M)" ""; }
back() { plug; if up; then ok "$1: the drive is back, and the vault started by itself"; else no "$1: still down"; systemctl status --no-pager nostr-vault nostr-vault-drive nostr-vault-prepare | tail -40; fi
  is "$1: the same vault, on the same port, mesh too, and no word left" "$(key) $(port) $(systemctl is-active nostr-vault-mesh) $(ls /run/nostr-vault-drive-missing 2>/dev/null)" "$was active "; }

mkdir -p $M $K; mount -t tmpfs nv-drive $K; plug
nostr-vault-setup --data $M/nostr-vault --new-ok --sd-ok >/tmp/nv-drive.log 2>&1 && ok "setup on a drive" || { no "setup on a drive"; cat /tmp/nv-drive.log; }
for i in $(seq 1 30); do [ -s $M/nostr-vault/mesh/key/nsec ] && break; sleep 1; done; was="$(key) $(port)"

if [ -z "$NEW" ]; then
stop nostr-vault nostr-vault-prepare; unplug
systemctl start nostr-vault 2>/dev/null; away "as at boot"; back "as at boot"
stop nostr-vault; unplug; systemctl start nostr-vault 2>/dev/null; sleep 20; away "stopped, then started"; back "stopped, then started"

stop nostr-vault nostr-vault-prepare; unplug; systemctl start nostr-vault 2>/dev/null; sleep 2; stop nostr-vault
sleep 1; is "stopped on purpose while waiting: the wait ends" "$(systemctl is-active nostr-vault-drive)" inactive
plug; sleep 7; is "and it stays stopped with the drive back" "$(systemctl is-active nostr-vault)" inactive; systemctl start nostr-vault; up && ok "until started" || no "doesn't start"

stop nostr-vault nostr-vault-prepare; unplug
nostr-vault-setup --port 8095 >/tmp/nv-drive.log 2>&1 && no "setup went on without the drive" || ok "setup: $(tail -1 /tmp/nv-drive.log)"
systemctl restart nostr-vault 2>/dev/null; systemctl restart nostr-vault 2>/dev/null; away "restarted twice"; back "restarted twice"
else
  dpkg -i "$OLD" >/dev/null 2>&1; rm -f $E/data-drive; up; stop nostr-vault nostr-vault-prepare; unplug
  dpkg -i "$NEW" >/tmp/nv-drive.log 2>&1 && ok "updated with the drive away" || { no "update"; tail -5 /tmp/nv-drive.log; }
  away "updated with the drive away"; back "updated with the drive away"
  dpkg -i "$OLD" >/dev/null 2>&1; rm -f $E/data-drive; up; dpkg -i "$NEW" >/dev/null 2>&1; up; is "updated with the drive there: known from then" "$(sed -n 's/^MOUNT=//p' $E/data-drive)" $M
  stop nostr-vault nostr-vault-prepare; unplug; systemctl start nostr-vault 2>/dev/null; away "and at the next start"; back "and at the next start"
fi
nostr-vault-setup --data /var/lib/nostr-vault --new-ok --sd-ok >/tmp/nv-drive.log 2>&1 && up && ok "back in the usual folder" || { no "back in the usual folder"; cat /tmp/nv-drive.log; }
unplug; umount $K; rmdir $M $K
echo "RESULT drive pass=$pass fail=$fail"; [ "$fail" = 0 ]
