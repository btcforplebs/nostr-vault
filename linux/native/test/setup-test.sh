#!/bin/sh
# nostr-vault-setup's folders and ports, and prepare's drive check, with no systemd: a stand-in systemctl, a stand-in
# `df` for the drives. As root in a throwaway container (it makes users, mounts and /etc/nostr-vault):
#   docker run --rm --cap-add SYS_ADMIN -v <linux>/native:/src:ro debian:trixie-slim sh /src/test/setup-test.sh
# Without SYS_ADMIN the checks that need a real mount are left out, and it says so. The window's side needs python3.
set -u
N=$(cd "$(dirname "$0")/.." && pwd)
[ -z "$(cat /etc/nostr-vault/vault.env 2>/dev/null)" ] || { echo "a vault is set up here; not touching it" >&2; exit 2; }
S=$N/bin/nostr-vault-setup NPUB=npub1$(printf 'q%.0s' $(seq 58)) B=/tmp/nvst-bin T=/tmp/nvst; pass=0 fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: '$2', not '$3'"; fi; }
says() { case "$2" in *"$3"*) ok "$1: $2" ;; *) no "$1: '$2' doesn't say '$3'" ;; esac; }
mkdir -p $B $T /usr/lib/nostr-vault
for u in nvvault nvmesh; do id $u >/dev/null 2>&1 || useradd --system --user-group --no-create-home --home-dir /nonexistent $u; done
install -m 755 "$N/lib/drive" "$N/lib/prepare" /usr/lib/nostr-vault/
cp /etc/fstab $T/fstab 2>/dev/null || :
# Stand-ins: no systemd here, so nothing is running and every start works.
printf '#!/bin/sh\ncase "$*" in *is-active*) [ -e %s/active ] ;; esac\n' $T >$B/systemctl
printf '#!/bin/sh\nprintf 200\n' >$B/curl; printf '#!/bin/sh\n[ ! -e %s/taken ]\n' $T >/usr/lib/nostr-vault/hold-port
chmod 755 $B/* /usr/lib/nostr-vault/hold-port
PATH=$B:$PATH; export PATH
drives() { printf '#!/bin/sh\ncase "$*" in "-P -k") cat <<X\nFilesystem 1024-blocks Used Available Capacity Mounted on\n%s\nX\n;; "-P -k "*) printf "h\\n/dev/root0 9 9 %s 1%% /\\n" ;; *) exec /usr/bin/df "$@" ;; esac\n' "$1" "${2:-100000}" >$B/df; chmod 755 $B/df; } # drives <df's lines> [free where /var/lib is]
clean() { rm -rf /etc/nostr-vault /etc/systemd/system/nostr-vault*.d; }
try() { clean; sh "$S" --owner $NPUB "$@" 2>&1 | tail -1; }
env() { sed -n "s/^$1=//p" /etc/nostr-vault/vault.env 2>/dev/null; }
ports() { echo "$(env NV_PORT) $(env NV_MESH_DOOR_PORT) $(env HAVEN_MESH_PLAIN_PORT) $(env NV_ENGINE_PORT)"; }

echo "== folders"
rm -f $B/df
useradd -m alice 2>/dev/null; chmod 755 /home/alice
says "a new folder in /home" "$(try --data /home/nostr-vault)" "ok: the vault is running"
clean; says "and setup says what it is" "$(sh "$S" --owner $NPUB --data /home/nostr-vault 2>&1 | head -1)" "a new folder on the drive at /home, not anyone's home"
says "a person's home" "$(try --data /home/alice)" "alice's home folder"
says "a folder in a person's home, open to all" "$(try --data /home/alice/nostr-vault)" "alice's home folder"
useradd -M -d /home/nostr-vault someone; says "a user who has that home" "$(try --data /home/nostr-vault)" "someone's home folder"; userdel someone
useradd -M -d /srv/people/bob bob; says "a home outside /home" "$(try --data /srv/people/bob/v)" "bob's home folder"; userdel bob
says "a name with a space" "$(try --data "/mnt/My Passport/nostr-vault")" "data in /mnt/My Passport/nostr-vault"
is "and the services' lists have it" "$(sed -n 's/^ReadWritePaths=//p' /etc/systemd/system/nostr-vault.service.d/data-dir.conf)" '"/mnt/My Passport/nostr-vault"'
for d in "/mnt/x /v" "/mnt/ x/v" "/mnt/a;b/v" "/mnt/a
b/v" "relative/v" /etc/nv /usr/nv /run/nv "/mnt/../etc/nv" /data; do r=$(try --data "$d"); case "$r" in ok:*) no "'$d' was taken" ;; *) ok "'$(printf %s "$d" | tr '\n' '~')': $r" ;; esac; done
for m in /media/alice /run/media/alice; do
  mkdir -p "$m/SSD"; chmod 750 $m; says "a USB drive in $m" "$(try --data $m/SSD/nostr-vault)" "only opens for the person who is logged in"
  chmod 755 $m; says "and in one that is open to all" "$(try --data $m/SSD/nostr-vault)" "ok: the vault is running"; done
mkdir -p /opt/shut/in; chmod 700 /opt/shut; says "a closed folder" "$(try --data /opt/shut/in/v)" "can't get into /opt/shut."
mkdir -p /srv/full; touch /srv/full/f; says "a folder with files" "$(try --data /srv/full)" "already has other files"
mkdir -p /srv/empty; chmod 700 /srv/empty; says "an empty folder of root's" "$(try --data /srv/empty)" "ok: the vault is running"
is "no try is left behind" "$(find / -xdev -name '.nostr-vault-try*' 2>/dev/null | wc -l | tr -d ' ')" 0

echo "== the list: the same for --suggest, the window and setup"
lists() { # lists <words> <what --suggest should say>
  clean; g=$(sh "$S" --suggest 2>/dev/null); is "$1: --suggest" "$g" "$2"; says "$1: setup takes it" "$(try --data "$g")" "ok: the vault"
  clean; all=$(sh "$S" --places | cut -f3 | tr '\n' '|'); u=$(setpriv --reuid alice --regid alice --clear-groups sh "$S" --places | cut -f3 | tr '\n' '|'); is "$1: a person's window gets root's list" "$u" "$all"
  sh "$S" --places | cut -f3 | while read -r p; do case "$(try --data "$p")" in ok:*) ;; *) echo "$p" ;; esac; done >$T/bad; is "$1: setup takes all of $all" "$(cat $T/bad)" ""; clean; }
drives "/dev/n1p3 5 1 400000 20% /
/dev/n1p3 5 1 400000 20% /home
/dev/n1p2 1 1 900 10% /boot" 400000; sed -i 's/root0/n1p3/' $B/df
lists "Fedora (/ and /home on one drive)" /var/lib/nostr-vault
drives "/dev/sda1 5 1 100000 20% /
/dev/sdb1 5 1 400000 20% /home"; lists "/home on its own drive" /home/nostr-vault
useradd -M -d /home/nostr-vault someone; lists "/home on its own drive, and a user called that" /var/lib/nostr-vault; userdel someone
chmod 750 /media/alice; mkdir -p "/mnt/My Disk"
drives "/dev/sda1 5 1 100000 20% /
/dev/sdb1 5 1 900000 20% /media/alice/SSD
/dev/sdd1 5 1 800000 20% /usr
/dev/sdc1 5 1 700000 20% /mnt/My Disk
/dev/mmcblk0p1 5 1 990000 20% /srv"; lists_sd=$(sh "$S" --places | head -1); is "an SD card is marked" "$lists_sd" "$(printf '990000\tsd\t/srv/nostr-vault')"
is "and not suggested; a space is fine; a closed USB drive and /usr aren't there" "$(sh "$S" --suggest) $(sh "$S" --places | wc -l | tr -d ' ')" "/mnt/My Disk/nostr-vault 3"
if command -v python3 >/dev/null; then
  is "the window's list (nv_drives.py)" "$(python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import nv_drives as n; print([(d["path"], d["free"] // 1024, d["sd"]) for d in n.drive_choices(sys.argv[2])])' "$N/desktop" "$S")" \
    "[('/srv/nostr-vault', 990000, True), ('/mnt/My Disk/nostr-vault', 700000, False), ('/var/lib/nostr-vault', 100000, False)]"
else echo "NOTE: no python3, so the window's list isn't checked"; fi
rm -f $B/df

echo "== ports"
# Listening sockets, with nothing but perl (every Debian has it).
hold() { perl -MIO::Socket::INET -e '@s = map { IO::Socket::INET->new(Listen => 1, LocalAddr => "127.0.0.1", LocalPort => $_) or die } @ARGV; open F, ">/tmp/nvst/held"; close F; sleep 600' "$@" & H=$!; while [ ! -e $T/held ]; do kill -0 $H || exit 1; sleep 0.1; done; rm $T/held; }
let_go() { kill $H; wait $H 2>/dev/null; }
try >/dev/null; is "a new vault, no --port" "$(ports)" "23355 23356 23356 "
hold 8080 8081; try >/dev/null; is "8080 is someone's: no matter" "$(ports)" "23355 23356 23356 "; let_go
hold 23355; try >/dev/null; is "its first port is taken" "$(ports)" "23357 23358 23358 "; let_go
hold 23356; try >/dev/null; is "the one after it is taken" "$(ports)" "23357 23358 23358 "; let_go
hold 3355; try >/dev/null; is "3355 is taken" "$(ports)" "23355 23356 23356 3356"
sh "$S" >/dev/null 2>&1; let_go; is "and it stays there" "$(ports)" "23355 23356 23356 3356"
hold 9001; try --port 9000 >/dev/null; is "--port 9000, and 9001 is taken" "$(ports)" "9000 9002 9002 "; let_go
sh "$S" >/dev/null 2>&1; is "set up again: the same ports" "$(ports)" "9000 9002 9002 "
hold 9000; says "--port that is taken" "$(try --port 9000)" "port 9000 is already used by another program"; is "and nothing was written" "$(ports)" "   "; let_go
for p in 80 70000 x 3355 99999999999999999999 "-1" "90 00"; do case "$(try --port "$p")" in *"--port must be"*|*"engine's"*) ok "--port '$p' is refused" ;; *) no "--port '$p'" ;; esac; done
try --port 3353 >/dev/null; is "next to the engine's" "$(ports)" "3353 3354 3354 "
touch $T/taken; r=$(try); rm $T/taken; says "a port taken at the last moment" "$r" "couldn't take port 23355"; is "and the next try is new again" "$(ports)" "   "
old() { clean; mkdir -p /etc/nostr-vault; printf 'NV_OWNER=%s\nNV_DATA_DIR=/var/lib/nostr-vault\n%s' $NPUB "$1" >/etc/nostr-vault/vault.env; }
old "NV_PORT=8080
NV_MESH_DOOR_PORT=8081
HAVEN_MESH_PLAIN_PORT=8081
NV_MINE=1
"; sh "$S" >/dev/null 2>&1; is "a vault from before keeps 8080" "$(ports)$(env NV_MINE)" "8080 8081 8081 1"
old ""; sh "$S" >/dev/null 2>&1; is "also when its settings name no port" "$(ports)" "8080 8081 8081 "
for p in 8080 8081 3355; do old "NV_PORT=8080
"; was=$(cat /etc/nostr-vault/vault.env); hold $p; r=$(sh "$S" 2>&1 | tail -1); let_go; says "its port $p is someone else's now" "$r" "port $p"; is "and its settings are untouched" "$(cat /etc/nostr-vault/vault.env)" "$was"; done
old "NV_PORT=8080
"; touch $T/active; hold 8080 8081 3355; sh "$S" >/dev/null 2>&1; is "running: its own ports are no obstacle" "$(ports)" "8080 8081 8081 "
sh "$S" --port 8081 >/dev/null 2>&1; let_go; rm $T/active; is "moved onto its own door's port" "$(ports)" "8081 8082 8082 "

echo "== words, and a setup that fails"
r=$(sh "$S" --help); says "--help" "$r" "--stays"; case "$r" in *"set -eu"*) no "--help shows the script" ;; *) ok "--help shows no script" ;; esac
for o in --data --port --owner; do says "$o with nothing after it" "$(sh "$S" $o 2>&1)" "$o needs a value after it"; done
clean; printf '#!/bin/sh\necho "2: docker0    inet 172.17.0.1/16 scope global docker0"\necho "3: eth0    inet 192.168.1.20/24 brd 192.168.1.255 scope global eth0"\n' >$B/ip; chmod 755 $B/ip
says "it says the address" "$(sh "$S" --owner $NPUB | head -1)" "http://192.168.1.20:23355/"; printf '#!/bin/sh\n' >$B/ip; clean; says "or how it looks" "$(sh "$S" --owner $NPUB | head -1)" "http://<this machine>:23355/"; rm $B/ip
for d in /usrdata/v /library/v /binder/v /developer/v; do says "$d is no system folder" "$(try --data $d)" "ok: the vault"; done
for d in /usr/v /lib64/v /bin/v /tmp/v /run/v; do says "$d is one" "$(try --data $d)" "is a system folder"; done
# The vault never answers: curl gets nothing, sleep doesn't wait, the services say what they were asked.
mv $B/curl $T/curl; mv $B/systemctl $T/systemctl; printf '#!/bin/sh\nprintf 000\n' >$B/curl; printf '#!/bin/sh\n' >$B/sleep; printf '#!/bin/sh\n' >$B/journalctl
printf '#!/bin/sh\necho "$*" >>%s/asked\ncase "$*" in *is-active*) exit 3 ;; "show -P NRestarts"*) echo "${RESTARTS:-9}" ;; esac\n' $T >$B/systemctl; chmod 755 $B/*
left() { ls -A /etc/nostr-vault; ls /etc/systemd/system/nostr-vault*.d 2>/dev/null | grep conf; }
rm -f $T/asked; says "a first setup that fails" "$(try --data /srv/first/v)" "Nothing is set up yet, so you can try again, also with another place or port."
is "leaves no settings" "$(left)" ""
is "and nothing running, now or at boot" "$(grep -c -e '^stop nostr-vault-mesh.service nostr-vault.service nostr-vault-drive.service' -e '^disable nostr-vault.service' -e '^disable --now nostr-vault-port.socket' $T/asked)" 3
mkdir -p /srv/first/v/mesh; mv $B/curl $T/no; cp $T/curl $B/curl; says "the next try takes another place" "$(sh "$S" --owner $NPUB --data /srv/second/v 2>&1 | tail -1)" "data in /srv/second/v"
was=$(cat /etc/nostr-vault/vault.env /etc/nostr-vault/data-drive /etc/systemd/system/nostr-vault.service.d/data-dir.conf); mv $T/no $B/curl
says "a change that fails" "$(sh "$S" --data /srv/third/v --port 9100 2>&1 | tail -1)" "Your settings are back as they were."
is "puts everything back" "$(cat /etc/nostr-vault/vault.env /etc/nostr-vault/data-drive /etc/systemd/system/nostr-vault.service.d/data-dir.conf)" "$was"; is "and keeps no copies" "$(left | grep -c '^\.')" 0
rm $T/asked; sh "$S" >/dev/null 2>&1; is "the same settings again: a slow vault is left to start" "$(grep -c '^stop' $T/asked)" 0
# From before this version: vault.env names a folder that never held a vault, only the mesh/ that prepare made.
cp $T/curl $B/curl; old "NV_PORT=8080
"; sed -i 's|^NV_DATA_DIR=.*|NV_DATA_DIR=/srv/first/v|' /etc/nostr-vault/vault.env; says "after an older version's failed setup" "$(sh "$S" --data /srv/second/v 2>&1 | tail -1)" "data in /srv/second/v"
mkdir -p /srv/second/v/box; says "a real vault still isn't left by mistake" "$(sh "$S" --data /srv/third/v 2>&1 | tail -1)" "Add --new-ok"
printf '#!/bin/sh\nprintf 000\n' >$B/curl; drives "/dev/sda1 5 1 10 99% /"; printf '#!/bin/sh\nprintf "h\\n/dev/root0 9 9 10 99%%%% /\\n"\n' >$B/df
says "a full drive" "$(try --data /srv/third/v)" "the drive with /srv/third/v is full"; rm $B/df
printf '#!/bin/sh\necho "prepare: /srv/third/v is a symlink; give the real path"\n' >$B/journalctl; says "what prepare said" "$(try --data /srv/third/v)" "didn't start: /srv/third/v is a symlink"
(sleep 1; sh "$S" --owner $NPUB --data /srv/third/v >/dev/null 2>&1) & rm $B/sleep $B/journalctl; wait; is "stopped with everything back" "$(left)" ""
clean; RESTARTS=0 sh "$S" --owner $NPUB --data /srv/third/v >/dev/null 2>&1 & w=$!; for i in $(seq 1 50); do [ -e /etc/nostr-vault/vault.env ] && break; sleep 0.1; done; sleep 1; kill $w; wait $w; is "ended half way" "$? $(left)" "143 "
mv $T/curl $B/curl; mv $T/systemctl $B/systemctl; rm -f $T/asked
mkdir -p /var/lib/nostr-vault/box; try >/dev/null; r=$(sh "$S" --stays); says "what stays" "$r" "photos): /var/lib/nostr-vault"; case "$r" in *" and /mnt"*) no "a place it isn't in" ;; *) ok "and no other place" ;; esac
printf '{"vaultDir":"/mnt/ssd/vault"}' >/var/lib/nostr-vault/box/state.json; says "a moved vault: what stays" "$(sh "$S" --stays)" "/var/lib/nostr-vault and /mnt/ssd/vault"; is "a moved vault: --show" "$(sh "$S" --show | tail -1)" "MOVED_TO=/mnt/ssd/vault"
r=$(sh "$N/debian/postrm" purge); says "purge" "$r" "left in /var/lib/nostr-vault"; is "purge deletes no vault" "$(ls /var/lib/nostr-vault/box)" state.json; rm -rf /var/lib/nostr-vault

echo "== a drive that isn't connected"
D=/usr/lib/nostr-vault/drive
start() { sh $D check 2>&1 && NV_DATA_DIR=$(env NV_DATA_DIR) sh $N/lib/prepare 2>&1 && sh $D note; } # as nostr-vault-prepare.service
clean; rm -rf /var/lib/nostr-vault; try >/dev/null; is "a fresh vault on the system drive starts" "$(start; echo $?)" 0
rm -rf /var/lib/nostr-vault; is "and still does when its folder was emptied" "$(start; echo $?)" 0
for l in "# /var was on /dev/sda5 during installation" "#UUID=1 /var/lib ext4 defaults 0 2" "UUID=1 /var/lib/nostr-vault-old ext4 noauto 0 0"; do
  try >/dev/null; rm -rf /var/lib/nostr-vault; printf '%s\n' "$l" >/etc/fstab; is "fstab: $l" "$(start; echo $?)" 0; done
cat $T/fstab >/etc/fstab 2>/dev/null || : >/etc/fstab
# Moved with Storage > Move vault: box/state.json says where. The place may even be one the vault's user could make.
mkdir -p /var/lib/nostr-vault/box /mnt/moved; chown nvvault: /mnt/moved; J=/var/lib/nostr-vault/box/state.json
printf '{"vaultDir":"/mnt/moved/vault"}' >$J; r=$(start); says "a moved vault, its drive away" "$r" "the one with the folder /mnt/moved/vault"
is "that is all it says, and nothing is made" "$(echo "$r" | wc -l | tr -d ' ') $(ls -A /mnt/moved)" "1 "
says "setup says it too" "$(sh "$S" 2>&1 | tail -1)" "/mnt/moved/vault"
mkdir "/mnt/moved/vault"; is "its drive back" "$(start; echo $?)" 0
for j in '{"vaultDir":""}' '{}' 'x' '{"vaultDir":"gone"}' '{"vaultDir":"/mnt/a\u0026b/vault"}' ''; do printf '%s' "$j" >$J; is "box/state.json '$j' stops nothing" "$(start; echo $?)" 0; done
rm $J; ln -s /etc/shadow $J; is "nor does a link there" "$(start; echo $?)" 0; rm $J; mkfifo $J; is "nor a pipe" "$(timeout 20 sh $D check; echo $?)" 0; rm $J
mkdir -p /mnt/ssd /mnt/far
if mount -t tmpfs nvst /mnt/ssd 2>/dev/null; then
  V=/mnt/ssd/nostr-vault; try --data $V >/dev/null; is "a new vault on a drive starts" "$(start; echo $?)" 0
  umount /mnt/ssd; says "started without the drive" "$(start | head -1)" "isn't connected: the one at /mnt/ssd"; is "no new folder" "$(ls -A /mnt/ssd)" ""
  says "the window's sentence" "$(cat /run/nostr-vault-drive-missing)" "starts by itself once the drive is back"
  says "setup without the drive" "$(sh "$S" 2>&1 | tail -1)" "isn't connected"; says "nor another vault by mistake" "$(sh "$S" --data /srv/other 2>&1 | tail -1)" "isn't connected"
  says "unless asked for" "$(sh "$S" --data /srv/other --new-ok 2>&1 | tail -1)" "ok: the vault"
  mount -t tmpfs nvst /mnt/ssd; try --data $V >/dev/null; start >/dev/null; umount /mnt/ssd; mount -t tmpfs nvst2 /mnt/ssd
  says "another drive in its place" "$(start | head -1)" "Is another drive connected there?"; is "no new folder there either" "$(ls -A /mnt/ssd)" ""
  mkdir -p $V/mesh; chown nvvault: $V; chown nvmesh: $V/mesh; is "the right one back" "$(start; echo $?; ls /run/nostr-vault-drive-missing 2>/dev/null)" 0
  # A vault from before this version: no note yet.
  rm /etc/nostr-vault/data-drive; is "an older vault, drive there: starts" "$(start; echo $?)" 0; is "and its drive is known from then" "$(sed -n 's/^MOUNT=//p' /etc/nostr-vault/data-drive)" /mnt/ssd
  rm /etc/nostr-vault/data-drive; umount /mnt/ssd; says "an older vault, updated while its drive was away" "$(start | head -1)" "there is no vault in $V"; is "no new folder then" "$(ls -A /mnt/ssd)" ""
  printf 'UUID=1 /mnt/ssd ext4 nofail 0 0\n' >/etc/fstab; says "and with the drive in fstab" "$(start | head -1)" "the one at /mnt/ssd"; cat $T/fstab >/etc/fstab 2>/dev/null || : >/etc/fstab
  (sleep 2; mount -t tmpfs nvst3 /mnt/ssd; mkdir -p $V/mesh) & printf '#!/bin/sh\necho "$*" >>%s/asked\n' $T >$B/systemctl
  sh $D wait >/dev/null; is "waiting for it, then the vault is started" "$(cat $T/asked)" "start --no-block nostr-vault.service"; umount /mnt/ssd
  # Moved to a drive, once opened empty without it by an older version: that folder is still under the drive's place.
  rm -f $T/asked; printf '#!/bin/sh\ncase "$*" in *is-active*) false ;; esac\n' >$B/systemctl; clean; rm -rf /var/lib/nostr-vault /mnt/ssd/*; mkdir -p /mnt/ssd/vault/db /var/lib/nostr-vault/box /var/lib/nostr-vault/mesh; chown -R nvvault: /mnt/ssd/vault /var/lib/nostr-vault; chown nvmesh: /var/lib/nostr-vault/mesh
  try >/dev/null; mount -t tmpfs nvst /mnt/ssd; mkdir /mnt/ssd/vault; printf '{"vaultDir":"/mnt/ssd/vault"}' >$J
  sh $D stopped; is "moved while it ran: its drive is known once it stops" "$(sed -n 's/^MOVED_MOUNT=//p' /etc/nostr-vault/data-drive)" /mnt/ssd
  is "it starts with its drive" "$(start; echo $?)" 0; umount /mnt/ssd
  r=$(start); says "without it, the old empty folder isn't opened" "$r" "the one at /mnt/ssd, where you moved your vault"; says "and there is a way out" "$r" "nostr-vault-setup --new-ok"
  sh $D stopped; is "a stop without the drive forgets nothing" "$(sed -n 's/^MOVED_MOUNT=//p' /etc/nostr-vault/data-drive)" /mnt/ssd
  mount -t tmpfs nvst /mnt/ssd; mkdir /mnt/ssd/vault; is "its drive back" "$(start; echo $?)" 0; umount /mnt/ssd
  says "really moved there by hand" "$(sh "$S" --new-ok 2>&1 | tail -1)" "ok: the vault"; is "then it starts, and goes on starting" "$(start; echo $?; start; echo $?)" "0
0"
  # Never in the way of a healthy moved vault: no note yet (updated from an older version), or on the system drive.
  rm /etc/nostr-vault/data-drive; is "no note yet" "$(start; echo $?)" 0; is "a place on the system drive" "$(sed -n 's/^MOVED_MOUNT=//p' /etc/nostr-vault/data-drive; start; echo $?)" "/
0"
  mkdir -p /mnt/other/vault; mount -t tmpfs nvst /mnt/ssd; mkdir /mnt/ssd/vault; sh $D note; umount /mnt/ssd; printf '{"vaultDir":"/mnt/other/vault"}' >$J; is "moved again, and the first drive is gone" "$(start; echo $?)" 0
  mount -t tmpfs -o size=1m nvst /mnt/other; mkdir /mnt/other/vault; is "a full drive stops no start" "$(start; echo $?)" 0; is "but it is said which" "$(cat /run/nostr-vault-drive-full)" /mnt/other
  umount /mnt/other; mkdir -p /mnt/other/vault; sh $D new; sh $D check; is "and no more once there is room" "$(ls /run/nostr-vault-drive-full 2>/dev/null)" ""; rm -rf $J /mnt/ssd/vault
  # Formats that keep no owner, and read-only drives, as findmnt names them.
  mount -t tmpfs -o ro nvst /mnt/far && says "a read-only drive" "$(try --data /mnt/far/v)" "read-only"; umount /mnt/far
else echo "NOTE: no mounts here (no SYS_ADMIN), so the drive checks are left out"; fi
printf '#!/bin/sh\ncase "$*" in *FSTYPE*) echo exfat ;; *) exec /usr/bin/findmnt "$@" ;; esac\n' >$B/findmnt; chmod 755 $B/findmnt
says "a drive formatted as exFAT" "$(try --data /mnt/far/v)" "formatted as exfat"; rm $B/findmnt
clean; echo "RESULT setup pass=$pass fail=$fail"; [ "$fail" = 0 ]
