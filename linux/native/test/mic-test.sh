#!/bin/sh
# Mic test: the desktop window's own web view must get the mic, as a voice room does, from a fake one. Run it on a
# throwaway machine (a CI runner or a container) with the package installed:
#   mic-test.sh <out dir>
# Starts Xvfb and a private PulseAudio whose only source is a 440 Hz sine (module-sine-source): never a real mic, and
# nothing reaches a speaker (a null sink). Then mic-probe.py loads a page at the vault's origin in the window's web
# view (make_window: its settings and permission handler), calls getUserMedia({audio: true}) and must hear the sine.
# The control must not get the mic: a copy of the window whose permission handler never grants it (.deb, .rpm, Arch),
# or, in a Flatpak, the same Flatpak run with --nosocket=pulseaudio (its finish-args are what let it reach the sound
# server). RTCPeerConnection, which a voice room also needs, is reported; with NV_MT_RTC=1 it must make an offer.
# Either way, Join hands the room to the browser: voice-handoff-probe.py taps a Join in
# the same window and the window must pass nostrvault.app to the system's handler (recorded, never opened).
# NV_MT_FLATPAK=1: the window is the installed Flatpak app.nostrvault.Desktop. As root it runs as a throwaway user
# (nvwt); as anyone else, as that user (a Flatpak test). Needs Xvfb, pulseaudio, pactl, dbus-run-session.
set -u
OUT=${1:-}
[ -n "$OUT" ] || { echo "usage: $0 <out dir>" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)

if [ "$(id -u)" = 0 ] && [ -z "${NV_MT_INNER:-}" ]; then
  id nvwt >/dev/null 2>&1 || useradd -m nvwt 2>/dev/null || adduser -D nvwt
  mkdir -p "$OUT" && chmod 777 "$OUT"
  cp "$0" /tmp/nvmt-mic-test.sh && cp "$here/mic-probe.py" /tmp/nvmt-mic-probe.py && cp "$here/voice-handoff-probe.py" /tmp/nvmt-handoff-probe.py
  chmod 755 /tmp/nvmt-mic-test.sh && chmod 644 /tmp/nvmt-mic-probe.py /tmp/nvmt-handoff-probe.py
  exec runuser -u nvwt -- env NV_MT_INNER=1 NV_MT_PROBE=/tmp/nvmt-mic-probe.py NV_MT_HPROBE=/tmp/nvmt-handoff-probe.py NV_MT_RTC="${NV_MT_RTC:-0}" \
    NV_MT_FLATPAK="${NV_MT_FLATPAK:-0}" PATH="$PATH" HOME=/home/nvwt sh /tmp/nvmt-mic-test.sh "$OUT"
fi
mkdir -p "$OUT"
PROBE=${NV_MT_PROBE:-$here/mic-probe.py}
HPROBE=${NV_MT_HPROBE:-$here/voice-handoff-probe.py}

pass=0; fail=0
ok() { echo "PASS: $*"; pass=$((pass+1)); }
no() { echo "FAIL: $*"; fail=$((fail+1)); }

RUN=$(mktemp -d /tmp/nvmt-run.XXXXXX); chmod 700 "$RUN"
export XDG_RUNTIME_DIR="$RUN"
XPID=""
cleanup() {
  pactl exit 2>/dev/null || pulseaudio --kill 2>/dev/null
  [ -n "$XPID" ] && kill "$XPID" 2>/dev/null
  rm -rf "$RUN" "${CTL:-}"
}
trap cleanup EXIT

d=99; while [ -e "/tmp/.X$d-lock" ]; do d=$((d+1)); done
Xvfb ":$d" -screen 0 1280x800x24 >"$OUT/mic-xvfb.log" 2>&1 & XPID=$!
export DISPLAY=":$d"
for i in $(seq 1 20); do [ -e "/tmp/.X11-unix/X$d" ] && break; sleep 0.5; done

# The fake sound server: its own runtime dir, so it can't be the machine's; a sine as the only mic.
pulseaudio -n --daemonize=yes --exit-idle-time=-1 --log-target=file:"$OUT/mic-pulse.log" \
  --load=module-native-protocol-unix --load="module-null-sink sink_name=nvmt_out" \
  --load="module-sine-source source_name=nvmt_mic frequency=440" \
  || { echo "ABORT: couldn't start the fake PulseAudio"; exit 1; }
pactl set-default-source nvmt_mic && pactl set-default-sink nvmt_out
src=$(pactl list short sources | awk '{print $2}' | tr '\n' ' ')
case "$src" in
  "nvmt_mic nvmt_out.monitor " | "nvmt_out.monitor nvmt_mic ") ok "the only sound sources are the fake ones: $src" ;;
  *) no "sound sources other than the fake ones: $src"; exit 1 ;;
esac

