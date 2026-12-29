#!/bin/sh
# Nobody else on the computer can take the vault's port, and a vault stopped on purpose stays stopped. As root on a
# throwaway systemd machine with the package installed and the vault set up (never a box in use: it stops and breaks it):
#   port-test.sh              stopped, restarting, crash-looping, and the control
#   port-test.sh before-boot  then reboot, then
#   port-test.sh after-boot   what the thief, started as early as a user's program can be, got
set -u
HERE=$(cd "$(dirname "$0")" && pwd); WHAT=${1:-now}
PORT=$(sed -n 's/^NV_PORT=//p' /etc/nostr-vault/vault.env); PORT=${PORT:-8080}
pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }
end() { echo "RESULT port $WHAT pass=$pass fail=$fail"; [ "$fail" = 0 ]; exit; }
id nvthief >/dev/null 2>&1 || useradd -m nvthief
install -D -m 644 "$HERE/port-thief.py" /usr/local/lib/nv-port-thief.py
as_thief() { exec setpriv --reuid nvthief --regid nvthief --clear-groups "$@"; } # in a subshell: its pid is the program's
thief() { (as_thief python3 -I /usr/local/lib/nv-port-thief.py "$PORT" "$1") >/tmp/nv-thief.log 2>&1; } # thief <seconds>
judge() { r=$(cat "$2" 2>/dev/null); case "$r" in "TRIES "*" GOT none") ok "$1: $r" ;; *) no "$1: '${r}'" ;; esac; }
answers() { curl -fsS -m 3 -o /dev/null "http://127.0.0.1:$PORT/" 2>/dev/null; }
up() { for i in $(seq 1 40); do answers && return 0; sleep 1; done; return 1; }
U=/etc/systemd/system/nv-port-thief.service

if [ "$WHAT" = before-boot ]; then
  rm -f /home/nvthief/got
  printf '[Unit]\nDescription=port test\nBefore=nostr-vault.service nostr-vault-prepare.service\n[Service]\nUser=nvthief\nExecStart=/usr/bin/python3 -I /usr/local/lib/nv-port-thief.py %s 20 /home/nvthief/got\n[Install]\nWantedBy=multi-user.target\n' "$PORT" >"$U"
  systemctl daemon-reload; systemctl enable -q nv-port-thief.service
  exit
fi
if [ "$WHAT" = after-boot ]; then
  for i in $(seq 1 40); do [ -s /home/nvthief/got ] && break; sleep 1; done
  judge "at boot, from before the vault starts" /home/nvthief/got
  up && ok "the vault came up by itself" || no "the vault didn't come up"
  systemctl disable -q nv-port-thief.service; rm -f "$U"
  end
fi

up || no "the vault doesn't answer to begin with"
systemctl stop nostr-vault.service
thief 5; judge "stopped" /tmp/nv-thief.log
# Someone's browser, the window's look every 5 s, a phone: none of them starts it.
for i in 1 2 3; do answers; done; sleep 1
s=$(systemctl is-active nostr-vault.service); [ "$s" = inactive ] && ok "stopped on purpose, asked for its page: still $s" || no "stopped on purpose, then asked: $s"
systemctl start nostr-vault.service; up && ok "started again, it answers" || no "it doesn't answer after a start"

(for i in 1 2 3 4; do systemctl restart nostr-vault.service; sleep 1; done; systemctl kill -s KILL nostr-vault.service) & R=$!
thief 12; judge "restarting, and killed" /tmp/nv-thief.log; wait "$R"
up && ok "up again after that" || no "not up again after that"

# Far past systemd's usual limit of 5 starts in 10 s.
D=/run/systemd/system/nostr-vault.service.d; mkdir -p "$D"
printf '[Service]\nExecStart=\nExecStart=/bin/false\nRestartSec=200ms\n' >"$D/crash.conf"; systemctl daemon-reload
systemctl restart nostr-vault.service
thief 12; judge "crash-looping" /tmp/nv-thief.log
n=$(systemctl show -p NRestarts --value nostr-vault.service); [ "$n" -gt 20 ] && ok "it did crash $n times" || no "only $n crashes, so that shows little"
systemctl -q is-active nostr-vault-port.socket && ok "systemd still holds the port" || no "systemd let go of the port"
rm -rf "$D"; systemctl daemon-reload; systemctl restart nostr-vault.service
up && ok "and mended, it answers" || no "mended, it doesn't answer"

# Control: with nobody holding it, the thief gets it, so the tries above were real ones. And then havend must not
# serve on a port systemd doesn't have.
systemctl stop nostr-vault.service nostr-vault-port.socket nostr-vault-port.service
thief 1; case "$(cat /tmp/nv-thief.log)" in *"GOT 0.0.0.0"*) ok "control: not held, the thief gets it" ;; *) no "control: $(cat /tmp/nv-thief.log)" ;; esac
(as_thief python3 -I -m http.server --bind 127.0.0.1 "$PORT") >/dev/null 2>&1 & P=$!
sleep 1; systemctl start nostr-vault.service; sleep 5
[ -z "$(ss -Hltnp "sport = :$PORT" | grep havend)" ] && ok "taken by someone else: the vault doesn't share it" || no "havend serves beside the thief"
kill "$P"; wait "$P" 2>/dev/null
up && systemctl -q is-active nostr-vault-port.socket && ok "let go: systemd takes it, and the vault answers, with nobody's help" || no "let go: $(systemctl is-active nostr-vault-port.socket nostr-vault.service | tr '\n' ' ')"
end