# probe <name> <command...>: runs mic-probe.py with the command's Python, its output in $OUT/mic-<name>.log.
probe() {
  n=$1; shift
  timeout 120 dbus-run-session -- "$@" >"$OUT/mic-$n.log" 2>"$OUT/mic-$n.err"
  grep -E '^(GUM|LEVEL|RTC|UA|NEEDS|LAUNCH|WEBRTC|CONTROL) ' "$OUT/mic-$n.log" | sed "s/^/  $n: /"
}

if [ "${NV_MT_FLATPAK:-0}" = 1 ]; then
  probe window flatpak run --command=python3 app.nostrvault.Desktop -I - /app/bin/nostr-vault-desktop <"$PROBE"
  probe control flatpak run --nosocket=pulseaudio --command=python3 app.nostrvault.Desktop -I - /app/bin/nostr-vault-desktop <"$PROBE"
  probe handoff flatpak run --command=python3 app.nostrvault.Desktop -I - /app/bin/nostr-vault-desktop <"$HPROBE"
  CTL_WHAT="the Flatpak without --socket=pulseaudio"
else
  BIN=$(command -v nostr-vault-desktop) || { echo "ABORT: no nostr-vault-desktop"; exit 1; }
  probe window python3 -I "$PROBE" "$BIN"
  probe handoff python3 -I "$HPROBE" "$BIN"
  # The control: the same window, but its permission handler never grants the mic.
  CTL=$(mktemp /tmp/nvmt-control.XXXXXX)
  sed 's/^    return bool(req.get_property("is-for-audio-device")).*/    return False/' "$BIN" >"$CTL"
  if ! grep -q "^    return False$" "$CTL"; then no "the control: couldn't take the mic grant out of a copy of the window"
  else probe control python3 -I "$PROBE" "$CTL"; fi
  CTL_WHAT="a copy of the window that never grants the mic"
fi

gum=$(grep '^GUM ' "$OUT/mic-window.log"); level=$(grep '^LEVEL ' "$OUT/mic-window.log" | cut -d' ' -f2)
rtc=$(grep '^RTC ' "$OUT/mic-window.log" | cut -d' ' -f2-)
case "$gum" in "GUM ok "*) ok "the window got the mic: ${gum#GUM ok }" ;;
  *) no "the window didn't get the mic: ${gum:-no answer} ($(tail -3 "$OUT/mic-window.err" | tr '\n' ' '))" ;; esac
if awk -v l="${level:-0}" 'BEGIN { exit !(l + 0 >= 0.01) }'; then ok "the window hears the fake mic's sine (peak $level)"
else no "the window hears nothing from the fake mic (peak ${level:-none})"; fi
case "$rtc" in
  ok) ok "RTCPeerConnection offers the mic's track" ;;
  *) if [ "${NV_MT_RTC:-0}" = 1 ]; then no "RTCPeerConnection: ${rtc:-no answer}"
     else echo "NOTE: RTCPeerConnection: ${rtc:-no answer} (this WebKitGTK; voice rooms open in the browser)"; fi ;;
esac
# Join always hands the room to the browser (one address, nostrvault.app), whatever this WebKitGTK has: Arch's has
# RTCPeerConnection and still can't join a room.
hl=$(grep '^LAUNCH ' "$OUT/mic-handoff.log" 2>/dev/null); hw=$(grep '^WEBRTC ' "$OUT/mic-handoff.log" 2>/dev/null)
hc=$(grep '^CONTROL ' "$OUT/mic-handoff.log" 2>/dev/null)
case "$hl" in "LAUNCH https://nostrvault.app/vault/#/group/"*) ok "Join opens the room in the browser: ${hl#LAUNCH }" ;;
  *) no "Join didn't reach the browser: ${hl:-nothing launched} ($(tail -3 "$OUT/mic-handoff.err" 2>/dev/null | tr '\n' ' '))" ;; esac
case "$hw" in "WEBRTC https://nostrvault.app/vault/#/group/"*) ok "with RTCPeerConnection there, Join still opens the browser" ;;
  *) no "with RTCPeerConnection there, Join didn't reach the browser: ${hw:-no answer}" ;; esac
case "$hc" in "CONTROL none") ok "the control (the same page with a browser's user agent) hands nothing off" ;;
  *) no "the control handed the room off anyway: ${hc:-no answer}" ;; esac
cg=$(grep '^GUM ' "$OUT/mic-control.log" 2>/dev/null)
case "$cg" in "GUM fail "*) ok "the control ($CTL_WHAT) didn't get the mic: ${cg#GUM fail }" ;;
  *) no "the control ($CTL_WHAT) got the mic, so this test can't tell: ${cg:-no answer}" ;; esac

echo "RESULT mic pass=$pass fail=$fail"
[ "$fail" = 0 ]
